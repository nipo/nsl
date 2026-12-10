library ieee;
use ieee.std_logic_1164.all;

library nsl_math, nsl_fixed_point;
use nsl_math.fixed.all;

package box is

  -- Moving average over the last 2 ** count_l2_c samples taken from
  -- in_i, samples before reset counting as zero:
  --
  --   y(n) = sum(k = 0 .. 2 ** count_l2_c - 1) x(n - k) / 2 ** count_l2_c
  --
  -- The sum is exact, y is then brought into out_c's format following
  -- its rounding and overflow policies.  y is sent on out_o after
  -- every sample, out_o keeps the last result between beats.
  --
  -- Past samples are held in a RAM.
  --
  -- Streams have a single lane and carry no sideband.  An input
  -- stream without ready requires an output stream without ready.
  -- Without backpressure on out_o, a sample is taken every cycle in_i
  -- is valid.
  component box_filter is
    generic(
      in_c : nsl_fixed_point.stream.q_stream_config_t;
      out_c : nsl_fixed_point.stream.q_stream_config_t;
      count_l2_c : positive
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

  -- This a box filter, i.e. a moving average.
  -- It only supports power-of-two number of terms.
  component box_ufixed is
    generic(
      count_l2_c : natural
      );
    port(
      clock_i: in std_ulogic;
      reset_n_i : in std_ulogic;

      valid_i : in std_ulogic := '1';
      in_i : in ufixed;
      out_o : out ufixed
      );
  end component;

  -- This a box filter, i.e. a moving average.
  -- It only supports power-of-two number of terms.
  component box_sfixed is
    generic(
      count_l2_c : natural
      );
    port(
      clock_i: in std_ulogic;
      reset_n_i : in std_ulogic;

      valid_i : in std_ulogic := '1';
      in_i : in sfixed;
      out_o : out sfixed
      );
  end component;

end package;
