library ieee;
use ieee.std_logic_1164.all;

library nsl_math, nsl_fixed_point;

-- Filter banks over fixed point sample streams.
package channelizer is

  -- Critically sampled polyphase filter bank of M = 2 ** channels_l2_c
  -- channels, M times decimated.
  --
  -- Counting samples x(n) from n = 0 after reset, frame m of the
  -- output carries M complex beats, channel c being
  --
  --   X(c, m) = sum(n) h(m M + M - 1 - n) * x(n) * exp(-2 j pi c n / M)
  --
  -- with h the prototype low-pass coefs_c of K M taps or less: the
  -- band of width 1 / M around c / M of the input sample rate, brought
  -- to zero frequency. Channels above M / 2 stand for negative
  -- frequencies. TLAST of the output, if any, marks channel M - 1.
  --
  -- This is nsl_dsp.fir.polyphase_fir followed by
  -- nsl_dsp.fft.fft_streaming, see them for timing and precision.
  -- Filtered samples between both take format filtered_c.
  --
  -- Input samples are real or complex, of one channel, one per beat.
  -- Streams carry no sideband nor ready.
  component polyphase_channelizer is
    generic(
      in_c : nsl_fixed_point.stream.q_stream_config_t;
      out_c : nsl_fixed_point.stream.q_stream_config_t;
      channels_l2_c : positive;
      coefs_c : nsl_math.real_ext.real_vector;
      coef_lsb_c : integer;
      filtered_c : nsl_fixed_point.fixed_point.q_config_t;
      ram_min_depth_c : positive := 16;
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
