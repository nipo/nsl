library ieee;
use ieee.std_logic_1164.all;
use ieee.math_real.all;

library nsl_math, nsl_fixed_point, nsl_signal_generator;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;
use nsl_signal_generator.trigonometry.all;

entity polar_cordic is
  generic(
    in_c : nsl_fixed_point.stream.q_stream_config_t;
    magnitude_c : nsl_fixed_point.stream.q_stream_config_t;
    angle_c : nsl_fixed_point.stream.q_stream_config_t;
    scale_c : real := 1.0;
    spacing_c : positive := 1;
    impl_c : nsl_fixed_point.fixed_point.q_impl_t := nsl_fixed_point.fixed_point.q_impl_default_c
    );
  port (
    clock_i: in std_ulogic;
    reset_n_i : in std_ulogic;

    in_i : in nsl_fixed_point.stream.master_t;
    magnitude_o : out nsl_fixed_point.stream.master_t;
    angle_o : out nsl_fixed_point.stream.master_t
    );
end entity;

architecture beh of polar_cordic is

  constant x_c : q_config_t := in_c.format;
  constant steps_c : positive := polar_cordic_step_count(magnitude_c.format, angle_c.format);
  constant guard_c : positive := nsl_math.arith.log2(steps_c) + 2;

  function min(a, b : integer) return integer is
  begin
    if a < b then
      return a;
    end if;
    return b;
  end function;

  -- Coordinates grow by the CORDIC gain, below 1.65, on a vector of
  -- magnitude up to sqrt(2) times the input range
  constant w_c : q_config_t := q_config(x_c.msb + 2, min(x_c.lsb, magnitude_c.format.lsb) - guard_c,
                                        true, Q_ROUND_TRUNCATE, Q_OVERFLOW_WRAP);
  -- Angles in turns, modulo 1
  constant a_c : q_config_t := q_config(-1, angle_c.format.lsb - guard_c,
                                        true, Q_ROUND_HALF_UP, Q_OVERFLOW_WRAP);
  constant angle_out_c : q_config_t := with_overflow(angle_c.format, Q_OVERFLOW_WRAP);

  constant samples_c : positive := in_c.channels * in_c.samples_per_beat;

  -- Units and the steps each does
  constant units_c : positive := (steps_c + spacing_c - 1) / spacing_c;
  constant unit_steps_c : positive := (steps_c + units_c - 1) / units_c;

  function unit_last(u : natural) return natural is
  begin
    if (u + 1) * unit_steps_c > steps_c then
      return steps_c - u * unit_steps_c - 1;
    end if;
    return unit_steps_c - 1;
  end function;

  subtype coord_vector is q_vector(0 to samples_c - 1);

  type unit_t is
  record
    busy : boolean;
    -- Steps done in this unit
    count : natural range 0 to unit_steps_c - 1;
    x, y, a : coord_vector;
  end record;

  type unit_vector is array (natural range <>) of unit_t;

  type regs_t is
  record
    unit : unit_vector(0 to units_c - 1);
    done : boolean;
    x, a : coord_vector;
    out_valid : boolean;
    magnitude, angle : coord_vector;
  end record;

  signal r, rin : regs_t;

  function at_last(r : regs_t; u : natural) return boolean is
  begin
    return r.unit(u).busy and r.unit(u).count = unit_last(u);
  end function;

  -- Unit u can take a sample this cycle
  function can_load(r : regs_t; u : natural) return boolean is
  begin
    return not r.unit(u).busy or at_last(r, u);
  end function;

