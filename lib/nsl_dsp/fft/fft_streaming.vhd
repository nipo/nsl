library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

library nsl_math, nsl_fixed_point, nsl_dsp;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.complex.all;
use nsl_fixed_point.stream.all;

entity fft_streaming is
  generic(
    in_c : nsl_fixed_point.stream.q_stream_config_t;
    out_c : nsl_fixed_point.stream.q_stream_config_t;
    size_l2_c : positive;
    inverse_c : boolean := false;
    natural_order_c : boolean := true;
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

architecture beh of fft_streaming is

  constant l_c : positive := size_l2_c;
  constant n_c : positive := 2 ** l_c;
  constant x_c : q_config_t := in_c.format;
  constant guard_c : positive := nsl_math.arith.log2(l_c + 1) + 2;
  constant lsb_c : integer := out_c.format.lsb - guard_c;

  -- Input of stage s, s = l_c being the transform. Rounding the input
  -- may reach 2 ** x_c.msb.
  function stage_config(s : natural) return q_config_t is
  begin
    return q_config(x_c.msb + s + 1, lsb_c, true, Q_ROUND_HALF_UP);
  end function;

  -- Delay line of stage s, holding inputs and differences
  function line_config(s : natural) return q_config_t is
  begin
    return q_config(stage_config(s).msb + 1, lsb_c, true, Q_ROUND_HALF_UP);
  end function;

  constant twiddle_c : q_config_t := sq(1, lsb_c - stage_config(l_c).msb - 2,
                                        Q_ROUND_HALF_EVEN);

  -- exp(-+ 2 j pi k / N)
  function twiddle(k : natural) return q_complex_t is
    constant phase : real := MATH_2_PI * real(k) / real(n_c);
  begin
    if inverse_c then
      return to_complex(twiddle_c, cos(phase), sin(phase));
    end if;
    return to_complex(twiddle_c, cos(phase), -sin(phase));
  end function;

  function bit_reversed(i : natural) return natural is
    variable u : unsigned(l_c - 1 downto 0) := to_unsigned(i, l_c);
    variable r : unsigned(l_c - 1 downto 0);
  begin
    for b in 0 to l_c - 1
    loop
      r(b) := u(l_c - 1 - b);
    end loop;
    return to_integer(r);
  end function;

  type flag_vector is array (natural range <>) of boolean;

  -- Stage s input at index s
  signal stage_valid_s : flag_vector(0 to l_c);
  signal stage_value_s : q_complex_vector(0 to l_c);

  constant final_c : q_config_t := stage_config(l_c);

begin

  assert in_c.channels = 1 and in_c.samples_per_beat = 1
    and out_c.channels = 1 and out_c.samples_per_beat = 1 and out_c.is_complex
    report "fft_streaming: streams must have one channel and sample per beat, output complex"
    severity failure;
  assert not in_c.stream.has_ready and not out_c.stream.has_ready
    report "fft_streaming: streams must not have ready"
    severity failure;
  assert in_c.user = 0 and in_c.lane_user = 0 and out_c.user = 0 and out_c.lane_user = 0
    and in_c.stream.id_width = 0 and in_c.stream.dest_width = 0
    report "fft_streaming: streams must not carry sideband"
    severity failure;

  input: process(in_i) is
    variable z : q_complex_t;
  begin
    if in_c.is_complex then
      z := complex_sample(in_c, in_i);
      stage_value_s(0) <= resize(stage_config(0), x_c, z);
    else
      stage_value_s(0) <= to_complex(resize(stage_config(0), x_c, sample(in_c, in_i)),
                                     zero(stage_config(0)));
    end if;
    stage_valid_s(0) <= is_valid(in_c, in_i);
  end process;

  frame_check: if in_c.stream.has_last
  generate
    signal index_s : natural range 0 to n_c - 1;
  begin
    track: process(clock_i, reset_n_i) is
    begin
      if rising_edge(clock_i) then
        if is_valid(in_c, in_i) then
          assert reset_n_i = '0' or is_last(in_c, in_i) = (index_s = n_c - 1)
            report "fft_streaming: input TLAST does not mark a frame end"
            severity failure;
          index_s <= (index_s + 1) mod n_c;
        end if;
      end if;
      if reset_n_i = '0' then
        index_s <= 0;
      end if;
    end process;
  end generate;

  stages: for s in 0 to l_c - 1
  generate
    -- Butterflies over blocks of m_c samples
    constant m_c : positive := n_c / 2 ** s;
    constant d_c : positive := m_c / 2;
    constant in_fmt_c : q_config_t := stage_config(s);
    constant line_fmt_c : q_config_t := line_config(s);
    constant out_fmt_c : q_config_t := stage_config(s + 1);

    type regs_t is
    record
      count : natural range 0 to m_c - 1;
      primed : boolean;
      valid : boolean;
      value : q_complex_t;
    end record;

    signal r, rin : regs_t;
    signal push_s : std_ulogic;
    signal line_in_s, line_out_s : q_vector(0 to 1);
  begin
    regs: process(clock_i, reset_n_i) is
    begin
      if rising_edge(clock_i) then
        r <= rin;
      end if;
      if reset_n_i = '0' then
        r.count <= 0;
        r.primed <= false;
        r.valid <= false;
      end if;
    end process;

    transition: process(r, stage_valid_s(s), stage_value_s(s), line_out_s) is
      variable a, b, w : q_complex_t;
    begin
      rin <= r;
      rin.valid <= false;
      push_s <= '0';
      line_in_s <= (others => zero(line_fmt_c));

      a := to_complex(line_out_s(0), line_out_s(1));
      b := resize(line_fmt_c, in_fmt_c, stage_value_s(s));

      if stage_valid_s(s) then
        push_s <= '1';
        rin.count <= (r.count + 1) mod m_c;
        rin.valid <= r.primed or r.count >= d_c;
        if r.count = m_c - 1 then
          rin.primed <= true;
        end if;

        if r.count < d_c then
          -- Difference of the previous block, turned
          line_in_s <= (b.re, b.im);
          if m_c = 2 or r.count = 0 then
            rin.value <= resize(out_fmt_c, line_fmt_c, a);
          elsif m_c = 4 then
            if inverse_c then
              rin.value <= mul_j(out_fmt_c, line_fmt_c, a);
            else
              rin.value <= neg(out_fmt_c, neg_config(line_fmt_c), mul_j(neg_config(line_fmt_c), line_fmt_c, a));
            end if;
          else
            w := to_complex(zero(twiddle_c), zero(twiddle_c));
            for k in 1 to d_c - 1
            loop
              if r.count = k then
                w := twiddle(k * 2 ** s);
              end if;
            end loop;
            rin.value <= mul(out_fmt_c, line_fmt_c, a, twiddle_c, w, impl_c);
          end if;
        else
          rin.value <= add(out_fmt_c, line_fmt_c, a, line_fmt_c, b);
          line_in_s <= (sub(line_fmt_c, a, b).re, sub(line_fmt_c, a, b).im);
        end if;
      end if;
    end process;

    line: nsl_dsp.delay_line.q_delay_line
      generic map(format_c => line_fmt_c, lanes_c => 2, depth_c => d_c,
                  ram_min_depth_c => ram_min_depth_c)
      port map(clock_i => clock_i, reset_n_i => reset_n_i,
               push_i => push_s, value_i => line_in_s, value_o => line_out_s);

    stage_valid_s(s + 1) <= r.valid;
    stage_value_s(s + 1) <= r.value;
  end generate;

  bit_reversed_order: if not natural_order_c
  generate
    type regs_t is
    record
      index : natural range 0 to n_c - 1;
      valid : boolean;
      value : q_complex_t;
      last : boolean;
    end record;

    signal r, rin : regs_t;
  begin
    regs: process(clock_i, reset_n_i) is
    begin
      if rising_edge(clock_i) then
        r <= rin;
      end if;
      if reset_n_i = '0' then
        r.index <= 0;
        r.valid <= false;
      end if;
    end process;

    transition: process(r, stage_valid_s(l_c), stage_value_s(l_c)) is
    begin
      rin <= r;
      rin.valid <= stage_valid_s(l_c);
      if stage_valid_s(l_c) then
        rin.index <= (r.index + 1) mod n_c;
        rin.last <= r.index = n_c - 1;
        rin.value <= resize(out_c.format, final_c, stage_value_s(l_c));
      end if;
    end process;

    out_o <= transfer(out_c, r.value, valid => r.valid, last => r.last);
  end generate;

  natural_order: if natural_order_c
  generate
    -- Frames are stored alternately at their arrival index and at its
    -- bit reversal. Each slot is read, holding the bin of the previous
    -- frame due now, before being written.
    type regs_t is
    record
      index : natural range 0 to n_c - 1;
      reversed : boolean;
      primed : boolean;
      valid : boolean;
      value : q_complex_t;
      last : boolean;
    end record;

    signal r, rin : regs_t;
    signal write_address_s, read_address_s : unsigned(l_c - 1 downto 0);
    signal write_s, read_s : q_vector(0 to 1);
    signal push_s : std_ulogic;

    function address(index : natural; reversed : boolean) return unsigned is
    begin
      if reversed then
        return to_unsigned(bit_reversed(index), l_c);
      end if;
      return to_unsigned(index, l_c);
    end function;
  begin
    regs: process(clock_i, reset_n_i) is
    begin
      if rising_edge(clock_i) then
        r <= rin;
      end if;
      if reset_n_i = '0' then
        r.index <= 0;
        r.reversed <= false;
        r.primed <= false;
        r.valid <= false;
      end if;
    end process;

    transition: process(r, stage_valid_s(l_c), stage_value_s(l_c), read_s) is
      variable z : q_complex_t;
    begin
      rin <= r;
      rin.valid <= false;
      if stage_valid_s(l_c) then
        rin.index <= (r.index + 1) mod n_c;
        if r.index = n_c - 1 then
          rin.reversed <= not r.reversed;
          rin.primed <= true;
        end if;
        rin.valid <= r.primed;
        rin.last <= r.index = n_c - 1;
        rin.value <= to_complex(read_s(0), read_s(1));
      end if;
    end process;

    push_s <= '1' when stage_valid_s(l_c) else '0';
    write_s <= (resize(out_c.format, final_c, stage_value_s(l_c).re),
                resize(out_c.format, final_c, stage_value_s(l_c).im));
    write_address_s <= address(r.index, r.reversed);
    read_address_s <= address((r.index + 1) mod n_c, r.reversed xor (r.index = n_c - 1))
                      when stage_valid_s(l_c) else address(r.index, r.reversed);

    parts: for p in 0 to 1
    generate
      storage: nsl_fixed_point.ram.q_ram
        generic map(
          format_c => out_c.format,
          addr_size_c => l_c
          )
        port map(
          clock_i => clock_i,
          write_address_i => write_address_s,
          write_en_i => push_s,
          write_value_i => write_s(p),
          read_address_i => read_address_s,
          read_value_o => read_s(p)
          );
    end generate;

    out_o <= transfer(out_c, r.value, valid => r.valid, last => r.last);
  end generate;

end architecture;
