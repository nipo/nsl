library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

library nsl_math, nsl_fixed_point, nsl_simulation;
use nsl_math.fixed.all;
use nsl_fixed_point.fixed_point.all;
use nsl_simulation.logging.all;
use nsl_simulation.control.all;

entity tb is
end tb;

architecture arch of tb is

  -- Small formats, iterated exhaustively. Results computed by the
  -- package are checked against conversion of the exact real result,
  -- which takes an independent path.
  constant operands_c : q_config_vector := (
    sq(1, -2), uq(1, -2), sq(2, 0), uq(0, -3), sq(-1, -4), uq(3, 2)
    );

  constant results_c : q_config_vector := (
    sq(1, -1), uq(1, -1), sq(3, 0), uq(0, -2), sq(4, -5)
    );

  type real_vector is array (natural range <>) of real;

  constant constants_c : real_vector := (
    -1.3, -1.25, 0.0, 0.3, 0.25, 1.875, 100.0, -100.0, 2.0 ** (-10), 3.14159,
    1.0, -(2.0 ** (-20))
    );

  constant powers_c : real_vector := (
    2.0, 4.0, 0.5, 0.125, -1.0, -2.0, -0.25, -8.0
    );

  -- Whether b is held exactly when multiplying a value of format ca
  -- into format cr. Mirrors the constant precision deduced by the
  -- package from the magnitude bound of ca.
  function exact_constant(cr, ca: q_config_t; b: real) return boolean is
    variable magnitude_msb : integer := ca.msb;
    variable s : real;
  begin
    if not ca.is_signed then
      magnitude_msb := ca.msb + 1;
    end if;
    s := b * 2.0 ** (magnitude_msb + 1 - cr.lsb);
    return s = floor(s);
  end function;

  -- Constants with various counts of non-zero canonical signed
  -- digits: 2, 2, 2, 2, 2, 2, 3, 3, 3, 4
  constant csd_c : real_vector := (
    0.75, -0.875, 0.9375, 3.0, 0.625, -0.3125, 0.6875, 0.40625, -1.6875, 0.6640625
    );

  function value(c: q_config_t; i: natural) return q_t is
  begin
    return from_suv(c, std_ulogic_vector(to_unsigned(i, width(c))));
  end function;

  function policy_string(c: q_config_t) return string is
  begin
    return to_string(c) & " " & q_round_t'image(c.round)
      & " " & q_overflow_t'image(c.overflow);
  end function;

