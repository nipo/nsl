library ieee;
use ieee.math_real.all;

library nsl_math;
use nsl_math.real_ext.all;

-- FIR filter design, for computing coefficients at elaboration.
--
-- Frequencies are fractions of the sample rate the filter runs at,
-- from 0 to 0.5, unless told otherwise. Coefficients are real, from
-- h(0) on the left, and filters returned here are linear phase: odd
-- tap counts, symmetric. Attenuations are in dB, positive.
package fir_design is

  -- Kaiser window shape for a stopband attenuation
  function kaiser_beta(attenuation: real) return real;
  -- Kaiser's estimate of the tap count a windowed filter needs for a
  -- stopband attenuation and a transition band width, made odd
  function kaiser_taps(attenuation, transition: real) return positive;
  function kaiser_window(taps: positive; beta: real) return real_vector;

  -- Windowed-sinc low-pass with a cutoff at half amplitude, unity DC
  -- gain
  function lowpass(taps: positive; cutoff: real; beta: real) return real_vector;

  -- Half-band low-pass: cutoff at a quarter of the sample rate, center
  -- tap of exactly 1/2, every other tap away from it exactly 0, unity
  -- DC gain. taps must be 3 more than a multiple of 4, so that the
  -- outer taps are not zero.
  function halfband(taps: positive; beta: real) return real_vector;
  -- Smallest valid half-band tap count for which halfband() with
  -- kaiser_beta(attenuation) reaches the attenuation over its
  -- stopband, from 1/4 + transition/2 to 1/2
  function halfband_taps(attenuation, transition: real) return positive;

  -- Gain of a CIC filter of stages stages, decimating by decimation
  -- with a differential delay, normalized to unity DC gain. f is a
  -- fraction of the CIC input sample rate.
  function cic_response(f: real;
                        stages: positive;
                        decimation: positive;
                        differential_delay: positive := 1) return real;

  -- Low-pass running after a CIC filter, at its output sample rate,
  -- whose gain is the inverse of the CIC response up to cutoff and
  -- zero above, windowed to taps. Unity DC gain.
  function cic_compensation(taps: positive;
                            stages: positive;
                            decimation: positive;
                            differential_delay: positive;
                            cutoff: real;
                            beta: real) return real_vector;

  -- Gain of a filter at f
  function magnitude(coefs: real_vector; f: real) return real;

end package fir_design;

