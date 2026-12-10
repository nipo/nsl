library ieee;
use ieee.std_logic_1164.all;

library nsl_math, nsl_fixed_point;
use nsl_math.fixed.all;

package rc is

  -- First order low pass filter, the discrete form of an RC circuit.
  --
  -- Every sample x taken from in_i moves the output y by a fraction
  -- of its distance to x:
  --
  --   y(n) = y(n - 1) + (x(n) - y(n - 1)) * 2 ** -smoothing_l2_c
  --
  -- with y = 0 at reset.  The time constant, in samples, is about
  -- 2 ** smoothing_l2_c - 1: a step reaches 63% of its height after
  -- that many samples.  DC gain is unity: on a constant input, y
  -- settles to x within one input LSB, from above, so an output
  -- having the input LSB and truncating gives x back exactly.
  --
  -- y is held with smoothing_l2_c guard bits below the finer of input
  -- and output LSBs, then brought into out_c's format following its
  -- rounding and overflow policies.  y is sent on out_o after every
  -- sample, out_o keeps the last result between beats.
  --
  -- Streams have a single lane and carry no sideband.  An input
  -- stream without ready requires an output stream without ready.
  -- Without backpressure on out_o, a sample is taken every cycle in_i
  -- is valid.
  component rc_filter is
    generic(
      in_c : nsl_fixed_point.stream.q_stream_config_t;
      out_c : nsl_fixed_point.stream.q_stream_config_t;
      smoothing_l2_c : positive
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

  -- smoothing_l2_c for a given cutoff frequency at a given sample
  -- rate: the smallest one giving a time constant of at least
  -- 1 / cutoff_frequency, i.e. a cutoff at most cutoff_frequency.
  function smoothing_l2_from_frequency(cutoff_frequency : real;
                                       sample_rate : real) return positive;

  -- This is a RC filter. Its main characteristic is the time
  -- constant, when output reaches 63% of target value.
  --
  -- Implementation is more optimal when tau_c is 2^n - 1 (whatever n)
  --
  -- input and output ranges may not match. All calculation is
  -- performed on input range and tau_c dynamic range.
  component rc_ufixed is
    generic(
      -- Time constant, in cycles.
      -- Smoothing factor will be 1/(tau_c+1).
      tau_c : natural
      );
    port(
      clock_i: in std_ulogic;
      reset_n_i : in std_ulogic;

      valid_i : in std_ulogic := '1';
      in_i : in ufixed;
      out_o : out ufixed
      );
  end component;    

  component rc_sfixed is
    generic(
      -- Time constant, in cycles.
      -- Smoothing factor will be 1/(tau_c+1).
      tau_c : natural
      );
    port(
      clock_i: in std_ulogic;
      reset_n_i : in std_ulogic;

      valid_i : in std_ulogic := '1';
      in_i : in sfixed;
      out_o : out sfixed
      );
  end component;    
  
  -- Calculate tau_c constant suitable for rc_ufixed in
  -- accordance to cutoff frequency and instance running frequency.
  --
  -- Optionally return next power-of-two-minus-one value.
  -- This may lower cutoff frequency.
  function tau_from_frequency(cutoff_frequency : real;
                              run_frequency : real;
                              use_next_pow2m1 : boolean := false)
    return natural;
  
end package rc;

package body rc is

  function smoothing_l2_from_frequency(cutoff_frequency : real;
                                       sample_rate : real) return positive
  is
    constant tau_samples : integer := integer(sample_rate / cutoff_frequency);
  begin
    assert tau_samples >= 1
      report "rc: cutoff frequency is above what is achievable"
      severity failure;

    return nsl_math.arith.max(1, nsl_math.arith.log2(tau_samples + 1));
  end function;

  function tau_from_frequency(cutoff_frequency : real;
                              run_frequency : real;
                              use_next_pow2m1 : boolean := false)
    return natural
  is
    constant tau_sec : real := 1.0 / cutoff_frequency;
    constant tau_cycles : integer := integer(tau_sec * run_frequency);
  begin
    assert tau_cycles >= 1
      report "Cutoff frequency is above what is achievable"
      severity failure;

    if use_next_pow2m1 then
      return 2 ** (nsl_math.arith.log2(tau_cycles)) - 1;
    end if;

    return tau_cycles;
  end function;

end package body;
