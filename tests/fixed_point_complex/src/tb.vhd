library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

library nsl_fixed_point, nsl_simulation;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.complex.all;
use nsl_simulation.logging.all;
use nsl_simulation.control.all;

entity tb is
end tb;

architecture arch of tb is

  -- Pairs of small operand formats, iterated exhaustively. Results are
  -- checked against conversion of the exact real result.
  constant a_formats_c : q_config_vector := (sq(1, -1), uq(1, -1));
  constant b_formats_c : q_config_vector := (sq(0, -2), sq(1, 0));

  constant results_c : q_config_vector := (
    sq(1, -2, Q_ROUND_HALF_EVEN, Q_OVERFLOW_SATURATE),
    sq(2, -1, Q_ROUND_TRUNCATE, Q_OVERFLOW_WRAP),
    uq(1, -1, Q_ROUND_HALF_UP, Q_OVERFLOW_SATURATE)
    );

  type real_vector is array (natural range <>) of real;

  constant constants_re_c : real_vector := (0.5, 0.7071067811865476, 1.0, 0.0, -0.3, 0.875, -2.0);
  constant constants_im_c : real_vector := (-0.25, -0.7071067811865476, 0.0, 1.0, 0.45, -1.125, 0.5);

  function value(c: q_config_t; i: natural) return q_t is
  begin
    return from_suv(c, std_ulogic_vector(to_unsigned(i, width(c))));
  end function;

  function cvalue(c: q_config_t; i: natural) return q_complex_t is
  begin
    return to_complex(value(c, i mod 2 ** width(c)), value(c, i / 2 ** width(c)));
  end function;

  -- Whether b is held exactly when multiplying a complex value of
  -- format ca into format cr. Mirrors the constant precision deduced
  -- by the package from the magnitude bound of ca.
  function exact_constant(cr, ca: q_config_t; b: real) return boolean is
    variable magnitude_msb : integer := ca.msb;
    variable s : real;
  begin
    if not ca.is_signed then
      magnitude_msb := ca.msb + 1;
    end if;
    s := b * 2.0 ** (magnitude_msb + 2 - cr.lsb);
    return s = floor(s);
  end function;

