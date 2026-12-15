library ieee;
use ieee.std_logic_1164.all;

library nsl_math, nsl_fixed_point;

package fir is

  -- Decimating FIR filter over fixed point sample streams.
  --
  -- Every sample taken from in_i is one sample x. For every
  -- decimation_c samples, counted from reset, the filter computes
  --
  --   y = sum(k = 0 .. N - 1) h(k) * x(n - k)
  --
  -- where x(n) is the sample completing the group, x(n - k) the k-th
  -- one before it (zero before reset) and h(k) the k-th element of
  -- coefs_c from the left. y is sent on out_o, then the next sample
  -- may complete a group.
  --
  -- Coefficients are rounded to multiples of 2 ** coef_lsb_c, ties to
  -- even. The sum is exact, y is then brought into out_c's format
  -- following its rounding and overflow policies. impl_c steers how
  -- products by coefficients are built.
  --
  -- Streams have a single lane and carry no sideband. Input may take
  -- any fixed point format. An input stream without ready requires an
  -- output stream without ready. Without backpressure on out_o, a
  -- sample is taken every cycle in_i is valid.
  --
  -- The sum is a single cycle of N multiplications and their addition:
  -- this is a reference structure, sized for moderate N.
  component fir_decimator is
    generic(
      in_c : nsl_fixed_point.stream.q_stream_config_t;
      out_c : nsl_fixed_point.stream.q_stream_config_t;
      coefs_c : nsl_math.real_ext.real_vector;
      coef_lsb_c : integer;
      decimation_c : positive := 1;
      impl_c : nsl_fixed_point.fixed_point.q_impl_t := nsl_fixed_point.fixed_point.q_impl_default_c
      );
    port(
      clock_i: in std_ulogic;
      reset_n_i : in std_ulogic;

      in_i : in nsl_fixed_point.stream.master_t;
      in_o : out nsl_fixed_point.stream.slave_t;

      out_o : out nsl_fixed_point.stream.master_t;
      out_i : in nsl_fixed_point.stream.slave_t := nsl_fixed_point.stream.accept(out_c, true)
      );
  end component;

  -- Half-band decimator by two over fixed point sample streams.
  --
  -- Every channel, and every part of complex samples, is filtered on
  -- its own. Counting samples x(n) of a channel from n = 0 after
  -- reset, the filter computes for every odd n
  --
  --   y = sum(k = 0 .. N - 1) h(k) * x(n - k)
  --
  -- with x before reset being zero and h(k) the k-th element of
  -- coefs_c from the left.
  --
  -- coefs_c must be a half-band filter as quantized: an odd length N
  -- with N mod 4 = 3, symmetric, and zero at every even distance from
  -- the center but the center itself. Coefficients are rounded to
  -- multiples of 2 ** coef_lsb_c, ties to even. The sum is exact, y is
  -- then brought into out_c's format following its rounding and
  -- overflow policies. impl_c steers how products by coefficients are
  -- built.
  --
  -- Both streams have the same channels and the same complexity, and
  -- carry no sideband nor ready. An input of P samples per beat gives
  -- an output of P / 2 samples per beat for even P, one beat for every
  -- two input beats for P = 1. Other values of P are not supported.
  --
  -- Results come two cycles after the beat bringing their last sample.
  component halfband_decimator is
    generic(
      in_c : nsl_fixed_point.stream.q_stream_config_t;
      out_c : nsl_fixed_point.stream.q_stream_config_t;
      coefs_c : nsl_math.real_ext.real_vector;
      coef_lsb_c : integer;
      impl_c : nsl_fixed_point.fixed_point.q_impl_t := nsl_fixed_point.fixed_point.q_impl_default_c
      );
    port(
      clock_i: in std_ulogic;
      reset_n_i : in std_ulogic;

      in_i : in nsl_fixed_point.stream.master_t;
      out_o : out nsl_fixed_point.stream.master_t
      );
  end component;

  -- FIR filter shared over the channels of a stream in time.
  --
  -- Every channel, and every part of complex samples, is filtered on
  -- its own with the same coefficients. Counting samples x(n) of a
  -- channel from n = 0 after reset, the filter computes for every n
  --
  --   y = sum(k = 0 .. N - 1) h(k) * x(n - k)
  --
  -- with x before reset being zero and h(k) the k-th element of
  -- coefs_c from the left. Coefficients are rounded to multiples of
  -- 2 ** coef_lsb_c, ties to even. The sum is exact, y is then brought
  -- into out_c's format following its rounding and overflow policies.
  --
  -- Input beats are trusted to come at least spacing_c cycles apart.
  -- Every input beat starts the computation of its results over the
  -- next spacing_c cycles at most, with as few multipliers as this
  -- allows. Results of all channels are sent together in one beat the
  -- cycle after the last one is computed.
  --
  -- Both streams have the same channels and complexity, one sample per
  -- beat, and carry no sideband nor ready.
  component fir_multiplexed is
    generic(
      in_c : nsl_fixed_point.stream.q_stream_config_t;
      out_c : nsl_fixed_point.stream.q_stream_config_t;
      coefs_c : nsl_math.real_ext.real_vector;
      coef_lsb_c : integer;
      spacing_c : positive;
      impl_c : nsl_fixed_point.fixed_point.q_impl_t := nsl_fixed_point.fixed_point.q_impl_default_c
      );
    port(
      clock_i: in std_ulogic;
      reset_n_i : in std_ulogic;

      in_i : in nsl_fixed_point.stream.master_t;
      out_o : out nsl_fixed_point.stream.master_t
      );
  end component;

  -- Polyphase FIR filter over M = branches_c branches, the front of a
  -- polyphase filter bank.
  --
  -- Counting samples x(n) from n = 0 after reset, sample n belongs to
  -- branch i = n mod M and gives
  --
  --   y(n) = sum(k = 0 .. K - 1) h(k M + M - 1 - i) * x(n - k M)
  --
  -- with x before reset being zero and h(r) the r-th element of
  -- coefs_c from the left, coefs_c being padded with zeros to K M
  -- coefficients. Branch i is filtered by every M-th coefficient, on
  -- every M-th sample. A forward M points transform of frames of M
  -- results, aligned on n = 0, gives a filter bank of M channels.
  --
  -- Coefficients are rounded to multiples of 2 ** coef_lsb_c, ties to
  -- even. The sum is exact, y is then brought into out_c's format
  -- following its rounding and overflow policies. Results come two
  -- cycles after their samples. TLAST of the input, if any, must mark
  -- samples of branch M - 1. TLAST of the output, if any, marks them.
  --
  -- Streams carry real or complex samples, the same, of one channel,
  -- one per beat, without sideband nor ready. Delay lines of at least
  -- ram_min_depth_c values are stored in RAM.
  component polyphase_fir is
    generic(
      in_c : nsl_fixed_point.stream.q_stream_config_t;
      out_c : nsl_fixed_point.stream.q_stream_config_t;
      branches_c : positive;
      coefs_c : nsl_math.real_ext.real_vector;
      coef_lsb_c : integer;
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
