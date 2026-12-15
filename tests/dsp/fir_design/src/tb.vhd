library ieee;
use ieee.math_real.all;

library nsl_math, nsl_simulation, nsl_dsp;
use nsl_math.real_ext.all;
use nsl_simulation.logging.all;
use nsl_simulation.control.all;
use nsl_dsp.fir_design.all;

entity tb is
end tb;

architecture arch of tb is
begin

  b: process
    procedure check(context: string; ok: boolean) is
    begin
      if not ok then
        log_error(context);
        terminate(1);
      end if;
    end procedure;

    function db(gain: real) return real is
    begin
      return 20.0 * log10(realmax(gain, 1.0e-12));
    end function;

    -- Worst attenuation over [f0, f1]
    function stopband(h: real_vector; f0, f1: real) return real is
      variable worst : real := 0.0;
      variable f : real;
    begin
      for i in 0 to 400
      loop
        f := f0 + (f1 - f0) * real(i) / 400.0;
        worst := realmax(worst, magnitude(h, f));
      end loop;
      return -db(worst);
    end function;

    -- Worst gain deviation from 1 over [0, f1]
    function ripple(h: real_vector; f1: real) return real is
      variable worst : real := 0.0;
    begin
      for i in 0 to 400
      loop
        worst := realmax(worst, abs(magnitude(h, f1 * real(i) / 400.0) - 1.0));
      end loop;
      return worst;
    end function;

    -- Zero-phase response of a symmetric filter of odd length
    function amplitude(h: real_vector; f: real) return real is
      alias xh : real_vector(0 to h'length - 1) is h;
      constant c : natural := xh'high / 2;
      variable ret : real := xh(c);
    begin
      for k in 1 to c
      loop
        ret := ret + 2.0 * xh(c + k) * cos(MATH_2_PI * f * real(k));
      end loop;
      return ret;
    end function;

    procedure check_symmetric(context: string; h: real_vector) is
      alias xh : real_vector(0 to h'length - 1) is h;
      variable sum : real := 0.0;
    begin
      for k in xh'range
      loop
        check(context & " symmetry", abs(xh(k) - xh(xh'high - k)) < 1.0e-12);
        sum := sum + xh(k);
      end loop;
      check(context & " DC gain", abs(sum - 1.0) < 1.0e-12);
    end procedure;

    procedure check_kaiser is
    begin
      check("beta 60", abs(kaiser_beta(60.0) - 5.65326) < 1.0e-4);
      check("beta 30", abs(kaiser_beta(30.0) - 2.11662) < 1.0e-4);
      check("beta 10", kaiser_beta(10.0) = 0.0);
      check("taps odd", kaiser_taps(60.0, 0.05) mod 2 = 1);
      check("taps 60 dB", kaiser_taps(60.0, 0.05) = 75);
      check("window edges", abs(kaiser_window(5, 0.0)(0) - 1.0) < 1.0e-12);
      check("window center", abs(kaiser_window(9, 5.0)(4) - 1.0) < 1.0e-12);
      check("window edge value",
            abs(kaiser_window(9, 5.0)(0) - 1.0 / 27.239871823604) < 1.0e-9);
    end procedure;

    procedure check_lowpass is
      constant h : real_vector := lowpass(kaiser_taps(60.0, 0.05), 0.1, kaiser_beta(60.0));
    begin
      check_symmetric("lowpass", h);
      log_info("lowpass " & integer'image(h'length) & " taps, stopband "
               & real'image(stopband(h, 0.125, 0.5)) & " dB, ripple "
               & real'image(ripple(h, 0.075)));
      check("lowpass stopband", stopband(h, 0.125, 0.5) > 59.0);
      check("lowpass ripple", ripple(h, 0.075) < 2.0e-3);
      check("lowpass cutoff", abs(magnitude(h, 0.1) - 0.5) < 1.0e-2);
    end procedure;

    procedure check_halfband is
      constant n : positive := halfband_taps(60.0, 0.1);
      constant h : real_vector(0 to n - 1) := halfband(n, kaiser_beta(60.0));
      constant center : natural := (n - 1) / 2;
    begin
      check("halfband tap count", n mod 4 = 3);
      check_symmetric("halfband", h);
      check("halfband center", h(center) = 0.5);
      for k in h'range
      loop
        if k /= center and (k - center) mod 2 = 0 then
          check("halfband zero", h(k) = 0.0);
        end if;
      end loop;
      check("halfband outer taps", h(0) /= 0.0);
      -- Responses at f and 1/2 - f add up to 1
      for i in 0 to 50
      loop
        check("halfband complementarity",
              abs(amplitude(h, real(i) * 0.005) + amplitude(h, 0.5 - real(i) * 0.005) - 1.0) < 1.0e-6);
      end loop;
      log_info("halfband " & integer'image(n) & " taps, stopband "
               & real'image(stopband(h, 0.3, 0.5)) & " dB, ripple "
               & real'image(ripple(h, 0.2)));
      check("halfband stopband", stopband(h, 0.3, 0.5) > 59.0);
      check("halfband ripple", ripple(h, 0.2) < 2.0e-3);
    end procedure;

    procedure check_cic is
      constant stages_c : positive := 4;
      constant r_c : positive := 8;
      constant h : real_vector := cic_compensation(41, stages_c, r_c, 1, 0.25, kaiser_beta(60.0));
      variable worst, f, g : real := 0.0;
    begin
      check("cic DC", abs(cic_response(0.0, stages_c, r_c) - 1.0) < 1.0e-12);
      check("cic null", cic_response(1.0 / real(r_c), stages_c, r_c) < 1.0e-12);
      check("cic differential delay null",
            cic_response(1.0 / real(2 * r_c), stages_c, r_c, 2) < 1.0e-12);
      check("cic value",
            abs(cic_response(0.05, 1, 4) - sin(MATH_PI * 0.2) / (4.0 * sin(MATH_PI * 0.05))) < 1.0e-12);

      check_symmetric("cic compensation", h);
      for i in 0 to 400
      loop
        f := 0.2 * real(i) / 400.0;
        g := magnitude(h, f) * cic_response(f / real(r_c), stages_c, r_c);
        worst := realmax(worst, abs(g - 1.0));
      end loop;
      log_info("cic compensation flatness " & real'image(worst)
               & ", droop alone " & real'image(1.0 - cic_response(0.2 / real(r_c), stages_c, r_c))
               & ", stopband " & real'image(stopband(h, 0.3, 0.5)) & " dB");
      check("cic compensated flatness", worst < 1.0e-2);
      check("cic compensation stopband", stopband(h, 0.3, 0.5) > 40.0);
    end procedure;

  begin
    check_kaiser;
    check_lowpass;
    check_halfband;
    check_cic;
    terminate(0);
    wait;
  end process;

end architecture;
