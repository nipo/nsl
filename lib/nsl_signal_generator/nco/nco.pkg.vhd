library ieee;
use ieee.std_logic_1164.all;

library nsl_fixed_point;

package nco is

  -- Numerically controlled oscillator: a sinus of a phase accumulator.
  --
  -- Every sample taken from out_o advances the phase by
  -- angle_increment_i, in turns (radians / 2π) of format increment_c,
  -- taken modulo 1. A signed increment runs backwards. The phase
  -- starts at 0 on reset.
  --
  -- The sinus of the phase, with its trim_bits_c LSBs truncated, is
  -- computed by nsl_signal_generator.sinus.sinus_stream with scale_c
  -- and implementation_c. out_c must have a single lane.
  component nco_sinus is
    generic (
      increment_c : nsl_fixed_point.fixed_point.q_config_t;
      out_c : nsl_fixed_point.stream.q_stream_config_t;
      scale_c : real := 1.0;
      trim_bits_c : natural := 0;
      implementation_c : string := "table"
      );
    port (
      clock_i: in std_ulogic;
      reset_n_i : in std_ulogic;

      angle_increment_i : in nsl_fixed_point.fixed_point.q_t;

      out_o : out nsl_fixed_point.stream.master_t;
      out_i : in nsl_fixed_point.stream.slave_t := nsl_fixed_point.stream.accept(out_c, true)
      );
  end component;

end package nco;
