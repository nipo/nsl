library ieee;
use ieee.std_logic_1164.all;

library nsl_fixed_point;

-- Merging of fixed point sample streams.
package merger is

  -- Streams of in_c side by side as one stream of out_c, laid out as
  -- nsl_fixed_point.stream.merge_channels() does, for inputs that do
  -- not present their beats in the same cycles.
  --
  -- Every input has storage for depth_c beats. An output beat is sent
  -- once all inputs have a stored beat, the cycle after the last of
  -- them is taken. Lane sideband follows its samples. Beat sideband,
  -- TID, TDEST and TLAST are not supported.
  --
  -- An input stream without ready requires an output stream without
  -- ready. Then, no input may get more than depth_c beats ahead of
  -- the slowest one.
  component q_stream_merger is
    generic(
      in_c : nsl_fixed_point.stream.q_stream_config_t;
      out_c : nsl_fixed_point.stream.q_stream_config_t;
      inputs_c : positive;
      depth_c : positive := 2
      );
    port(
      clock_i : in std_ulogic;
      reset_n_i : in std_ulogic;

      in_i : in nsl_fixed_point.stream.master_vector(0 to inputs_c - 1);
      in_o : out nsl_fixed_point.stream.slave_vector(0 to inputs_c - 1);

      out_o : out nsl_fixed_point.stream.master_t;
      out_i : in nsl_fixed_point.stream.slave_t := nsl_fixed_point.stream.accept(out_c, true)
      );
  end component;

end package merger;
