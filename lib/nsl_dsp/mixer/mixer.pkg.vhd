library ieee;
use ieee.std_logic_1164.all;

library nsl_fixed_point;

-- Frequency translation of fixed point sample streams.
--
-- Streams carry no sideband nor ready. Results come one cycle after
-- their samples. Every value is brought into out_c's format following
-- its rounding and overflow policies: an output one bit wider than
-- the input holds negated values exactly.
package mixer is

  -- Multiplies sample n of every channel, counted from 0 after reset,
  -- by j ** n if up_c, by (-j) ** n otherwise: the spectrum moves by a
  -- quarter of the sample rate, up or down.
  --
  -- Input samples are real or complex, output samples complex. Both
  -- streams have the same channels and samples per beat.
  component quarter_rate_mixer is
    generic(
      in_c : nsl_fixed_point.stream.q_stream_config_t;
      out_c : nsl_fixed_point.stream.q_stream_config_t;
      up_c : boolean
      );
    port(
      clock_i: in std_ulogic;
      reset_n_i : in std_ulogic;

      in_i : in nsl_fixed_point.stream.master_t;
      out_o : out nsl_fixed_point.stream.master_t
      );
  end component;

  -- Conjugates every complex sample, mirroring the spectrum. Both
  -- streams have the same layout.
  component conjugate is
    generic(
      in_c : nsl_fixed_point.stream.q_stream_config_t;
      out_c : nsl_fixed_point.stream.q_stream_config_t
      );
    port(
      clock_i: in std_ulogic;
      reset_n_i : in std_ulogic;

      in_i : in nsl_fixed_point.stream.master_t;
      out_o : out nsl_fixed_point.stream.master_t
      );
  end component;

end package;
