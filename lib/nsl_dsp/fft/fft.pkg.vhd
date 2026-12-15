library ieee;
use ieee.std_logic_1164.all;

library nsl_fixed_point;

-- Fast Fourier transforms over fixed point sample streams.
package fft is

  -- Format holding every bin of an N = 2 ** size_l2 points transform
  -- of samples of format c
  function fft_config(c : nsl_fixed_point.fixed_point.q_config_t;
                      size_l2 : natural) return nsl_fixed_point.fixed_point.q_config_t;

  -- Streaming FFT of N = 2 ** size_l2_c points, radix 2 with single
  -- path delay feedback, taking one sample per beat.
  --
  -- Input samples form frames of N samples, counted from reset; TLAST
  -- of the input, if any, must mark frame ends. For every frame x(n),
  -- the output carries the N bins
  --
  --   X(k) = sum(n = 0 .. N - 1) x(n) * exp(-+ 2 j pi n k / N)
  --
  -- in frames of N beats, exp(+ ...) if inverse_c, unscaled. TLAST of
  -- the output, if any, marks the last bin of a frame. Bins come in
  -- natural order if natural_order_c, in bit reversed order otherwise.
  -- They are computed with guard bits below out_c's LSB, then brought
  -- into out_c's format following its policies: fft_config() of the
  -- input format holds all of them.
  --
  -- The transform advances on input samples: bins of a frame come out
  -- as samples of the next frame are taken, one frame later again in
  -- natural order.
  --
  -- Input samples are real or complex, output samples complex, one
  -- channel. Streams carry no sideband nor ready. Delay lines of at
  -- least ram_min_depth_c values are stored in RAM.
  component fft_streaming is
    generic(
      in_c : nsl_fixed_point.stream.q_stream_config_t;
      out_c : nsl_fixed_point.stream.q_stream_config_t;
      size_l2_c : positive;
      inverse_c : boolean := false;
      natural_order_c : boolean := true;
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

package body fft is

  function fft_config(c : nsl_fixed_point.fixed_point.q_config_t;
                      size_l2 : natural) return nsl_fixed_point.fixed_point.q_config_t
  is
  begin
    -- Magnitudes grow by N, components by up to sqrt(2) more
    return nsl_fixed_point.fixed_point.sq(c.msb + size_l2 + 1, c.lsb);
  end function;

end package body;
