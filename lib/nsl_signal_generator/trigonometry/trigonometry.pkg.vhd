library ieee;
use ieee.std_logic_1164.all;

library nsl_math, nsl_fixed_point;

-- Rectangular coordinates of a unit vector, scaled, for a stream of
-- angles.
--
-- Angles follow nsl_signal_generator.sinus conventions: in turns, read
-- modulo 1, standing for the middle of their LSB. For angle a with LSB
-- q, the result is (cos, sin)(2π (a + q / 2)) * scale, as a complex
-- sample cos + j sin.
--
-- out_c carries complex samples: it must have two lanes, real part
-- first, of a signed format. Both parts take its format following its
-- policies. in_c must have a single lane. Streams carry no sideband.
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

end package body;