package body fir_design is

  function bessel_i0(x: real) return real
  is
    variable term : real := 1.0;
    variable sum : real := 1.0;
    variable k : real := 1.0;
  begin
    loop
      term := term * (x / (2.0 * k)) ** 2;
      sum := sum + term;
      exit when term < sum * 1.0e-17;
      k := k + 1.0;
    end loop;
    return sum;
  end function;

  function kaiser_beta(attenuation: real) return real
  is
  begin
    if attenuation > 50.0 then
      return 0.1102 * (attenuation - 8.7);
    elsif attenuation >= 21.0 then
      return 0.5842 * (attenuation - 21.0) ** 0.4 + 0.07886 * (attenuation - 21.0);
    end if;
    return 0.0;
  end function;

  function kaiser_taps(attenuation, transition: real) return positive
  is
    constant order : natural := integer(ceil((attenuation - 7.95)
                                             / (14.36 * transition)));
  begin
    assert transition > 0.0 and transition < 0.5
      report "kaiser_taps: transition must be in (0, 0.5)"
      severity failure;
    if order mod 2 = 1 then
      return order + 2;
    end if;
    return order + 1;
  end function;

  function kaiser_window(taps: positive; beta: real) return real_vector
  is
    constant center : real := real(taps - 1) / 2.0;
    variable ret : real_vector(0 to taps - 1);
    variable t : real;
  begin
    for k in ret'range
    loop
      if taps = 1 then
        t := 0.0;
      else
        t := (real(k) - center) / center;
      end if;
      ret(k) := bessel_i0(beta * sqrt(realmax(0.0, 1.0 - t * t))) / bessel_i0(beta);
    end loop;
    return ret;
  end function;

  function sinc(x: real) return real
  is
  begin
    if x = 0.0 then
      return 1.0;
    end if;
    return sin(MATH_PI * x) / (MATH_PI * x);
  end function;

  function normalized(h: real_vector) return real_vector
  is
    variable sum : real := 0.0;
    variable ret : real_vector(h'range);
  begin
    for k in h'range
    loop
      sum := sum + h(k);
    end loop;
    for k in h'range
    loop
      ret(k) := h(k) / sum;
    end loop;
    return ret;
  end function;

  function lowpass(taps: positive; cutoff: real; beta: real) return real_vector
  is
    constant w : real_vector(0 to taps - 1) := kaiser_window(taps, beta);
    constant center : real := real(taps - 1) / 2.0;
    variable ret : real_vector(0 to taps - 1);
  begin
    assert taps mod 2 = 1
      report "lowpass: tap count must be odd"
      severity failure;
    assert cutoff > 0.0 and cutoff < 0.5
      report "lowpass: cutoff must be in (0, 0.5)"
      severity failure;
    for k in ret'range
    loop
      ret(k) := 2.0 * cutoff * sinc(2.0 * cutoff * (real(k) - center)) * w(k);
    end loop;
    return normalized(ret);
  end function;

  function halfband(taps: positive; beta: real) return real_vector
  is
    constant h : real_vector(0 to taps - 1) := lowpass(taps, 0.25, beta);
    constant center : natural := (taps - 1) / 2;
    variable ret : real_vector(0 to taps - 1);
    variable sum : real := 0.0;
  begin
    assert taps mod 4 = 3
      report "halfband: tap count must be 3 more than a multiple of 4"
      severity failure;
    -- Taps at odd distances from the center sum to 1/2
    for k in h'range
    loop
      if (k - center) mod 2 /= 0 then
        sum := sum + h(k);
      end if;
    end loop;
    for k in ret'range
    loop
      if k = center then
        ret(k) := 0.5;
      elsif (k - center) mod 2 = 0 then
        ret(k) := 0.0;
      else
        ret(k) := h(k) * 0.5 / sum;
      end if;
    end loop;
    return ret;
  end function;

  function cic_response(f: real;
                        stages: positive;
                        decimation: positive;
                        differential_delay: positive := 1) return real
  is
    constant rm : real := real(decimation * differential_delay);
    constant d : real := rm * sin(MATH_PI * f);
  begin
    if abs(d) < 1.0e-12 then
      return 1.0;
    end if;
    return (abs(sin(MATH_PI * rm * f) / d)) ** stages;
  end function;

  function cic_compensation(taps: positive;
                            stages: positive;
                            decimation: positive;
                            differential_delay: positive;
                            cutoff: real;
                            beta: real) return real_vector
  is
    constant points_c : positive := 4096;
    constant df : real := cutoff / real(points_c);
    constant w : real_vector(0 to taps - 1) := kaiser_window(taps, beta);
    constant center : real := real(taps - 1) / 2.0;
    variable inverse : real_vector(0 to points_c - 1);
    variable ret : real_vector(0 to taps - 1);
    variable f, acc : real;
  begin
    assert taps mod 2 = 1
      report "cic_compensation: tap count must be odd"
      severity failure;
    assert cutoff > 0.0 and cutoff < 0.5
      report "cic_compensation: cutoff must be in (0, 0.5)"
      severity failure;
    for i in inverse'range
    loop
      f := (real(i) + 0.5) * df;
      inverse(i) := 1.0 / cic_response(f / real(decimation), stages,
                                       decimation, differential_delay);
    end loop;
    -- Inverse transform of the even, real response by integration
    for k in ret'range
    loop
      acc := 0.0;
      for i in inverse'range
      loop
        acc := acc + inverse(i) * cos(MATH_2_PI * (real(i) + 0.5) * df * (real(k) - center));
      end loop;
      ret(k) := 2.0 * acc * df * w(k);
    end loop;
    return normalized(ret);
  end function;

  function magnitude(coefs: real_vector; f: real) return real
  is
    variable re, im : real := 0.0;
    variable k : natural := 0;
  begin
    for i in coefs'range
    loop
      re := re + coefs(i) * cos(MATH_2_PI * f * real(k));
      im := im - coefs(i) * sin(MATH_2_PI * f * real(k));
      k := k + 1;
    end loop;
    return sqrt(re * re + im * im);
  end function;

  -- Smallest gain over [f0, 1/2]
  function stopband_attenuation(coefs: real_vector; f0: real) return real
  is
    constant points_c : positive := 512;
    variable worst : real := 0.0;
  begin
    for i in 0 to points_c
    loop
      worst := realmax(worst, magnitude(coefs, f0 + (0.5 - f0) * real(i) / real(points_c)));
    end loop;
    return -20.0 * log10(realmax(worst, 1.0e-15));
  end function;

  function halfband_taps(attenuation, transition: real) return positive
  is
    constant beta : real := kaiser_beta(attenuation);
    constant estimate : positive := kaiser_taps(attenuation, transition);
    variable n : positive := estimate + (3 - estimate mod 4) mod 4;
  begin
    while stopband_attenuation(halfband(n, beta), 0.25 + transition / 2.0) < attenuation
    loop
      n := n + 4;
    end loop;
    return n;
  end function;

end package body fir_design;
