library ieee;
use ieee.std_logic_1164.all;

library nsl_fixed_point;

-- Frequency translation of fixed point sample streams.
--
-- Streams carry no sideband nor ready. Every value is brought into out_c's format following
-- its rounding and overflow policies: an output one bit wider than
-- the input holds negated values exactly.
package mixer is

  -- Multiplies sample n of every channel, counted from 0 after reset,
  -- by j ** n if up_c, by (-j) ** n otherwise: the spectrum moves by a
  -- quarter of the sample rate, up or down.
  --
  -- Input samples are real or complex, output samples complex. Both
  -- streams have the same channels and samples per beat. Results come
  -- one cycle after their samples.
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
  -- streams have the same layout. Results come one cycle after their
  -- samples.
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

  -- Product of complex samples carried in one stream.
  --
  -- in_c carries 2 * C complex channels, out_c C, with the same
  -- samples per beat. For every sample, output channel c is the
  -- product of input channels c and C + c, or of channel c and the
  -- conjugate of channel C + c if conjugate_c. Streams built by
  -- nsl_fixed_point.stream.merge_channels() from a signal and an
  -- oscillator have this layout.
  --
  -- The product is exact, then brought into out_c's format. impl_c
  -- picks the count of multipliers per product. Results come two
  -- cycles after their samples.
  component complex_mixer is
    generic(
      in_c : nsl_fixed_point.stream.q_stream_config_t;
      out_c : nsl_fixed_point.stream.q_stream_config_t;
      conjugate_c : boolean := false;
      impl_c : nsl_fixed_point.fixed_point.q_impl_t := nsl_fixed_point.fixed_point.q_impl_default_c
      );
    port(
      clock_i: in std_ulogic;
      reset_n_i : in std_ulogic;

      in_i : in nsl_fixed_point.stream.master_t;
      out_o : out nsl_fixed_point.stream.master_t
      );
  end component;

end package;
