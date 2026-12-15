library ieee;
use ieee.std_logic_1164.all;

library nsl_fixed_point;

-- Changes the count of samples per beat of a fixed point sample
-- stream.
package gearbox is

  -- Samples cross in order, along with their lane sideband. The output
  -- has an integer multiple or an integer fraction of the input
  -- samples per beat. Both streams have the same format, channels,
  -- complexity and lane sideband width, serializations may differ.
  --
  -- Gathering, an output beat is sent once its last input beat is
  -- taken. TLAST may only be set on that input beat, and is carried to
  -- the output beat. Splitting, an input beat gives successive output
  -- beats, TLAST is set on the last one if it was on the input beat.
  --
  -- An input stream without ready requires an output stream without
  -- ready. Then, splitting by k, input beats must come at least k
  -- cycles apart. Beat sideband, TID and TDEST are not supported.
  component q_stream_gearbox is
    generic(
      in_c : nsl_fixed_point.stream.q_stream_config_t;
      out_c : nsl_fixed_point.stream.q_stream_config_t
      );
    port(
      clock_i : in std_ulogic;
      reset_n_i : in std_ulogic;

      in_i : in nsl_fixed_point.stream.master_t;
      in_o : out nsl_fixed_point.stream.slave_t;

      out_o : out nsl_fixed_point.stream.master_t;
      out_i : in nsl_fixed_point.stream.slave_t := nsl_fixed_point.stream.accept(out_c, true)
      );
  end component;

end package gearbox;