begin

  assert in_c.is_complex
    report "polar_cordic: input must carry complex samples"
    severity failure;
  assert not magnitude_c.is_complex and not angle_c.is_complex
    and magnitude_c.channels = in_c.channels and angle_c.channels = in_c.channels
    and magnitude_c.samples_per_beat = in_c.samples_per_beat
    and angle_c.samples_per_beat = in_c.samples_per_beat
    report "polar_cordic: outputs must carry real samples of the input channels and samples per beat"
    severity failure;
  assert angle_c.format.msb = -1
    report "polar_cordic: angle format must have an MSB of -1"
    severity failure;
  assert not in_c.stream.has_ready and not magnitude_c.stream.has_ready
    and not angle_c.stream.has_ready
    report "polar_cordic: streams must not have ready"
    severity failure;
  assert in_c.user = 0 and in_c.lane_user = 0 and magnitude_c.user = 0
    and magnitude_c.lane_user = 0 and angle_c.user = 0 and angle_c.lane_user = 0
    report "polar_cordic: streams must not carry sideband"
    severity failure;

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
      assert reset_n_i = '0' or not is_valid(in_c, in_i) or can_load(r, 0)
        report "polar_cordic: input beat comes before the previous one left the first unit"
        severity failure;
      for u in 1 to units_c - 1
      loop
        assert reset_n_i = '0' or not at_last(r, u - 1) or can_load(r, u)
          report "polar_cordic: unit " & integer'image(u) & " is still busy"
          severity failure;
      end loop;
    end if;
    if reset_n_i = '0' then
      for u in 0 to units_c - 1
      loop
        r.unit(u).busy <= false;
        r.unit(u).count <= 0;
      end loop;
      r.done <= false;
      r.out_valid <= false;
    end if;
  end process;

  transition: process(r, in_i) is
    variable v : unit_t;
    variable z : nsl_fixed_point.complex.q_complex_t;
    variable xs, ys : q_t;
    variable i : natural;
  begin
    rin <= r;

    rin.done <= false;
    for u in units_c - 1 downto 0
    loop
      if r.unit(u).busy then
        v := r.unit(u);
        for s in 0 to samples_c - 1
        loop
          for k in 0 to unit_steps_c - 1
          loop
            if v.count = k and k <= unit_last(u) then
              i := u * unit_steps_c + k;
              xs := resize(w_c, scale_config(w_c, -i), scale(w_c, r.unit(u).x(s), -i));
              ys := resize(w_c, scale_config(w_c, -i), scale(w_c, r.unit(u).y(s), -i));
              if sign(w_c, r.unit(u).y(s)) = '0' then
                v.x(s) := add(w_c, r.unit(u).x(s), ys);
                v.y(s) := sub(w_c, r.unit(u).y(s), xs);
                v.a(s) := add(a_c, a_c, r.unit(u).a(s), arctan(2.0 ** (-i)) / MATH_2_PI);
              else
                v.x(s) := sub(w_c, r.unit(u).x(s), ys);
                v.y(s) := add(w_c, r.unit(u).y(s), xs);
                v.a(s) := add(a_c, a_c, r.unit(u).a(s), -arctan(2.0 ** (-i)) / MATH_2_PI);
              end if;
            end if;
          end loop;
        end loop;

        if at_last(r, u) then
          rin.unit(u).busy <= false;
          rin.unit(u).count <= 0;
          if u = units_c - 1 then
            rin.done <= true;
            rin.x <= v.x;
            rin.a <= v.a;
          else
            rin.unit(u + 1).busy <= true;
            rin.unit(u + 1).count <= 0;
            rin.unit(u + 1).x <= v.x;
            rin.unit(u + 1).y <= v.y;
            rin.unit(u + 1).a <= v.a;
          end if;
        else
          rin.unit(u).count <= v.count + 1;
          rin.unit(u).x <= v.x;
          rin.unit(u).y <= v.y;
          rin.unit(u).a <= v.a;
        end if;
      end if;
    end loop;

    -- Vectors with a negative real part are turned by half a turn
    if is_valid(in_c, in_i) then
      rin.unit(0).busy <= true;
      rin.unit(0).count <= 0;
      for c in 0 to in_c.channels - 1
      loop
        for b in 0 to in_c.samples_per_beat - 1
        loop
          z := complex_sample(in_c, in_i, c, b);
          i := b * in_c.channels + c;
          if sign(x_c, z.re) = '1' then
            rin.unit(0).x(i) <= neg(w_c, x_c, z.re);
            rin.unit(0).y(i) <= neg(w_c, x_c, z.im);
            rin.unit(0).a(i) <= to_q(a_c, -0.5);
          else
            rin.unit(0).x(i) <= resize(w_c, x_c, z.re);
            rin.unit(0).y(i) <= resize(w_c, x_c, z.im);
            rin.unit(0).a(i) <= zero(a_c);
          end if;
        end loop;
      end loop;
    end if;

    rin.out_valid <= r.done;
    if r.done then
      for s in 0 to samples_c - 1
      loop
        rin.magnitude(s) <= mul(magnitude_c.format, w_c, r.x(s),
                                scale_c * nsl_math.cordic.sincos_scale(steps_c), impl_c);
        rin.angle(s) <= resize(angle_out_c, a_c, r.a(s));
      end loop;
    end if;
  end process;

  magnitude_o <= transfer(magnitude_c, r.magnitude, valid => r.out_valid);
  angle_o <= transfer(angle_c, r.angle, valid => r.out_valid);

end architecture;
