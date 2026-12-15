library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_math, nsl_fixed_point;
use nsl_math.real_ext.all;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;

entity halfband_decimator is
  generic(
    in_c : nsl_fixed_point.stream.q_stream_config_t;
    out_c : nsl_fixed_point.stream.q_stream_config_t;
    coefs_c : nsl_math.real_ext.real_vector;
    coef_lsb_c : integer;
    impl_c : nsl_fixed_point.fixed_point.q_impl_t := nsl_fixed_point.fixed_point.q_impl_default_c
    );
  port(
    clock_i: in std_ulogic;
    reset_n_i : in std_ulogic;

    in_i : in nsl_fixed_point.stream.master_t;
    out_o : out nsl_fixed_point.stream.master_t
    );
end entity;

architecture beh of halfband_decimator is

  constant taps_c : positive := coefs_c'length;
  constant center_c : natural := (taps_c - 1) / 2;
  constant x_c : q_config_t := in_c.format;
  constant in_p_c : positive := in_c.samples_per_beat;
  constant out_p_c : positive := out_c.samples_per_beat;
  -- Independent filters, one per channel and part
  constant filters_c : positive := in_c.lanes / in_p_c;
  constant history_c : positive := taps_c - 1;

  function coef_rounding(h : real) return q_config_t
  is
  begin
    return q_config(real_config(abs(h), coef_lsb_c).msb + 1, coef_lsb_c,
                    true, Q_ROUND_HALF_EVEN, Q_OVERFLOW_ASSERT);
  end function;

  function quantized return real_vector
  is
    alias xh : real_vector(0 to taps_c - 1) is coefs_c;
    variable ret : real_vector(0 to taps_c - 1);
  begin
    for k in ret'range
    loop
      ret(k) := to_real(coef_rounding(xh(k)), to_q(coef_rounding(xh(k)), xh(k)));
    end loop;
    return ret;
  end function;

  constant hq_c : real_vector(0 to taps_c - 1) := quantized;

  function folded_count return natural
  is
    variable ret : natural := 0;
  begin
    for k in 0 to center_c - 1
    loop
      if hq_c(k) /= 0.0 then
        ret := ret + 1;
      end if;
    end loop;
    return ret;
  end function;

  -- Non-zero taps left of the center, each standing for its mirror too
  constant folded_c : positive := folded_count;
  type tap_vector is array (natural range <>) of natural;

  function folded_taps return tap_vector
  is
    variable ret : tap_vector(0 to folded_c - 1);
    variable i : natural := 0;
  begin
    for k in 0 to center_c - 1
    loop
      if hq_c(k) /= 0.0 then
        ret(i) := k;
        i := i + 1;
      end if;
    end loop;
    return ret;
  end function;

  constant fold_c : tap_vector(0 to folded_c - 1) := folded_taps;

  function coef_format return q_config_t
  is
    variable ret : q_config_t := real_config(hq_c(center_c), coef_lsb_c);
  begin
    for t in fold_c'range
    loop
      ret := union_config(ret, real_config(hq_c(fold_c(t)), coef_lsb_c));
    end loop;
    return ret;
  end function;

  constant pair_c : q_config_t := add_config(x_c, x_c);
  constant prod_c : q_config_t := mul_config(pair_c, coef_format);
  -- Folded products, then the center one
  constant terms_c : positive := folded_c + 1;
  constant acc_c : q_config_t := sum_config(prod_c, terms_c);

  -- Products of output j of filter q at index (j * filters_c + q) * terms_c + t
  constant products_c : positive := out_p_c * filters_c * terms_c;

  type regs_t is
  record
    -- Last samples of filter q, oldest first, at q * history_c
    history : q_vector(0 to filters_c * history_c - 1);
    odd : boolean;
    p_valid : boolean;
    p : q_vector(0 to products_c - 1);
    y_valid : boolean;
    y : q_vector(0 to out_c.lanes - 1);
  end record;

  signal r, rin : regs_t;

