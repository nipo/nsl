library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_math, nsl_fixed_point;
use nsl_math.real_ext.all;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;

entity fir_decimator is
  generic(
    in_c : nsl_fixed_point.stream.q_stream_config_t;
    out_c : nsl_fixed_point.stream.q_stream_config_t;
    coefs_c : nsl_math.real_ext.real_vector;
    coef_lsb_c : integer;
    decimation_c : positive := 1;
    impl_c : nsl_fixed_point.fixed_point.q_impl_t := nsl_fixed_point.fixed_point.q_impl_default_c
    );
  port(
    clock_i: in std_ulogic;
    reset_n_i : in std_ulogic;

    in_i : in nsl_fixed_point.stream.master_t;
    in_o : out nsl_fixed_point.stream.slave_t;

    out_o : out nsl_fixed_point.stream.master_t;
    out_i : in nsl_fixed_point.stream.slave_t := nsl_fixed_point.stream.accept(out_c, true)
    );
end entity;

architecture beh of fir_decimator is

  constant taps_c : positive := coefs_c'length;
  constant x_c : q_config_t := in_c.format;

  -- Format quantizing h with ties to even. Rounding magnitude half up
  -- never gives less than ties to even, the extra bit holds the sign.
  function coef_rounding(h : real) return q_config_t
  is
  begin
    return q_config(real_config(abs(h), coef_lsb_c).msb + 1, coef_lsb_c,
                    true, Q_ROUND_HALF_EVEN, Q_OVERFLOW_ASSERT);
  end function;

  -- Coefficients as quantized, from the left of coefs_c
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

  function coef_format return q_config_t
  is
    variable ret : q_config_t := real_config(hq_c(0), coef_lsb_c);
  begin
    for k in 1 to taps_c - 1
    loop
      ret := union_config(ret, real_config(hq_c(k), coef_lsb_c));
    end loop;
    return ret;
  end function;

  -- Holds every product and their sum exactly
  constant acc_c : q_config_t := sum_config(mul_config(x_c, coef_format), taps_c);

  type regs_t is
  record
    delay : q_vector(1 to taps_c - 1);
    phase : natural range 0 to decimation_c - 1;
    valid : boolean;
    y : q_t;
  end record;

  signal r, rin : regs_t;

begin

  assert in_c.lanes = 1 and out_c.lanes = 1
    report "fir_decimator: streams must have a single lane"
    severity failure;
  assert in_c.stream.has_ready or not out_c.stream.has_ready
    report "fir_decimator: an input stream without ready needs an output stream without ready"
    severity failure;

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;
    if reset_n_i = '0' then
      r.delay <= (others => zero(x_c));
      r.phase <= 0;
      r.valid <= false;
      r.y <= zero(out_c.format);
    end if;
  end process;

  transition: process(r, in_i, out_i) is
    variable x : q_t;
    variable acc : q_t;
    variable can_take : boolean;
  begin
    rin <= r;

    if r.valid and is_ready(out_c, out_i) then
      rin.valid <= false;
    end if;

    can_take := not r.valid or is_ready(out_c, out_i);

    if can_take and is_valid(in_c, in_i) then
      x := sample(in_c, in_i);
      for k in r.delay'range
      loop
        if k = 1 then
          rin.delay(k) <= x;
        else
          rin.delay(k) <= r.delay(k - 1);
        end if;
      end loop;

      if r.phase = decimation_c - 1 then
        rin.phase <= 0;
        acc := mul(acc_c, x_c, x, hq_c(0), impl_c);
        for k in 1 to taps_c - 1
        loop
          acc := add(acc_c, acc, mul(acc_c, x_c, r.delay(k), hq_c(k), impl_c));
        end loop;
        rin.y <= resize(out_c.format, acc_c, acc);
        rin.valid <= true;
      else
        rin.phase <= r.phase + 1;
      end if;
    end if;
  end process;

  in_o <= accept(in_c, not r.valid or is_ready(out_c, out_i));
  out_o <= transfer(out_c, r.y, valid => r.valid);

end architecture;
