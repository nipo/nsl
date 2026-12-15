library ieee;
use ieee.std_logic_1164.all;

library nsl_math, nsl_fixed_point, nsl_signal_generator;
use nsl_math.fixed.all;
use nsl_math.cordic.all;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.complex.all;
use nsl_fixed_point.stream.all;

entity rect_cordic is
  generic(
    in_c : nsl_fixed_point.stream.q_stream_config_t;
    out_c : nsl_fixed_point.stream.q_stream_config_t
    );
  port (
    clock_i: in std_ulogic;
    reset_n_i : in std_ulogic;

    scale_i : in nsl_fixed_point.fixed_point.q_t
      := nsl_signal_generator.trigonometry.rect_cordic_scale(out_c.format, 1.0);

    in_i : in nsl_fixed_point.stream.master_t;
    in_o : out nsl_fixed_point.stream.slave_t;

    out_o : out nsl_fixed_point.stream.master_t;
    out_i : in nsl_fixed_point.stream.slave_t := nsl_fixed_point.stream.accept(out_c, true)
    );
end entity;

architecture beh of rect_cordic is

  type state_t is (
    ST_RESET,
    ST_IDLE,
    ST_STEP_M2,
    ST_STEP_M1,
    ST_STEPS,
    ST_RESP
    );

  constant y_c : q_config_t := out_c.format;
  constant x_c : q_config_t := nsl_signal_generator.sinus.turn_config(in_c.format);
  constant step_count_c : positive := nsl_signal_generator.trigonometry.rect_cordic_step_count(y_c);
  constant xy_c : q_config_t := nsl_signal_generator.trigonometry.rect_cordic_scale_config(y_c);
  -- Angle in the middle of its LSB, with the precision the steps need
  constant a_c : q_config_t := q_config(
    -1, nsl_math.arith.min(x_c.lsb - 1, needed_angle_lsb(step_count_c)), false,
    Q_ROUND_TRUNCATE, Q_OVERFLOW_WRAP);

  subtype a_t is ufixed(a_c.msb downto a_c.lsb);
  subtype xy_t is sfixed(xy_c.msb downto xy_c.lsb);
  type rot_vector is array(integer range <>) of a_t;

  function make_step_table return rot_vector
  is
    variable ret: rot_vector(0 to step_count_c - 1);
  begin
    for i in ret'range
    loop
      ret(i) := to_ufixed(sincos_angle_delta(i), a_t'left, a_t'right);
    end loop;
    return ret;
  end function;

  constant step_delta_c : rot_vector(0 to step_count_c - 1) := make_step_table;

  type regs_t is
  record
    state : state_t;
    step : integer range 0 to step_count_c - 1;
    a : a_t;
    x, y : xy_t;
    result : q_complex_t;
  end record;

  signal r, rin: regs_t;

begin

  assert in_c.lanes = 1
    report "rect_cordic: angle stream must have a single lane"
    severity failure;
  assert out_c.is_complex and out_c.lanes = 2
    report "rect_cordic: result stream must carry one complex sample per beat"
    severity failure;
  assert in_c.stream.has_ready
    report "rect_cordic: angle stream must have ready"
    severity failure;
  assert in_c.format.msb >= -1
    report "rect_cordic: angle must span from 2^-1"
    severity failure;
  assert y_c.is_signed
    report "rect_cordic: result must be signed"
    severity failure;

  regs: process(clock_i, reset_n_i)
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;
    if reset_n_i = '0' then
      r.state <= ST_RESET;
    end if;
  end process;

  transition: process(r, in_i, out_i, scale_i)
    variable xo, yo : xy_t;
    variable ao : a_t;
  begin
    rin <= r;

    case r.state is
      when ST_RESET =>
        rin.state <= ST_IDLE;

      when ST_IDLE =>
        if is_valid(in_c, in_i) then
          rin.a <= to_ufixed(a_c, add(a_c, a_c, resize(a_c, in_c.format, sample(in_c, in_i)),
                                      2.0 ** (x_c.lsb - 1)));
          rin.x <= to_sfixed(xy_c, scale_i);
          rin.y <= to_sfixed(0.0, xy_t'left, xy_t'right);
          rin.state <= ST_STEP_M2;
        end if;

      when ST_STEP_M2 =>
        sincos_half_collapse(ao, xo, yo, r.a, r.x, r.y);
        rin.a <= ao;
        rin.x <= xo;
        rin.y <= yo;
        rin.state <= ST_STEP_M1;

      when ST_STEP_M1 =>
        sincos_fourth_collapse(ao, xo, yo, r.a, r.x, r.y);
        rin.a <= ao;
        rin.x <= xo;
        rin.y <= yo;
        rin.step <= 0;
        rin.state <= ST_STEPS;

      when ST_STEPS =>
        sincos_astep(r.step, step_delta_c(r.step), ao, xo, yo, r.a, r.x, r.y);
        rin.a <= ao;
        rin.x <= xo;
        rin.y <= yo;
        if r.step = step_count_c - 1 then
          rin.result <= to_complex(resize(y_c, xy_c, to_q(xy_c, xo)),
                                   resize(y_c, xy_c, to_q(xy_c, yo)));
          rin.state <= ST_RESP;
        else
          rin.step <= r.step + 1;
        end if;

      when ST_RESP =>
        if is_ready(out_c, out_i) then
          rin.state <= ST_IDLE;
        end if;
    end case;
  end process;

  in_o <= accept(in_c, r.state = ST_IDLE);
  out_o <= transfer(out_c, r.result, valid => r.state = ST_RESP);

end architecture;