begin

  assert taps_c mod 4 = 3
    report "halfband_decimator: tap count must be 3 more than a multiple of 4"
    severity failure;
  assert in_p_c = 1 or in_p_c mod 2 = 0
    report "halfband_decimator: input must have one or an even count of samples per beat"
    severity failure;
  assert out_p_c = (in_p_c + 1) / 2
    report "halfband_decimator: output must have half the samples per beat of the input"
    severity failure;
  assert out_c.channels = in_c.channels and out_c.is_complex = in_c.is_complex
    report "halfband_decimator: streams must have the same channels and complexity"
    severity failure;
  assert not in_c.stream.has_ready and not out_c.stream.has_ready
    report "halfband_decimator: streams must not have ready"
    severity failure;
  assert in_c.user = 0 and in_c.lane_user = 0 and out_c.user = 0 and out_c.lane_user = 0
    report "halfband_decimator: streams must not carry sideband"
    severity failure;

  coefs: process is
  begin
    for k in 0 to taps_c - 1
    loop
      assert hq_c(k) = hq_c(taps_c - 1 - k)
        report "halfband_decimator: coefficients are not symmetric"
        severity failure;
      assert k = center_c or (k - center_c) mod 2 /= 0 or hq_c(k) = 0.0
        report "halfband_decimator: coefficients are not half-band"
        severity failure;
    end loop;
    wait;
  end process;

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;
    if reset_n_i = '0' then
      r.history <= (others => zero(x_c));
      r.odd <= false;
      r.p_valid <= false;
      r.y_valid <= false;
    end if;
  end process;

  transition: process(r, in_i) is
    variable x : q_vector(0 to in_c.lanes - 1);
    -- Samples of one filter, oldest first, the beat's last
    variable w : q_vector(0 to history_c + in_p_c - 1);
    variable n, base : natural;
    variable acc : q_t;
  begin
    rin <= r;

    rin.p_valid <= false;
    if is_valid(in_c, in_i) then
      x := samples(in_c, in_i);
      if in_p_c = 1 then
        rin.odd <= not r.odd;
        rin.p_valid <= r.odd;
      else
        rin.p_valid <= true;
      end if;

      for q in 0 to filters_c - 1
      loop
        w(0 to history_c - 1) := r.history(q * history_c to (q + 1) * history_c - 1);
        for s in 0 to in_p_c - 1
        loop
          w(history_c + s) := x(s * filters_c + q);
        end loop;
        rin.history(q * history_c to (q + 1) * history_c - 1) <= w(in_p_c to w'high);

        for j in 0 to out_p_c - 1
        loop
          -- Window index of the odd sample output j ends at
          n := history_c + 2 * j + 1 - (in_p_c mod 2);
          base := (j * filters_c + q) * terms_c;
          for t in 0 to folded_c - 1
          loop
            rin.p(base + t) <= mul(prod_c, pair_c,
                                   add(pair_c, x_c, w(n - fold_c(t)),
                                       x_c, w(n - (taps_c - 1 - fold_c(t)))),
                                   hq_c(fold_c(t)), impl_c);
          end loop;
          rin.p(base + folded_c) <= mul(prod_c, pair_c,
                                        resize(pair_c, x_c, w(n - center_c)),
                                        hq_c(center_c), impl_c);
        end loop;
      end loop;
    end if;

    rin.y_valid <= r.p_valid;
    if r.p_valid then
      for i in 0 to out_p_c * filters_c - 1
      loop
        acc := resize(acc_c, prod_c, r.p(i * terms_c));
        for t in 1 to terms_c - 1
        loop
          acc := add(acc_c, acc, resize(acc_c, prod_c, r.p(i * terms_c + t)));
        end loop;
        rin.y(i) <= resize(out_c.format, acc_c, acc);
      end loop;
    end if;
  end process;

  out_o <= transfer(out_c, r.y, valid => r.y_valid);

end architecture;
