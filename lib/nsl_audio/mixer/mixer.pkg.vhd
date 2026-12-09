library ieee;
use ieee.std_logic_1164.all;

library nsl_amba, nsl_audio, nsl_fixed_point, work;

-- Mixing blocks for framed PCM streams.
package mixer is

  -- Mixes two PCM streams of the same channel count, taking framing,
  -- sideband, TID and TDEST from input A. Gains are fixed point values
  -- of format gain_format_c supplied at run time. The mix is computed
  -- exactly, then rounded and overflows as the outgoing format states.
  component pcm_mixer is
    generic(
      in_a_config_c : nsl_fixed_point.stream.q_stream_config_t;
      in_b_config_c : nsl_fixed_point.stream.q_stream_config_t;
      out_config_c : nsl_fixed_point.stream.q_stream_config_t;
      gain_format_c : nsl_fixed_point.fixed_point.q_config_t
      );
    port(
      reset_n_i : in std_ulogic;
      clock_i : in std_ulogic;

      in_a_i : in nsl_amba.axi4_stream.master_t;
      in_a_o : out nsl_amba.axi4_stream.slave_t;

      in_b_i : in nsl_amba.axi4_stream.master_t;
      in_b_o : out nsl_amba.axi4_stream.slave_t;

      out_o : out nsl_amba.axi4_stream.master_t;
      out_i : in nsl_amba.axi4_stream.slave_t;

      gain_a_i : in nsl_fixed_point.fixed_point.q_t;
      gain_b_i : in nsl_fixed_point.fixed_point.q_t
      );
  end component;

end package mixer;