begin

  process
    procedure check_q(what: string; c: q_config_t; got, expected: q_t) is
    begin
      if to_suv(c, got) /= to_suv(c, expected) then
        log_error(what & " into " & policy_string(c)
                  & ": got " & to_string(c, got)
                  & ", expected " & to_string(c, expected));
        terminate(1);
      end if;
    end procedure;

    procedure check_real(what: string; got, expected: real) is
    begin
      if got /= expected then
        log_error(what & ": got " & real'image(got)
                  & ", expected " & real'image(expected));
        terminate(1);
      end if;
    end procedure;

    procedure check_bool(what: string; got, expected: boolean) is
    begin
      if got /= expected then
        log_error(what & ": got " & boolean'image(got)
                  & ", expected " & boolean'image(expected));
        terminate(1);
      end if;
    end procedure;

    procedure check_config(what: string; got, expected: q_config_t) is
    begin
      if not same_format(got, expected) then
        log_error(what & ": got " & to_string(got)
                  & ", expected " & to_string(expected));
        terminate(1);
      end if;
    end procedure;

    procedure check_suv(what: string; got, expected: std_ulogic_vector) is
    begin
      if got /= expected then
        log_error(what & ": bits mismatch");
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

    procedure test_configs is
    begin
      check_bool("width uq", width(uq(7, -8)) = 16, true);
      check_bool("width sq", width(sq(7, -8)) = 16, true);
      check_real("min uq", min_real(uq(7, -8)), 0.0);
      check_real("max uq", max_real(uq(7, -8)), 256.0 - 2.0 ** (-8));
      check_real("min sq", min_real(sq(7, -8)), -128.0);
      check_real("max sq", max_real(sq(7, -8)), 128.0 - 2.0 ** (-8));
      check_real("epsilon", epsilon(sq(7, -8)), 2.0 ** (-8));
      check_bool("to_string", to_string(sq(7, -8)) = "sq(7,-8)", true);
      check_bool("to_string", to_string(uq(-1, -3)) = "uq(-1,-3)", true);

      check_config("add_config u+s", add_config(uq(7, -8), sq(7, -8)), sq(9, -8));
      check_config("add_config u+u", add_config(uq(7, -8), uq(3, -10)), uq(8, -10));
      check_config("sub_config u-u", sub_config(uq(7, -8), uq(7, -8)), sq(8, -8));
      check_config("sub_config s-u", sub_config(sq(7, -8), uq(7, -8)), sq(9, -8));
      check_config("mul_config s*s", mul_config(sq(15, 0), sq(15, 0)), sq(31, 0));
      check_config("mul_config u*s", mul_config(uq(15, 0), sq(1, -16)), sq(17, -16));
      check_config("neg_config", neg_config(uq(7, 0)), sq(8, 0));
      check_config("absolute_config", absolute_config(sq(7, 0)), uq(7, 0));
      check_config("sum_config", sum_config(sq(3, 0), 3), sq(5, 0));
      check_config("sum_config", sum_config(uq(3, 0), 4), uq(5, 0));
      check_config("union_config", union_config(uq(7, 0), sq(7, -2)), sq(8, -2));
      check_config("scale_config", scale_config(sq(7, 0), -3), sq(4, -3));
      check_config("real_config", real_config(3.0, 0), uq(1, 0));
      check_config("real_config", real_config(-3.0, 0), sq(2, 0));
      check_config("real_config", real_config(0.75, -2), uq(-1, -2));

      check_bool("policy", with_round(sq(3, 0), Q_ROUND_HALF_EVEN).round = Q_ROUND_HALF_EVEN, true);
      check_bool("policy", with_overflow(sq(3, 0), Q_OVERFLOW_SATURATE).overflow = Q_OVERFLOW_SATURATE, true);
    end procedure;

    procedure test_real_conversion is
      constant c : q_config_t := sq(3, -2);
      type case_t is record
        value, truncate, toward_zero, half_up, half_even: real;
      end record;
      type case_vector is array (natural range <>) of case_t;
      constant cases : case_vector := (
        (1.125, 1.0, 1.0, 1.25, 1.0),
        (1.375, 1.25, 1.25, 1.5, 1.5),
        (-1.125, -1.25, -1.0, -1.0, -1.0),
        (-1.375, -1.5, -1.25, -1.25, -1.5),
        (-1.3, -1.5, -1.25, -1.25, -1.25),
        (2.0, 2.0, 2.0, 2.0, 2.0)
        );
    begin
      for i in cases'range
      loop
        check_real("to_q truncate", to_real(c, to_q(with_round(c, Q_ROUND_TRUNCATE), cases(i).value)), cases(i).truncate);
        check_real("to_q toward_zero", to_real(c, to_q(with_round(c, Q_ROUND_TOWARD_ZERO), cases(i).value)), cases(i).toward_zero);
        check_real("to_q half_up", to_real(c, to_q(with_round(c, Q_ROUND_HALF_UP), cases(i).value)), cases(i).half_up);
        check_real("to_q half_even", to_real(c, to_q(with_round(c, Q_ROUND_HALF_EVEN), cases(i).value)), cases(i).half_even);
      end loop;

      check_suv("to_q in range", to_suv(c, to_q(c, 7.5)), "011110");
      check_suv("to_q negative", to_suv(c, to_q(c, -1.25)), "111011");
      check_suv("to_q wrap", to_suv(c, to_q(c, 100.0)), "010000");
      check_real("to_q saturate high", to_real(c, to_q(with_overflow(c, Q_OVERFLOW_SATURATE), 100.0)), 7.75);
      check_real("to_q saturate low", to_real(c, to_q(with_overflow(c, Q_OVERFLOW_SATURATE), -100.0)), -8.0);
      check_real("to_q unsigned saturate low", to_real(uq(3, -2), to_q(uq(3, -2, overflow => Q_OVERFLOW_SATURATE), -1.0)), 0.0);
      check_real("to_q unsigned saturate high", to_real(uq(3, -2), to_q(uq(3, -2, overflow => Q_OVERFLOW_SATURATE), 100.0)), 15.75);
      check_real("to_q assert in range", to_real(c, to_q(with_overflow(c, Q_OVERFLOW_ASSERT), -8.0)), -8.0);

      check_suv("to_q wide",
                to_suv(sq(47, 0), to_q(sq(47, 0), -(2.0 ** 40) + 1.0)),
                std_ulogic_vector(shift_left(to_signed(-1, 48), 40) + 1));
    end procedure;

    procedure test_values is
      variable c : q_config_t;
    begin
      for f in operands_c'range
      loop
        c := operands_c(f);
        check_real("zero", to_real(c, zero(c)), 0.0);
        check_real("highest", to_real(c, highest(c)), max_real(c));
        check_real("lowest", to_real(c, lowest(c)), min_real(c));
        check_bool("is_zero", is_zero(c, zero(c)), true);
        check_bool("is_zero", is_zero(c, highest(c)), false);
        check_bool("sign highest", sign(c, highest(c)) = '0', true);
        check_bool("sign lowest", sign(c, lowest(c)) = '1', c.is_signed);

        for i in 0 to 2 ** width(c) - 1
        loop
          check_suv("suv roundtrip", to_suv(c, value(c, i)),
                    std_ulogic_vector(to_unsigned(i, width(c))));
          check_q("real roundtrip", c, to_q(c, to_real(c, value(c, i))), value(c, i));
          check_real("scale up", to_real(scale_config(c, 3), scale(c, value(c, i), 3)),
                     8.0 * to_real(c, value(c, i)));
          check_real("scale down", to_real(scale_config(c, -2), scale(c, value(c, i), -2)),
                     0.25 * to_real(c, value(c, i)));
        end loop;
      end loop;
    end procedure;

    procedure test_legacy is
      constant s : sfixed(3 downto -2) := to_sfixed(-1.25, 3, -2);
      constant u : ufixed(3 downto -2) := to_ufixed(5.25, 3, -2);
    begin
      check_suv("from sfixed", to_suv(sq(3, -2), to_q(sq(3, -2), s)), "111011");
      check_suv("to sfixed", to_suv(to_sfixed(sq(3, -2), to_q(sq(3, -2), s))), to_suv(s));
      check_real("from ufixed", to_real(sq(3, -2), to_q(sq(3, -2), u)), 5.25);
      check_suv("to ufixed", to_suv(to_ufixed(uq(3, -2), to_q(uq(3, -2), u))), to_suv(u));
      check_real("from ufixed narrower", to_real(uq(2, -1), to_q(uq(2, -1), u)), 5.0);
      check_real("from unsigned", to_real(uq(7, 0), to_q(uq(7, 0), to_unsigned(200, 8))), 200.0);
      check_real("from signed", to_real(sq(7, -2), to_q(sq(7, -2), to_signed(-5, 8))), -5.0);
    end procedure;

    procedure test_resize is
      variable ca, cr : q_config_t;
      variable ra : real;
    begin
      for f in operands_c'range
      loop
        ca := operands_c(f);
        for i in 0 to 2 ** width(ca) - 1
        loop
          ra := to_real(ca, value(ca, i));

          check_real("neg exact", to_real(neg_config(ca), neg(neg_config(ca), ca, value(ca, i))), -ra);
          check_real("absolute exact", to_real(absolute_config(ca), absolute(absolute_config(ca), ca, value(ca, i))), abs(ra));

          for g in results_c'range
          loop
            for r in q_round_t
            loop
              for o in Q_OVERFLOW_WRAP to Q_OVERFLOW_SATURATE
              loop
                cr := q_config(results_c(g).msb, results_c(g).lsb, results_c(g).is_signed, r, o);
                check_q("resize " & real'image(ra) & " " & to_string(ca), cr,
                        resize(cr, ca, value(ca, i)), to_q(cr, ra));
                check_q("neg " & real'image(ra) & " " & to_string(ca), cr,
                        neg(cr, ca, value(ca, i)), to_q(cr, -ra));
                check_q("absolute " & real'image(ra) & " " & to_string(ca), cr,
                        absolute(cr, ca, value(ca, i)), to_q(cr, abs(ra)));
              end loop;
            end loop;
          end loop;
        end loop;
      end loop;

      cr := sq(3, 0, overflow => Q_OVERFLOW_ASSERT);
      check_real("resize assert in range", to_real(cr, resize(cr, sq(7, -2), to_q(sq(7, -2), -7.75))), -8.0);
    end procedure;

    procedure test_binary is
      variable ca, cb, cr, ce : q_config_t;
      variable a, b : q_t;
      variable ra, rb : real;
      variable res : real_vector(0 to 2);
      variable got : q_t;
    begin
      for fa in 0 to 3
      loop
        ca := operands_c(fa);
        for fb in 0 to 3
        loop
          cb := operands_c(fb);
          for i in 0 to 2 ** width(ca) - 1
          loop
            a := value(ca, i);
            ra := to_real(ca, a);
            for j in 0 to 2 ** width(cb) - 1
            loop
              b := value(cb, j);
              rb := to_real(cb, b);
              res := (ra + rb, ra - rb, ra * rb);

              ce := add_config(ca, cb);
              check_real("add exact", to_real(ce, add(ce, ca, a, cb, b)), res(0));
              ce := sub_config(ca, cb);
              check_real("sub exact", to_real(ce, sub(ce, ca, a, cb, b)), res(1));
              ce := mul_config(ca, cb);
              check_real("mul exact", to_real(ce, mul(ce, ca, a, cb, b)), res(2));
              ce := union_config(ca, cb);
              check_real("union a", to_real(ce, resize(ce, ca, a)), ra);
              check_real("union b", to_real(ce, resize(ce, cb, b)), rb);

              check_bool("eq", eq(ca, a, cb, b), ra = rb);
              check_bool("ne", ne(ca, a, cb, b), ra /= rb);
              check_bool("lt", lt(ca, a, cb, b), ra < rb);
              check_bool("le", le(ca, a, cb, b), ra <= rb);
              check_bool("gt", gt(ca, a, cb, b), ra > rb);
              check_bool("ge", ge(ca, a, cb, b), ra >= rb);

              for g in results_c'range
              loop
                for r in q_round_t
                loop
                  for o in Q_OVERFLOW_WRAP to Q_OVERFLOW_SATURATE
                  loop
                    cr := q_config(results_c(g).msb, results_c(g).lsb, results_c(g).is_signed, r, o);
                    check_q("add " & real'image(ra) & " " & real'image(rb), cr,
                            add(cr, ca, a, cb, b), to_q(cr, res(0)));
                    check_q("sub " & real'image(ra) & " " & real'image(rb), cr,
                            sub(cr, ca, a, cb, b), to_q(cr, res(1)));
                    check_q("mul " & real'image(ra) & " " & real'image(rb), cr,
                            mul(cr, ca, a, cb, b), to_q(cr, res(2)));
                  end loop;
                end loop;
              end loop;
            end loop;
          end loop;
        end loop;
      end loop;

      -- Shared format shorthands
      ca := sq(3, -2);
      check_real("add short", to_real(ca, add(ca, to_q(ca, 1.25), to_q(ca, -2.5))), -1.25);
      check_real("sub short", to_real(ca, sub(ca, to_q(ca, 1.25), to_q(ca, -2.5))), 3.75);
      check_real("mul short", to_real(ca, mul(ca, to_q(ca, 1.25), to_q(ca, -2.5))), -3.25);
      check_real("neg short", to_real(ca, neg(ca, to_q(ca, 1.25))), -1.25);
      check_real("absolute short", to_real(ca, absolute(ca, to_q(ca, -1.25))), 1.25);
      check_bool("lt short", lt(ca, to_q(ca, -1.25), to_q(ca, 1.0)), true);
      check_bool("ge short", ge(ca, to_q(ca, -1.25), to_q(ca, 1.0)), false);

      -- Wide operands
      ca := sq(31, 0);
      ce := mul_config(ca, ca);
      check_real("mul wide signed", to_real(ce, mul(ce, ca, lowest(ca), ca, lowest(ca))), 2.0 ** 62);
      ca := uq(31, 0);
      ce := mul_config(ca, ca);
      check_suv("mul wide unsigned", to_suv(ce, mul(ce, ca, highest(ca), ca, highest(ca))),
                std_ulogic_vector(unsigned'(x"ffffffff") * unsigned'(x"ffffffff")));
    end procedure;

    procedure test_identities is
      variable ca, cr : q_config_t;
      variable a, expected : q_t;
    begin
      for f in operands_c'range
      loop
        ca := operands_c(f);
        for i in 0 to 2 ** width(ca) - 1
        loop
          a := value(ca, i);
          for g in results_c'range
          loop
            for r in q_round_t
            loop
              for o in Q_OVERFLOW_WRAP to Q_OVERFLOW_SATURATE
              loop
                cr := q_config(results_c(g).msb, results_c(g).lsb, results_c(g).is_signed, r, o);
                expected := resize(cr, ca, a);
                check_q("add 0", cr, add(cr, ca, a, 0.0), expected);
                check_q("sub 0", cr, sub(cr, ca, a, 0.0), expected);
                check_q("add negligible", cr, add(cr, ca, a, 2.0 ** (-20)), expected);
                check_q("sub negligible", cr, sub(cr, ca, a, 2.0 ** (-20)), expected);
                check_q("mul 1", cr, mul(cr, ca, a, 1.0), expected);
                check_q("mul nearly 1", cr, mul(cr, ca, a, 1.0 + 2.0 ** (-20)), expected);
                for n in powers_c'range
                loop
                  next when not exact_constant(cr, ca, powers_c(n));
                  check_q("mul " & real'image(powers_c(n)), cr,
                          mul(cr, ca, a, powers_c(n)), to_q(cr, to_real(ca, a) * powers_c(n)));
                  check_q("mul nearly " & real'image(powers_c(n)), cr,
                          mul(cr, ca, a, powers_c(n) * (1.0 + 2.0 ** (-20))),
                          to_q(cr, to_real(ca, a) * powers_c(n)));
                end loop;
              end loop;
            end loop;
          end loop;

          check_bool("lt 0", lt(ca, a, 0.0), sign(ca, a) = '1');
          check_bool("ge 0", ge(ca, a, 0.0), sign(ca, a) = '0');
          check_bool("lt below 0", lt(ca, a, -(2.0 ** (-20))), sign(ca, a) = '1');
          check_bool("ge below 0", ge(ca, a, -(2.0 ** (-20))), sign(ca, a) = '0');
        end loop;
      end loop;
    end procedure;

    procedure test_shift_add is
      variable ca, cr : q_config_t;
      variable a : q_t;
    begin
      for f in operands_c'range
      loop
        ca := operands_c(f);
        for i in 0 to 2 ** width(ca) - 1
        loop
          a := value(ca, i);
          for g in results_c'range
          loop
            for r in q_round_t
            loop
              for o in Q_OVERFLOW_WRAP to Q_OVERFLOW_SATURATE
              loop
                cr := q_config(results_c(g).msb, results_c(g).lsb, results_c(g).is_signed, r, o);
                for n in csd_c'range
                loop
                  next when not exact_constant(cr, ca, csd_c(n));
                  for t in 1 to 5
                  loop
                    check_q("mul " & real'image(csd_c(n)) & " " & to_string(ca, a)
                            & " max_terms " & integer'image(t), cr,
                            mul(cr, ca, a, csd_c(n), q_impl(max_terms => t)),
                            to_q(cr, to_real(ca, a) * csd_c(n)));
                  end loop;
                end loop;
              end loop;
            end loop;
          end loop;
        end loop;
      end loop;

      -- Wide operand, constant with large digit span
      ca := sq(31, 0);
      cr := sq(40, 0);
      for t in 1 to 3
      loop
        check_real("mul wide shift-add",
                   to_real(cr, mul(cr, ca, lowest(ca), 255.0, q_impl(max_terms => t))),
                   -(2.0 ** 31) * 255.0);
        check_real("mul wide shift-add",
                   to_real(cr, mul(cr, ca, highest(ca), -129.0, q_impl(max_terms => t))),
                   (2.0 ** 31 - 1.0) * (-129.0));
      end loop;
    end procedure;

    procedure test_constants is
      variable ca, cr : q_config_t;
      variable a : q_t;
      variable ra, k : real;
    begin
      for f in operands_c'range
      loop
        ca := operands_c(f);
        for i in 0 to 2 ** width(ca) - 1
        loop
          a := value(ca, i);
          ra := to_real(ca, a);
          for n in constants_c'range
          loop
            k := constants_c(n);
            check_bool("eq real", eq(ca, a, k), ra = k);
            check_bool("ne real", ne(ca, a, k), ra /= k);
            check_bool("lt real", lt(ca, a, k), ra < k);
            check_bool("le real", le(ca, a, k), ra <= k);
            check_bool("gt real", gt(ca, a, k), ra > k);
            check_bool("ge real", ge(ca, a, k), ra >= k);
          end loop;
        end loop;
      end loop;

      ca := sq(3, -4);
      for i in 0 to 2 ** width(ca) - 1
      loop
        a := value(ca, i);
        ra := to_real(ca, a);

        -- Constants exactly representable give exact rounding
        cr := sq(4, -3, Q_ROUND_HALF_EVEN);
        check_q("mul exact constant", cr, mul(cr, ca, a, 0.5), to_q(cr, ra * 0.5));
        check_q("add exact constant", cr, add(cr, ca, a, -0.25), to_q(cr, ra - 0.25));
        check_q("sub exact constant", cr, sub(cr, ca, a, 0.25), to_q(cr, ra - 0.25));

        for n in constants_c'range
        loop
          k := constants_c(n);
          if abs(k) < 4.0 then
            cr := sq(7, -6, Q_ROUND_HALF_EVEN);
            check_close("mul constant " & real'image(ra) & " " & real'image(k),
                        to_real(cr, mul(cr, ca, a, k)), ra * k, 0.75 * epsilon(cr));
            cr := sq(5, -3, Q_ROUND_HALF_EVEN);
            check_close("add constant " & real'image(ra) & " " & real'image(k),
                        to_real(cr, add(cr, ca, a, k)), ra + k, 0.75 * epsilon(cr));
            check_close("sub constant " & real'image(ra) & " " & real'image(k),
                        to_real(cr, sub(cr, ca, a, k)), ra - k, 0.75 * epsilon(cr));
          end if;
        end loop;
      end loop;
    end procedure;

  begin
    test_configs;
    test_real_conversion;
    test_values;
    test_legacy;
    test_resize;
    test_binary;
    test_identities;
    test_shift_add;
    test_constants;

    log_info("All fixed point checks passed");
    terminate(0);
    wait;
  end process;

end;
