library ieee;
use ieee.std_logic_1164.all;

library nsl_math, nsl_fixed_point;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;

entity rc_filter is
  generic(
    in_c : nsl_fixed_point.stream.q_stream_config_t;
    out_c : nsl_fixed_point.stream.q_stream_config_t;
    smoothing_l2_c : positive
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

architecture beh of rc_filter is

  constant x_c : q_config_t := in_c.format;
  constant xa_c : q_config_t := scale_config(x_c, -smoothing_l2_c);
  -- y stays between the lowest input and one input LSB above the
  -- highest, hence the extra MSB: wrapping is exact.
  constant y_c : q_config_t := q_config(
    x_c.msb + 1,
    nsl_math.arith.min(x_c.lsb, out_c.format.lsb) - smoothing_l2_c,
    x_c.is_signed, Q_ROUND_TRUNCATE, Q_OVERFLOW_WRAP);
  constant ya_c : q_config_t := scale_config(y_c, -smoothing_l2_c);

  type regs_t is
  record
    y : q_t;
    valid : boolean;
  end record;

  signal r, rin : regs_t;

begin

  assert in_c.lanes = 1 and out_c.lanes = 1
    report "rc_filter: streams must have a single lane"
    severity failure;
  assert in_c.stream.has_ready or not out_c.stream.has_ready
    report "rc_filter: an input stream without ready needs an output stream without ready"
    severity failure;

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;
    if reset_n_i = '0' then
      r.y <= zero(y_c);
      r.valid <= false;
    end if;
  end process;

  transition: process(r, in_i, out_i) is
    variable ya : q_t;
  begin
    rin <= r;

    if r.valid and is_ready(out_c, out_i) then
      rin.valid <= false;
    end if;

    if (not r.valid or is_ready(out_c, out_i)) and is_valid(in_c, in_i) then
      -- y - trunc(y * a) + x * a: truncating the decay rather than the
      -- difference is what makes a constant input settle at or just
      -- above itself.
      ya := resize(y_c, ya_c, scale(y_c, r.y, -smoothing_l2_c));
      rin.y <= add(y_c, y_c, sub(y_c, r.y, ya),
                   xa_c, scale(x_c, sample(in_c, in_i), -smoothing_l2_c));
      rin.valid <= true;
    end if;
  end process;

  in_o <= accept(in_c, not r.valid or is_ready(out_c, out_i));
  out_o <= transfer(out_c, resize(out_c.format, y_c, r.y), valid => r.valid);

end architecture;
