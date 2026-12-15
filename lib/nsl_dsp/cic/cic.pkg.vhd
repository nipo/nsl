library ieee;
use ieee.std_logic_1164.all;

library nsl_fixed_point;

-- Cascaded integrator-comb filters over fixed point sample streams.
package cic is

  -- Bits a CIC filter grows its input by, ceil(log2((R * M) ** N))
  function cic_growth(stages, decimation: positive;
                      differential_delay: positive := 1) return natural;
  -- DC gain of cic_decimator, (R * M) ** N / 2 ** cic_growth(), 1
  -- when R * M is a power of two
  function cic_dc_gain(stages, decimation: positive;
                       differential_delay: positive := 1) return real;

  -- CIC decimator of N = stages_c stages, decimation R = decimation_c
  -- and differential delay M = differential_delay_c.
  --
  -- Every channel, and every part of complex samples, is filtered on
  -- its own. Counting samples x(n) of a channel from n = 0 after
  -- reset, the filter computes for every n = R * m + R - 1
  --
  --   y = 2 ** -cic_growth() * sum(k) h(k) * x(n - k)
  --
  -- with x before reset being zero and h the impulse response of N
  -- cascaded moving sums of R * M samples. The computation is exact,
  -- in modular arithmetic of cic_growth() bits more than the input.
  -- y is in the range of the input format, with cic_growth() more
  -- fractional bits. It is brought into out_c's format following its
  -- rounding and overflow policies.
  --
  -- Both streams have the same channels and complexity, and carry no
  -- sideband nor ready. The input has one or two samples per beat, no
  -- more than R, the output one.
  component cic_decimator is
    generic(
      in_c : nsl_fixed_point.stream.q_stream_config_t;
      out_c : nsl_fixed_point.stream.q_stream_config_t;
      stages_c : positive;
      decimation_c : positive;
      differential_delay_c : positive := 1
      );
    port(
      clock_i: in std_ulogic;
      reset_n_i : in std_ulogic;

      in_i : in nsl_fixed_point.stream.master_t;
      out_o : out nsl_fixed_point.stream.master_t
      );
  end component;

end package;

package body cic is

  function cic_growth(stages, decimation: positive;
                      differential_delay: positive := 1) return natural
  is
    -- Exact while below 2 ** 53
    constant gain : real := real(decimation * differential_delay) ** stages;
    variable bits : natural := 0;
  begin
    while 2.0 ** bits < gain
    loop
      bits := bits + 1;
    end loop;
    assert bits <= 52
      report "cic_growth: filter grows more than 52 bits"
      severity failure;
    return bits;
  end function;

  function cic_dc_gain(stages, decimation: positive;
                       differential_delay: positive := 1) return real
  is
  begin
    return (real(decimation * differential_delay) ** stages)
      / (2.0 ** cic_growth(stages, decimation, differential_delay));
  end function;

end package body;
