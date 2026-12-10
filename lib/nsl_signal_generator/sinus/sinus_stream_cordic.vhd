library ieee;
use ieee.std_logic_1164.all;

library nsl_math, nsl_fixed_point, nsl_signal_generator;
use nsl_math.fixed.all;
use nsl_math.cordic.all;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;

entity sinus_stream_cordic is
  generic (
    in_c : nsl_fixed_point.stream.q_stream_config_t;
    out_c : nsl_fixed_point.stream.q_stream_config_t;
    scale_c : real := 1.0
    );
  port (
    clock_i: in std_ulogic;
    reset_n_i : in std_ulogic;

    in_i : in nsl_fixed_point.stream.master_t;
    in_o : out nsl_fixed_point.stream.slave_t;

    out_o : out nsl_fixed_point.stream.master_t;
    out_i : in nsl_fixed_point.stream.slave_t := nsl_fixed_point.stream.accept(out_c, true)
    );
end entity;

architecture beh of sinus_stream_cordic is

  constant y_c : q_config_t := out_c.format;
  constant x_c : q_config_t := nsl_signal_generator.sinus.turn_config(in_c.format);
  -- Angle residue after the last step is below a quarter LSB
  constant step_count_c : positive := y_c.msb - y_c.lsb + 3;
  constant guard_c : natural := nsl_math.arith.log2(step_count_c + 1);
  -- Angle in the middle of its LSB, with the precision the steps need
  constant a_c : q_config_t := q_config(
    -1, nsl_math.arith.min(x_c.lsb - 1, needed_angle_lsb(step_count_c)), false,
    Q_ROUND_TRUNCATE, Q_OVERFLOW_WRAP);
  constant xy_c : q_config_t := sq(y_c.msb + 1, y_c.lsb - guard_c);

  subtype a_t is ufixed(a_c.msb downto a_c.lsb);
  subtype xy_t is sfixed(xy_c.msb downto xy_c.lsb);
  type a_vector is array(integer range <>) of a_t;
  type xy_vector is array(integer range <>) of xy_t;
  type valid_vector is array(integer range <>) of boolean;

  -- Stage i holds the vector before step i, stage step_count_c the
  -- result of the last step.
  signal a : a_vector(-2 to step_count_c);
  signal x, y : xy_vector(-2 to step_count_c);
  signal valid : valid_vector(-2 to step_count_c + 1);
  signal result : q_t;
  signal enable_s : boolean;

begin

  assert in_c.lanes = 1 and out_c.lanes = 1
    report "sinus_stream_cordic: streams must have a single lane"
    severity failure;
  assert in_c.stream.has_ready or not out_c.stream.has_ready
    report "sinus_stream_cordic: an input stream without ready needs an output stream without ready"
    severity failure;
  assert in_c.format.msb >= -1
    report "sinus_stream_cordic: angle must span from 2^-1"
    severity failure;
  assert y_c.is_signed
    report "sinus_stream_cordic: result must be signed"
    severity failure;

  enable_s <= not valid(step_count_c + 1) or is_ready(out_c, out_i);

  reg: process(clock_i, reset_n_i) is
    variable a_n : a_t;
    variable x_n, y_n : xy_t;
  begin
    if rising_edge(clock_i) then
      if enable_s then
        valid(-2) <= is_valid(in_c, in_i);
        if is_valid(in_c, in_i) then
          a(-2) <= to_ufixed(a_c, add(a_c, a_c, resize(a_c, in_c.format, sample(in_c, in_i)),
                                      2.0 ** (x_c.lsb - 1)));
          x(-2) <= to_sfixed(sincos_scale(step_count_c) * scale_c, xy_t'left, xy_t'right);
          y(-2) <= to_sfixed(0.0, xy_t'left, xy_t'right);
        end if;

        for i in -2 to step_count_c - 1
        loop
          valid(i + 1) <= valid(i);
          if valid(i) then
            sincos_step(i, a_n, x_n, y_n, a(i), x(i), y(i));
            a(i + 1) <= a_n;
            x(i + 1) <= x_n;
            y(i + 1) <= y_n;
          end if;
        end loop;

        valid(step_count_c + 1) <= valid(step_count_c);
        if valid(step_count_c) then
          result <= resize(y_c, xy_c, to_q(xy_c, y(step_count_c)));
        end if;
      end if;
    end if;

    if reset_n_i = '0' then
      valid <= (others => false);
    end if;
  end process;

  in_o <= accept(in_c, enable_s);
  out_o <= transfer(out_c, result, valid => valid(step_count_c + 1));

end architecture;
