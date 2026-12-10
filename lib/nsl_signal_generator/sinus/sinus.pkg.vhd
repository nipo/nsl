library ieee;
use ieee.std_logic_1164.all;

library nsl_math, nsl_fixed_point;

-- Sinus of a stream of angles.
--
-- Angles are in turns, i.e. radians / 2π. Only bits of weight 2^-1
-- and below are used, so an angle in any format, signed or not, reads
-- as its value modulo 1. An angle stands for the middle of its LSB:
-- the result for angle a with LSB q is sin(2π (a + q / 2)) * scale_c.
-- This keeps a truncated phase unbiased and tables symmetric.
--
-- Results take out_c's format following its policies. out_c must be
-- signed.
--
-- Implementations are pipelined: they take an angle every cycle and
-- give results in order after a constant latency. Under backpressure,
-- the whole pipeline stalls.
--
-- Streams have a single lane and carry no sideband. An input stream
-- without ready requires an output stream without ready.
package sinus is

  -- Quarter wave table. The result is the table entry rounded at
  -- out_c's LSB following its rounding policy, then negated when
  -- needed. angle lsb must be -3 or below.
  component sinus_stream_table is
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
  end component;

  -- Quarter wave table of 2 ** lookup_bits_c entries holding
  -- table_bits_c bits of magnitude, linearly interpolated between
  -- entries.
  component sinus_stream_table_interpolated is
    generic (
      in_c : nsl_fixed_point.stream.q_stream_config_t;
      out_c : nsl_fixed_point.stream.q_stream_config_t;
      scale_c : real := 1.0;
      lookup_bits_c : positive := 9;
      table_bits_c : positive := 16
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

  -- Unrolled CORDIC, one stage per step.
  component sinus_stream_cordic is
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
  end component;

  -- One of the above, implementation_c is "table",
  -- "table_interpolated" or "cordic"
  component sinus_stream is
    generic (
      in_c : nsl_fixed_point.stream.q_stream_config_t;
      out_c : nsl_fixed_point.stream.q_stream_config_t;
      scale_c : real := 1.0;
      implementation_c : string := "table"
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

  -- Angle of format c as its value modulo 1, unsigned, with the
  -- same LSB
  function turn_config(c: nsl_fixed_point.fixed_point.q_config_t)
    return nsl_fixed_point.fixed_point.q_config_t;

  -- sin(2π (i + 1/2) / 2 ** (address_width + 2)) * scale, for i in
  -- [0 .. 2 ** address_width): the first quarter of a period sampled
  -- at the middle of 2 ** address_width steps.
  function quarter_sinus(address_width: natural; scale: real)
    return nsl_math.real_ext.real_vector;

end package sinus;

package body sinus is

  function turn_config(c: nsl_fixed_point.fixed_point.q_config_t)
    return nsl_fixed_point.fixed_point.q_config_t
  is
  begin
    return nsl_fixed_point.fixed_point.q_config(
      -1, c.lsb, false,
      nsl_fixed_point.fixed_point.Q_ROUND_TRUNCATE,
      nsl_fixed_point.fixed_point.Q_OVERFLOW_WRAP);
  end function;

  function quarter_sinus(address_width: natural; scale: real)
    return nsl_math.real_ext.real_vector
  is
    variable ret : nsl_math.real_ext.real_vector(0 to 2 ** address_width - 1);
  begin
    for i in ret'range
    loop
      ret(i) := ieee.math_real.sin((real(i) + 0.5) / real(2 ** address_width)
                                   * ieee.math_real.MATH_PI_OVER_2) * scale;
    end loop;
    return ret;
  end function;

end package body sinus;
