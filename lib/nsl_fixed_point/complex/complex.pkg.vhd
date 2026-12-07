library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

library nsl_fixed_point;
use nsl_fixed_point.fixed_point.all;

-- Complex fixed point numbers.
--
-- A complex value (q_complex_t) holds real and imaginary parts sharing
-- one format, given as a q_config_t next to the value as for real
-- values.
--
-- Operations follow the rules of the fixed point package: results are
-- computed exactly, then each part is brought into the result format
-- following its policies. Unlike real operations, intermediate
-- products are stored values: their formats are limited by
-- q_max_width_c.
package complex is

  type q_complex_t is
  record
    re: q_t;
    im: q_t;
  end record;

  type q_complex_vector is array (natural range <>) of q_complex_t;

  function to_complex(re, im: q_t) return q_complex_t;
  function to_complex(c: q_config_t; re, im: real) return q_complex_t;

  -- Real parts at even indices, imaginary parts at odd indices
  function interleaved(v: q_complex_vector) return q_vector;
  -- v must hold an even count of values, real part first
  function deinterleaved(v: q_vector) return q_complex_vector;

  -- Smallest formats holding any exact result of the operation, in
  -- both parts. Policies are taken from the first operand.
  function complex_mul_config(ca, cb: q_config_t) return q_config_t;
  -- Unsigned
  function norm2_config(c: q_config_t) return q_config_t;
  -- add_config, sub_config, neg_config also apply to complex
  -- addition, subtraction and negation. neg_config applies to
  -- conjugation and multiplication by j.

  function resize(cr, ca: q_config_t; a: q_complex_t) return q_complex_t;
  -- Multiplication by 2^n, see scale for real values
  function scale(ca: q_config_t; a: q_complex_t; n: integer) return q_complex_t;

  -- Operation forms follow real operations.
  function add(cr, ca: q_config_t; a: q_complex_t; cb: q_config_t; b: q_complex_t) return q_complex_t;
  function add(c: q_config_t; a, b: q_complex_t) return q_complex_t;
  function sub(cr, ca: q_config_t; a: q_complex_t; cb: q_config_t; b: q_complex_t) return q_complex_t;
  function sub(c: q_config_t; a, b: q_complex_t) return q_complex_t;
  function neg(cr, ca: q_config_t; a: q_complex_t) return q_complex_t;
  function neg(c: q_config_t; a: q_complex_t) return q_complex_t;
  function conj(cr, ca: q_config_t; a: q_complex_t) return q_complex_t;
  function conj(c: q_config_t; a: q_complex_t) return q_complex_t;
  -- Multiplication by j, free of arithmetic but a negation
  function mul_j(cr, ca: q_config_t; a: q_complex_t) return q_complex_t;
  function mul_j(c: q_config_t; a: q_complex_t) return q_complex_t;

  -- Product of complex values, built with impl.complex_multipliers
  -- multipliers.
  function mul(cr, ca: q_config_t; a: q_complex_t; cb: q_config_t; b: q_complex_t;
               impl: q_impl_t := q_impl_default_c) return q_complex_t;
  function mul(c: q_config_t; a, b: q_complex_t;
               impl: q_impl_t := q_impl_default_c) return q_complex_t;
  -- Product by a real value
  function mul(cr, ca: q_config_t; a: q_complex_t; cb: q_config_t; b: q_t) return q_complex_t;
  -- Product by a static real constant, as for real values
  function mul(cr, ca: q_config_t; a: q_complex_t; b: real;
               impl: q_impl_t := q_impl_default_c) return q_complex_t;
  -- Product by a static complex constant re + j im. The constant is
  -- quantized so that it contributes less than half an LSB of cr to
  -- each part of the result. Products by each part of the constant
  -- follow impl as for real constants.
  function mul(cr, ca: q_config_t; a: q_complex_t; re, im: real;
               impl: q_impl_t := q_impl_default_c) return q_complex_t;

  -- Squared magnitude re^2 + im^2
  function norm2(cr, ca: q_config_t; a: q_complex_t) return q_t;

  function eq(ca: q_config_t; a: q_complex_t; cb: q_config_t; b: q_complex_t) return boolean;
  function eq(c: q_config_t; a, b: q_complex_t) return boolean;
  function ne(ca: q_config_t; a: q_complex_t; cb: q_config_t; b: q_complex_t) return boolean;
  function ne(c: q_config_t; a, b: q_complex_t) return boolean;

  -- Formatted as "re + j im format"
  function to_string(c: q_config_t; a: q_complex_t) return string;

