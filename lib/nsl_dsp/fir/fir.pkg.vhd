library ieee;
use ieee.std_logic_1164.all;

library nsl_math;
use nsl_math.fixed.all;

package fir is

  -- Decimating FIR filter.
  --
  -- Every valid_i cycle takes one sample x. For every decimation_c samples,
  -- counted from reset, the filter computes
  --
  --   y = sum(k = 0 .. N - 1) h(k) * x(n - k)
  --
  -- where x(n) is the sample completing the group, x(n - k) the k-th one
  -- before it (zero before reset) and h(k) the k-th element of coefs_c
  -- from the left. valid_o pulses for one cycle, the
  -- cycle after that sample, with y on out_o until the next result.
  --
  -- Coefficients are rounded to multiples of 2 ** coef_right_c, half away
  -- from zero. The sum is exact; y is then truncated towards minus
  -- infinity to out_o'right and saturated to out_o's range.
  --
  -- The sum is a single cycle of N multiplications and their addition:
  -- this is a reference structure, sized for moderate N.
  component fir_decimator_sfixed is
    generic(
      coefs_c : nsl_math.real_ext.real_vector;
      coef_right_c : integer;
      decimation_c : positive := 1
      );
    port(
      clock_i: in std_ulogic;
      reset_n_i : in std_ulogic;

      valid_i : in std_ulogic := '1';
      in_i : in sfixed;

      valid_o : out std_ulogic;
      out_o : out sfixed
      );
  end component;

end package;