begin

  process
    procedure check_q(what: string; c: q_config_t; got, expected: q_t) is
    begin
      if to_suv(c, got) /= to_suv(c, expected) then
        log_error(what & " into " & to_string(c)
                  & ": got " & to_string(c, got)
                  & ", expected " & to_string(c, expected));
        terminate(1);
      end if;
    end procedure;

    procedure check_c(what: string; c: q_config_t; got: q_complex_t; re, im: real) is
    begin
      check_q(what & " re", c, got.re, to_q(c, re));
      check_q(what & " im", c, got.im, to_q(c, im));
    end procedure;

    procedure check_exact(what: string; c: q_config_t; got: q_complex_t; re, im: real) is
    begin
      if to_real(c, got.re) /= re or to_real(c, got.im) /= im then
        log_error(what & " exact in " & to_string(c)
                  & ": got " & to_string(c, got)
                  & ", expected " & real'image(re) & " + j " & real'image(im));
        terminate(1);
      end if;
    end procedure;

    procedure check_close(what: string; got, expected, tolerance: real) is
    begin
      if abs(got - expected) > tolerance then
        log_error(what & ": got " & real'image(got)
                  & ", expected " & real'image(expected)
                  & " within " & real'image(tolerance));
        terminate(1);
      end if;
    end procedure;

    procedure check(what: string; ok: boolean) is
    begin
      if not ok then
        log_error(what);
        terminate(1);
      end if;
    end procedure;

    procedure test_configs is
    begin
      check("complex_mul_config", same_format(complex_mul_config(sq(15, -2), sq(1, -16)), sq(18, -18)));
      check("norm2_config signed", same_format(norm2_config(sq(1, -4)), uq(3, -8)));
      check("norm2_config unsigned", same_format(norm2_config(uq(1, -4)), uq(5, -8)));
    end procedure;

    procedure test_vectors is
      constant c : q_config_t := sq(3, -2);
      constant v : q_complex_vector(0 to 2) := (
        to_complex(c, 1.25, -2.0), to_complex(c, 0.0, 7.75), to_complex(c, -8.0, 0.5));
      constant flat : q_vector := interleaved(v);
      constant back : q_complex_vector := deinterleaved(flat);
    begin
      check("interleaved length", flat'length = 6);
      for i in v'range
      loop
        check_q("interleaved re", c, flat(2 * i), v(i).re);
        check_q("interleaved im", c, flat(2 * i + 1), v(i).im);
        check("deinterleaved", eq(c, back(i), v(i)));
      end loop;
    end procedure;

    procedure test_unary is
      variable ca, cr, ce : q_config_t;
      variable a : q_complex_t;
      variable ar, ai : real;
    begin
      for f in a_formats_c'range
      loop
        ca := a_formats_c(f);
        for i in 0 to 4 ** width(ca) - 1
        loop
          a := cvalue(ca, i);
          ar := to_real(ca, a.re);
          ai := to_real(ca, a.im);

          ce := neg_config(ca);
          check_exact("neg", ce, neg(ce, ca, a), -ar, -ai);
          check_exact("conj", ce, conj(ce, ca, a), ar, -ai);
          check_exact("mul_j", ce, mul_j(ce, ca, a), -ai, ar);
          ce := norm2_config(ca);
          check_q("norm2 exact", ce, norm2(ce, ca, a), to_q(ce, ar * ar + ai * ai));
          check("norm2 exact value", to_real(ce, norm2(ce, ca, a)) = ar * ar + ai * ai);
          check_exact("scale", scale_config(ca, 2), scale(ca, a, 2), 4.0 * ar, 4.0 * ai);
          check("eq self", eq(ca, a, ca, a) and not ne(ca, a, ca, a));

          for g in results_c'range
          loop
            cr := results_c(g);
            check_c("resize", cr, resize(cr, ca, a), ar, ai);
            check_c("neg", cr, neg(cr, ca, a), -ar, -ai);
            check_c("conj", cr, conj(cr, ca, a), ar, -ai);
            check_c("mul_j", cr, mul_j(cr, ca, a), -ai, ar);
            check_q("norm2", cr, norm2(cr, ca, a), to_q(cr, ar * ar + ai * ai));
          end loop;
        end loop;
      end loop;
    end procedure;

    procedure test_binary is
      variable ca, cb, cr, ce : q_config_t;
      variable a, b : q_complex_t;
      variable ar, ai, br, bi : real;
      variable pr, pi : real;
    begin
      for f in a_formats_c'range
      loop
        ca := a_formats_c(f);
        cb := b_formats_c(f);
        for i in 0 to 4 ** width(ca) - 1
        loop
          a := cvalue(ca, i);
          ar := to_real(ca, a.re);
          ai := to_real(ca, a.im);
          for j in 0 to 4 ** width(cb) - 1
          loop
            b := cvalue(cb, j);
            br := to_real(cb, b.re);
            bi := to_real(cb, b.im);
            pr := ar * br - ai * bi;
            pi := ar * bi + ai * br;

            ce := add_config(ca, cb);
            check_exact("add", ce, add(ce, ca, a, cb, b), ar + br, ai + bi);
            ce := sub_config(ca, cb);
            check_exact("sub", ce, sub(ce, ca, a, cb, b), ar - br, ai - bi);
            ce := complex_mul_config(ca, cb);
            check_exact("mul 4", ce, mul(ce, ca, a, cb, b, q_impl(complex_multipliers => 4)), pr, pi);
            check_exact("mul 3", ce, mul(ce, ca, a, cb, b, q_impl(complex_multipliers => 3)), pr, pi);
            ce := mul_config(ca, cb);
            check_exact("mul real", ce, mul(ce, ca, a, cb, b.re), ar * br, ai * br);

            check("eq", eq(ca, a, cb, b) = (ar = br and ai = bi));
            check("ne", ne(ca, a, cb, b) = (ar /= br or ai /= bi));

            for g in results_c'range
            loop
              cr := results_c(g);
              check_c("add", cr, add(cr, ca, a, cb, b), ar + br, ai + bi);
              check_c("sub", cr, sub(cr, ca, a, cb, b), ar - br, ai - bi);
              check_c("mul 4", cr, mul(cr, ca, a, cb, b, q_impl(complex_multipliers => 4)), pr, pi);
              check_c("mul 3", cr, mul(cr, ca, a, cb, b, q_impl(complex_multipliers => 3)), pr, pi);
              check_c("mul real", cr, mul(cr, ca, a, cb, b.re), ar * br, ai * br);
            end loop;
          end loop;
        end loop;
      end loop;

      ca := sq(2, -2);
      check_c("add short", ca, add(ca, to_complex(ca, 1.25, -0.5), to_complex(ca, 0.5, 2.0)), 1.75, 1.5);
      check_c("sub short", ca, sub(ca, to_complex(ca, 1.25, -0.5), to_complex(ca, 0.5, 2.0)), 0.75, -2.5);
      check_c("mul short", ca, mul(ca, to_complex(ca, 1.25, -0.5), to_complex(ca, 0.5, 2.0)), 1.625, 2.25);
      check_c("neg short", ca, neg(ca, to_complex(ca, 1.25, -0.5)), -1.25, 0.5);
      check_c("conj short", ca, conj(ca, to_complex(ca, 1.25, -0.5)), 1.25, 0.5);
      check_c("mul_j short", ca, mul_j(ca, to_complex(ca, 1.25, -0.5)), 0.5, 1.25);
    end procedure;

    procedure test_constants is
      variable ca, cr : q_config_t;
      variable a, got : q_complex_t;
      variable ar, ai, br, bi : real;
    begin
      for f in a_formats_c'range
      loop
        ca := a_formats_c(f);
        for i in 0 to 4 ** width(ca) - 1
        loop
          a := cvalue(ca, i);
          ar := to_real(ca, a.re);
          ai := to_real(ca, a.im);
          for n in constants_re_c'range
          loop
            br := constants_re_c(n);
            bi := constants_im_c(n);
            for t in 1 to 3
            loop
              cr := sq(4, -4, Q_ROUND_HALF_EVEN, Q_OVERFLOW_SATURATE);
              got := mul(cr, ca, a, br, bi, q_impl(max_terms => t));
              if exact_constant(cr, ca, br) and exact_constant(cr, ca, bi) then
                check_c("mul exact complex constant", cr, got, ar * br - ai * bi, ar * bi + ai * br);
              else
                check_close("mul complex constant re", to_real(cr, got.re), ar * br - ai * bi, 0.75 * epsilon(cr));
                check_close("mul complex constant im", to_real(cr, got.im), ar * bi + ai * br, 0.75 * epsilon(cr));
              end if;

              cr := sq(3, -5, Q_ROUND_HALF_EVEN, Q_OVERFLOW_SATURATE);
              got := mul(cr, ca, a, br, q_impl(max_terms => t));
              check_close("mul real constant re", to_real(cr, got.re), ar * br, 0.75 * epsilon(cr));
              check_close("mul real constant im", to_real(cr, got.im), ai * br, 0.75 * epsilon(cr));
            end loop;
          end loop;
        end loop;
      end loop;

      -- Realistic widths stay within the stored width limit
      ca := sq(0, -17);
      cr := sq(0, -17, Q_ROUND_HALF_EVEN, Q_OVERFLOW_SATURATE);
      a := to_complex(ca, 0.6, -0.8);
      got := mul(cr, ca, a, 0.7071067811865476, 0.7071067811865476);
      check_close("wide complex constant re", to_real(cr, got.re), (0.6 + 0.8) * 0.7071067811865476, 2.0 * epsilon(cr));
      check_close("wide complex constant im", to_real(cr, got.im), (0.6 - 0.8) * 0.7071067811865476, 2.0 * epsilon(cr));
      got := mul(cr, ca, a, ca, to_complex(ca, 0.6, 0.8), q_impl(complex_multipliers => 3));
      check_close("wide product re", to_real(cr, got.re), 0.36 + 0.64, 2.0 * epsilon(cr));
      check_close("wide product im", to_real(cr, got.im), 0.48 - 0.48, 2.0 * epsilon(cr));
    end procedure;

  begin
    test_configs;
    test_vectors;
    test_unary;
    test_binary;
    test_constants;

    log_info("All complex checks passed");
    terminate(0);
    wait;
  end process;

end;