end package complex;

package body complex is

  -- Exponent of the bound on the magnitude of values of format c
  function magnitude_msb(c: q_config_t) return integer
  is
  begin
    if c.is_signed then
      return c.msb;
    end if;
    return c.msb + 1;
  end function;

  function to_complex(re, im: q_t) return q_complex_t
  is
  begin
    return (re => re, im => im);
  end function;

  function to_complex(c: q_config_t; re, im: real) return q_complex_t
  is
  begin
    return (re => to_q(c, re), im => to_q(c, im));
  end function;

  function interleaved(v: q_complex_vector) return q_vector
  is
    alias xv: q_complex_vector(0 to v'length - 1) is v;
    variable ret: q_vector(0 to 2 * v'length - 1);
  begin
    for i in xv'range
    loop
      ret(2 * i) := xv(i).re;
      ret(2 * i + 1) := xv(i).im;
    end loop;
    return ret;
  end function;

  function deinterleaved(v: q_vector) return q_complex_vector
  is
    alias xv: q_vector(0 to v'length - 1) is v;
    variable ret: q_complex_vector(0 to v'length / 2 - 1);
  begin
    assert v'length mod 2 = 0
      report "deinterleaved: odd count of values"
      severity failure;
    for i in ret'range
    loop
      ret(i) := (re => xv(2 * i), im => xv(2 * i + 1));
    end loop;
    return ret;
  end function;

  function complex_mul_config(ca, cb: q_config_t) return q_config_t
  is
    constant p: q_config_t := mul_config(ca, cb);
  begin
    return union_config(add_config(p, p), sub_config(p, p));
  end function;

  function norm2_config(c: q_config_t) return q_config_t
  is
  begin
    return q_config(2 * magnitude_msb(c) + 1, 2 * c.lsb, false, c.round, c.overflow);
  end function;

  function resize(cr, ca: q_config_t; a: q_complex_t) return q_complex_t
  is
  begin
    return (re => resize(cr, ca, a.re), im => resize(cr, ca, a.im));
  end function;

  function scale(ca: q_config_t; a: q_complex_t; n: integer) return q_complex_t
  is
  begin
    return (re => scale(ca, a.re, n), im => scale(ca, a.im, n));
  end function;

  function add(cr, ca: q_config_t; a: q_complex_t; cb: q_config_t; b: q_complex_t) return q_complex_t
  is
  begin
    return (re => add(cr, ca, a.re, cb, b.re), im => add(cr, ca, a.im, cb, b.im));
  end function;

  function add(c: q_config_t; a, b: q_complex_t) return q_complex_t
  is
  begin
    return add(c, c, a, c, b);
  end function;

  function sub(cr, ca: q_config_t; a: q_complex_t; cb: q_config_t; b: q_complex_t) return q_complex_t
  is
  begin
    return (re => sub(cr, ca, a.re, cb, b.re), im => sub(cr, ca, a.im, cb, b.im));
  end function;

  function sub(c: q_config_t; a, b: q_complex_t) return q_complex_t
  is
  begin
    return sub(c, c, a, c, b);
  end function;

  function neg(cr, ca: q_config_t; a: q_complex_t) return q_complex_t
  is
  begin
    return (re => neg(cr, ca, a.re), im => neg(cr, ca, a.im));
  end function;

  function neg(c: q_config_t; a: q_complex_t) return q_complex_t
  is
  begin
    return neg(c, c, a);
  end function;

  function conj(cr, ca: q_config_t; a: q_complex_t) return q_complex_t
  is
  begin
    return (re => resize(cr, ca, a.re), im => neg(cr, ca, a.im));
  end function;

  function conj(c: q_config_t; a: q_complex_t) return q_complex_t
  is
  begin
    return conj(c, c, a);
  end function;

  function mul_j(cr, ca: q_config_t; a: q_complex_t) return q_complex_t
  is
  begin
    return (re => neg(cr, ca, a.im), im => resize(cr, ca, a.re));
  end function;

  function mul_j(c: q_config_t; a: q_complex_t) return q_complex_t
  is
  begin
    return mul_j(c, c, a);
  end function;

  function mul(cr, ca: q_config_t; a: q_complex_t; cb: q_config_t; b: q_complex_t;
               impl: q_impl_t := q_impl_default_c) return q_complex_t
  is
    constant p: q_config_t := mul_config(ca, cb);
    -- (ar + ai) br - ai (br + bi) and (ar + ai) br + ar (bi - br)
    constant sa: q_config_t := add_config(ca, ca);
    constant sb: q_config_t := add_config(cb, cb);
    constant db: q_config_t := sub_config(cb, cb);
    constant k1: q_config_t := mul_config(sa, cb);
    constant k2: q_config_t := mul_config(ca, db);
    constant k3: q_config_t := mul_config(ca, sb);
    variable p1: q_t;
  begin
    if impl.complex_multipliers = 3 then
      p1 := mul(k1, sa, add(sa, ca, a.re, ca, a.im), cb, b.re);
      return (re => sub(cr, k1, p1, k3, mul(k3, ca, a.im, sb, add(sb, cb, b.re, cb, b.im))),
              im => add(cr, k1, p1, k2, mul(k2, ca, a.re, db, sub(db, cb, b.im, cb, b.re))));
    end if;
    return (re => sub(cr, p, mul(p, ca, a.re, cb, b.re), p, mul(p, ca, a.im, cb, b.im)),
            im => add(cr, p, mul(p, ca, a.re, cb, b.im), p, mul(p, ca, a.im, cb, b.re)));
  end function;

  function mul(c: q_config_t; a, b: q_complex_t;
               impl: q_impl_t := q_impl_default_c) return q_complex_t
  is
  begin
    return mul(c, c, a, c, b, impl);
  end function;

  function mul(cr, ca: q_config_t; a: q_complex_t; cb: q_config_t; b: q_t) return q_complex_t
  is
  begin
    return (re => mul(cr, ca, a.re, cb, b), im => mul(cr, ca, a.im, cb, b));
  end function;

  function mul(cr, ca: q_config_t; a: q_complex_t; b: real;
               impl: q_impl_t := q_impl_default_c) return q_complex_t
  is
  begin
    return (re => mul(cr, ca, a.re, b, impl), im => mul(cr, ca, a.im, b, impl));
  end function;

  -- Each part of the result sums two products by constant parts,
  -- each quantized with an error times |a part| <= 2^magnitude_msb(ca)
  -- within an eighth LSB of cr. Products are exact.
  function mul(cr, ca: q_config_t; a: q_complex_t; re, im: real;
               impl: q_impl_t := q_impl_default_c) return q_complex_t
  is
    constant lb: integer := cr.lsb - magnitude_msb(ca) - 2;
    constant br: real := floor(re * 2.0 ** (-lb) + 0.5) * 2.0 ** lb;
    constant bi: real := floor(im * 2.0 ** (-lb) + 0.5) * 2.0 ** lb;
    constant p: q_config_t := mul_config(ca, union_config(real_config(br, lb), real_config(bi, lb)));
  begin
    return (re => sub(cr, p, mul(p, ca, a.re, br, impl), p, mul(p, ca, a.im, bi, impl)),
            im => add(cr, p, mul(p, ca, a.re, bi, impl), p, mul(p, ca, a.im, br, impl)));
  end function;

  function norm2(cr, ca: q_config_t; a: q_complex_t) return q_t
  is
    constant p: q_config_t := mul_config(ca, ca);
  begin
    return add(cr, p, mul(p, ca, a.re, ca, a.re), p, mul(p, ca, a.im, ca, a.im));
  end function;

  function eq(ca: q_config_t; a: q_complex_t; cb: q_config_t; b: q_complex_t) return boolean
  is
  begin
    return eq(ca, a.re, cb, b.re) and eq(ca, a.im, cb, b.im);
  end function;

  function eq(c: q_config_t; a, b: q_complex_t) return boolean
  is
  begin
    return eq(c, a, c, b);
  end function;

  function ne(ca: q_config_t; a: q_complex_t; cb: q_config_t; b: q_complex_t) return boolean
  is
  begin
    return not eq(ca, a, cb, b);
  end function;

  function ne(c: q_config_t; a, b: q_complex_t) return boolean
  is
  begin
    return not eq(c, a, c, b);
  end function;

  function to_string(c: q_config_t; a: q_complex_t) return string
  is
  begin
    return real'image(to_real(c, a.re)) & " + j " & real'image(to_real(c, a.im))
      & " " & to_string(c);
  end function;

end package body complex;
