library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_math, nsl_fixed_point, nsl_dsp;
use nsl_math.real_ext.all;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;

entity polyphase_fir is
  generic(
    in_c : nsl_fixed_point.stream.q_stream_config_t;
    out_c : nsl_fixed_point.stream.q_stream_config_t;
    branches_c : positive;
    coefs_c : nsl_math.real_ext.real_vector;
    coef_lsb_c : integer;
    ram_min_depth_c : positive := 16;
    impl_c : nsl_fixed_point.fixed_point.q_impl_t := nsl_fixed_point.fixed_point.q_impl_default_c
    );
  port(
    clock_i: in std_ulogic;
    reset_n_i : in std_ulogic;

    in_i : in nsl_fixed_point.stream.master_t;
    out_o : out nsl_fixed_point.stream.master_t
    );
end entity;

architecture beh of polyphase_fir is

  constant m_c : positive := branches_c;
  constant taps_c : positive := (coefs_c'length + m_c - 1) / m_c;
  constant x_c : q_config_t := in_c.format;
  constant parts_c : positive := in_c.lanes;

  function coef_rounding(h : real) return q_config_t
  is
  begin
    return q_config(real_config(abs(h), coef_lsb_c).msb + 1, coef_lsb_c,
                    true, Q_ROUND_HALF_EVEN, Q_OVERFLOW_ASSERT);
  end function;

  -- Coefficients as quantized, padded with zeros
  function quantized return real_vector
  is
    alias xh : real_vector(0 to coefs_c'length - 1) is coefs_c;
    variable ret : real_vector(0 to taps_c * m_c - 1) := (others => 0.0);
  begin
    for r in xh'range
    loop
      ret(r) := to_real(coef_rounding(xh(r)), to_q(coef_rounding(xh(r)), xh(r)));
    end loop;
    return ret;
  end function;

  constant hq_c : real_vector(0 to taps_c * m_c - 1) := quantized;

  function coef_format return q_config_t
  is
    variable ret : q_config_t := real_config(hq_c(0), coef_lsb_c);
  begin
    for r in 1 to hq_c'high
    loop
      ret := union_config(ret, real_config(hq_c(r), coef_lsb_c));
    end loop;
    return ret;
  end function;

  constant coef_c : q_config_t := coef_format;

  -- Coefficient of tap k for branch i at index k * m_c + i
  function coef_table return q_vector
  is
    variable ret : q_vector(0 to taps_c * m_c - 1);
  begin
    for k in 0 to taps_c - 1
    loop
      for i in 0 to m_c - 1
      loop
        ret(k * m_c + i) := to_q(coef_c, hq_c(k * m_c + m_c - 1 - i));
      end loop;
    end loop;
    return ret;
  end function;

  constant coef_table_c : q_vector(0 to taps_c * m_c - 1) := coef_table;

  constant prod_c : q_config_t := mul_config(x_c, coef_c);
  constant acc_c : q_config_t := sum_config(prod_c, taps_c);

  -- x(n - k m_c) part p at index k * parts_c + p
  subtype tap_vector is q_vector(0 to taps_c * parts_c - 1);

  type regs_t is
  record
    branch : natural range 0 to m_c - 1;
    p_valid : boolean;
    p_last : boolean;
    -- Products of tap k, part p at index k * parts_c + p
    p : tap_vector;
    y_valid : boolean;
    y_last : boolean;
    y : q_vector(0 to parts_c - 1);
  end record;

  signal r, rin : regs_t;
  signal taps_s : tap_vector;
  signal push_s : std_ulogic;

begin

  assert in_c.channels = 1 and in_c.samples_per_beat = 1
    and out_c.channels = 1 and out_c.samples_per_beat = 1
    and out_c.is_complex = in_c.is_complex
    report "polyphase_fir: streams must have one channel, one sample per beat, the same complexity"
    severity failure;
  assert not in_c.stream.has_ready and not out_c.stream.has_ready
    report "polyphase_fir: streams must not have ready"
    severity failure;
  assert in_c.user = 0 and in_c.lane_user = 0 and out_c.user = 0 and out_c.lane_user = 0
    and in_c.stream.id_width = 0 and in_c.stream.dest_width = 0
    report "polyphase_fir: streams must not carry sideband"
    severity failure;

  push_s <= '1' when is_valid(in_c, in_i) else '0';
  taps_s(0 to parts_c - 1) <= samples(in_c, in_i);

  lines: for k in 1 to taps_c - 1
  generate
    line: nsl_dsp.delay_line.q_delay_line
      generic map(format_c => x_c, lanes_c => parts_c, depth_c => m_c,
                  ram_min_depth_c => ram_min_depth_c)
      port map(clock_i => clock_i, reset_n_i => reset_n_i,
               push_i => push_s,
               value_i => taps_s((k - 1) * parts_c to k * parts_c - 1),
               value_o => taps_s(k * parts_c to (k + 1) * parts_c - 1));
  end generate;

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
      if in_c.stream.has_last and is_valid(in_c, in_i) then
        assert reset_n_i = '0' or is_last(in_c, in_i) = (r.branch = m_c - 1)
          report "polyphase_fir: input TLAST does not mark branch M - 1"
          severity failure;
      end if;
    end if;
    if reset_n_i = '0' then
      r.branch <= 0;
      r.p_valid <= false;
      r.y_valid <= false;
    end if;
  end process;

  transition: process(r, in_i, taps_s) is
    variable acc : q_t;
  begin
    rin <= r;

    rin.p_valid <= is_valid(in_c, in_i);
    if is_valid(in_c, in_i) then
      rin.branch <= (r.branch + 1) mod m_c;
      rin.p_last <= r.branch = m_c - 1;
      for k in 0 to taps_c - 1
      loop
        for p in 0 to parts_c - 1
        loop
          rin.p(k * parts_c + p) <= mul(prod_c, x_c, taps_s(k * parts_c + p),
                                        coef_c, coef_table_c(k * m_c + r.branch));
        end loop;
      end loop;
    end if;

    rin.y_valid <= r.p_valid;
    if r.p_valid then
      rin.y_last <= r.p_last;
      for p in 0 to parts_c - 1
      loop
        acc := resize(acc_c, prod_c, r.p(p));
        for k in 1 to taps_c - 1
        loop
          acc := add(acc_c, acc, resize(acc_c, prod_c, r.p(k * parts_c + p)));
        end loop;
        rin.y(p) <= resize(out_c.format, acc_c, acc);
      end loop;
    end if;
  end process;

  out_o <= transfer(out_c, r.y, valid => r.y_valid, last => r.y_last);

end architecture;
