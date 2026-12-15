library ieee;
use ieee.std_logic_1164.all;

library nsl_math, nsl_fixed_point;

-- Conversions between polar and rectangular coordinates.
--
-- rect_* give rectangular coordinates of a unit vector, scaled, for a
-- stream of angles. Angles follow nsl_signal_generator.sinus
-- conventions: in turns, read modulo 1, standing for the middle of
-- their LSB. For angle a with LSB q, the result is
-- (cos, sin)(2π (a + q / 2)) * scale, as a complex sample cos + j sin.
-- out_c must carry one complex sample per beat, of a signed format.
-- Both parts take its format following its policies. in_c must have a
-- single lane. Streams carry no sideband.
--
-- polar_cordic gives polar coordinates of complex samples.
package trigonometry is

  -- CORDIC steps for results of format c
  function rect_cordic_step_count(c : nsl_fixed_point.fixed_point.q_config_t)
    return positive;
  -- Format of rect_cordic scale_i for results of format c
  function rect_cordic_scale_config(c : nsl_fixed_point.fixed_point.q_config_t)
    return nsl_fixed_point.fixed_point.q_config_t;
  -- rect_cordic scale_i value for results of format c scaled by scale
  function rect_cordic_scale(c : nsl_fixed_point.fixed_point.q_config_t;
                             scale : real)
    return nsl_fixed_point.fixed_point.q_t;

  -- CORDIC steps of polar_cordic for results of formats magnitude and
  -- angle
  function polar_cordic_step_count(magnitude, angle : nsl_fixed_point.fixed_point.q_config_t)
    return positive;

  -- Pipelined quarter wave table, taking an angle every cycle. Each
  -- part is the table entry rounded at out_c's LSB following its
  -- rounding policy, then negated when needed. Angle LSB must be -3 or
  -- below. An input stream without ready requires an output stream
  -- without ready.
  component rect_table is
    generic(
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
  end component;

  -- Iterative CORDIC, taking an angle once the previous result is
  -- taken. in_c must have ready.
  --
  -- The scale is sampled with each angle from scale_i, of format
  -- rect_cordic_scale_config(out_c.format). It must be built by
  -- rect_cordic_scale(), which compensates the CORDIC gain.
  component rect_cordic is
    generic(
      in_c : nsl_fixed_point.stream.q_stream_config_t;
      out_c : nsl_fixed_point.stream.q_stream_config_t
      );
    port (
      clock_i: in std_ulogic;
      reset_n_i : in std_ulogic;

      scale_i : in nsl_fixed_point.fixed_point.q_t
        := rect_cordic_scale(out_c.format, 1.0);

      in_i : in nsl_fixed_point.stream.master_t;
      in_o : out nsl_fixed_point.stream.slave_t;

      out_o : out nsl_fixed_point.stream.master_t;
      out_i : in nsl_fixed_point.stream.slave_t := nsl_fixed_point.stream.accept(out_c, true)
      );
  end component;

  -- Polar coordinates of complex samples, by CORDIC.
  --
  -- For every sample z, the magnitude stream carries scale_c * |z| and
  -- the angle stream arg(z) / 2π, in turns modulo 1. The angle format
  -- has an MSB of -1: unsigned, it reads in [0, 1), signed, in
  -- [-1/2, 1/2). The magnitude is rounded following its format's
  -- policies, the angle following its rounding policy, wrapping. The
  -- angle of zero is undefined.
  --
  -- Input samples are complex, of any channels and samples per beat.
  -- Both outputs carry real samples of the same channels and samples
  -- per beat, in the same cycles. Streams carry no sideband nor ready.
  --
  -- Input beats are trusted to come at least spacing_c cycles apart.
  -- CORDIC steps are spread over as few units as this allows, each
  -- doing its steps in successive cycles: spacing_c = 1 gives a
  -- pipeline doing one step per cycle and stage, a spacing_c of at
  -- least polar_cordic_step_count() gives a single iterating unit.
  component polar_cordic is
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
  end component;

end package trigonometry;

package body trigonometry is

  function rect_cordic_step_count(c : nsl_fixed_point.fixed_point.q_config_t)
    return positive
  is
  begin
    -- Angle residue after the last step is below a quarter LSB
    return c.msb - c.lsb + 3;
  end function;

  function rect_cordic_scale_config(c : nsl_fixed_point.fixed_point.q_config_t)
    return nsl_fixed_point.fixed_point.q_config_t
  is
    constant guard_c : natural := nsl_math.arith.log2(rect_cordic_step_count(c) + 1);
  begin
    return nsl_fixed_point.fixed_point.sq(c.msb + 1, c.lsb - guard_c);
  end function;

  function rect_cordic_scale(c : nsl_fixed_point.fixed_point.q_config_t;
                             scale : real)
    return nsl_fixed_point.fixed_point.q_t
  is
  begin
    return nsl_fixed_point.fixed_point.to_q(
      rect_cordic_scale_config(c),
      nsl_math.cordic.sincos_scale(rect_cordic_step_count(c)) * scale);
  end function;

  function polar_cordic_step_count(magnitude, angle : nsl_fixed_point.fixed_point.q_config_t)
    return positive
  is
    -- Residue after step n - 1 is below 2 ** -(n - 1) radians
    constant angle_steps_c : integer := 2 - angle.lsb;
    -- Magnitude is off by a factor cos(residue)
    constant magnitude_steps_c : integer := (magnitude.msb - magnitude.lsb) / 2 + 2;
  begin
    if angle_steps_c > magnitude_steps_c then
      return angle_steps_c;
    end if;
    return magnitude_steps_c;
  end function;

end package body;
