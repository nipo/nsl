library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

library nsl_math;
use nsl_math.fixed.all;

-- Fixed point numbers where the format is a configuration record
-- separate from the value.
--
-- A format (q_config_t) is defined at elaboration time and gives
-- weights of the most and least significant bits, signedness and the
-- policies applied when a value is brought into this format.
--
-- A value (q_t) is a fixed-size container that does not carry its
-- format. Every operation takes the format of each operand next to
-- it. Only the bits relevant to the format are ever read or written,
-- leaving opportunity to the optimizer to strip the others.
--
-- Values are two's complement. For a format with indices msb >= lsb,
-- width is msb - lsb + 1 and:
-- - uq(msb, lsb) spans [0 .. 2^(msb+1) - 2^lsb] in 2^lsb steps,
-- - sq(msb, lsb) spans [-2^msb .. 2^msb - 2^lsb] in 2^lsb steps.
--
-- Operands of an operation may have different formats and mixed
-- signedness. Each operation computes its exact result, then brings
-- it into the requested result format. Narrowing on the LSB side
-- applies the rounding policy of the result format, narrowing on the
-- MSB side applies its overflow policy. Operand policies are not
-- used.
--
-- Values must only be built and inspected through functions of this
-- package. In simulation, values carry their format and every
-- function checks it against the format it is given. Values never
-- assigned by a function of this package are not checked. Predefined
-- equality on q_t compares unused bits and must not be used.
package fixed_point is

  -- Maximum width of a stored value. Intermediate results inside an
  -- operation are not limited by this.
  constant q_max_width_c : natural := 64;

  type q_round_t is (
    -- Toward negative infinity, i.e. dropping LSBs
    Q_ROUND_TRUNCATE,
    -- Toward zero
    Q_ROUND_TOWARD_ZERO,
    -- To nearest, ties toward positive infinity
    Q_ROUND_HALF_UP,
    -- To nearest, ties to even
    Q_ROUND_HALF_EVEN
    );

  type q_overflow_t is (
    -- Drop MSBs
    Q_OVERFLOW_WRAP,
    -- Clamp to the nearest representable bound
    Q_OVERFLOW_SATURATE,
    -- Drop MSBs, fail in simulation if the value changed
    Q_OVERFLOW_ASSERT
    );

  type q_config_t is
  record
    msb: integer;
    lsb: integer;
    is_signed: boolean;
    round: q_round_t;
    overflow: q_overflow_t;
  end record;

  type q_config_vector is array (natural range <>) of q_config_t;

  -- Bit i holds weight 2^(lsb+i), bits at index width and above are
  -- unused.
  subtype q_bits_t is std_ulogic_vector(q_max_width_c - 1 downto 0);

  type q_t is
  record
    bits: q_bits_t;
    -- pragma translate_off
    tagged: boolean;
    tag: q_config_t;
    -- pragma translate_on
  end record;

  type q_vector is array (natural range <>) of q_t;

  -- Implementation choices for operations. They never change results.
  -- Values must only be built through q_impl().
  type q_impl_t is
  record
    -- Maximum count of non-zero digits in the canonical signed digit
    -- form of a constant multiplier for it to be computed with shifts
    -- and adds rather than a multiplier.
    max_terms: positive;
    -- Multipliers in a product of two complex values: 4, or 3 at the
    -- cost of adders before and after them.
    complex_multipliers: natural range 3 to 4;
  end record;

  constant q_impl_default_c : q_impl_t := (max_terms => 2, complex_multipliers => 4);

  function q_impl(max_terms: positive := 2;
                  complex_multipliers: natural range 3 to 4 := 4) return q_impl_t;

  -- Format factory. Fails if msb < lsb or if width exceeds
  -- q_max_width_c.
  function q_config(msb, lsb: integer;
                    is_signed: boolean;
                    round: q_round_t := Q_ROUND_TRUNCATE;
                    overflow: q_overflow_t := Q_OVERFLOW_WRAP) return q_config_t;
  -- Unsigned format shorthand
  function uq(msb, lsb: integer;
              round: q_round_t := Q_ROUND_TRUNCATE;
              overflow: q_overflow_t := Q_OVERFLOW_WRAP) return q_config_t;
  -- Signed format shorthand
  function sq(msb, lsb: integer;
              round: q_round_t := Q_ROUND_TRUNCATE;
              overflow: q_overflow_t := Q_OVERFLOW_WRAP) return q_config_t;

  -- Format with policies replaced
  function with_round(c: q_config_t; round: q_round_t) return q_config_t;
  function with_overflow(c: q_config_t; overflow: q_overflow_t) return q_config_t;

  function width(c: q_config_t) return natural;
  -- Whether both formats have the same bit layout, policies ignored
  function same_format(ca, cb: q_config_t) return boolean;
  function min_real(c: q_config_t) return real;
  function max_real(c: q_config_t) return real;
  -- Weight of the LSB
  function epsilon(c: q_config_t) return real;
  -- Formatted as "uq(msb,lsb)" or "sq(msb,lsb)"
  function to_string(c: q_config_t) return string;

  -- Smallest formats holding any exact result of the operation.
  -- Policies are taken from the first operand.
  function add_config(ca, cb: q_config_t) return q_config_t;
  function sub_config(ca, cb: q_config_t) return q_config_t;
  function mul_config(ca, cb: q_config_t) return q_config_t;
  function neg_config(c: q_config_t) return q_config_t;
  function absolute_config(c: q_config_t) return q_config_t;
  -- Sum of a given number of terms of format c
  function sum_config(c: q_config_t; terms: positive) return q_config_t;
  -- Format holding any value of either format
  function union_config(ca, cb: q_config_t) return q_config_t;
  -- Format of a value of format c multiplied by 2^n
  function scale_config(c: q_config_t; n: integer) return q_config_t;
  -- Smallest format holding value with given LSB weight index,
  -- signed if value is negative
  function real_config(value: real; lsb: integer) return q_config_t;

  -- Value construction, following c's policies
  function zero(c: q_config_t) return q_t;
  function highest(c: q_config_t) return q_t;
  function lowest(c: q_config_t) return q_t;
  function to_q(c: q_config_t; value: real) return q_t;
  -- From integer values
  function to_q(c: q_config_t; value: unsigned) return q_t;
  function to_q(c: q_config_t; value: signed) return q_t;
  -- From legacy types, format of value given by its range
  function to_q(c: q_config_t; value: ufixed) return q_t;
  function to_q(c: q_config_t; value: sfixed) return q_t;

  -- Raw bit layout, width(c) bits, descending range down to 0
  function to_suv(c: q_config_t; a: q_t) return std_ulogic_vector;
  function from_suv(c: q_config_t; bits: std_ulogic_vector) return q_t;

  -- Value extraction
  function to_real(c: q_config_t; a: q_t) return real;
  -- Return ufixed(c.msb downto c.lsb), c must be unsigned
  function to_ufixed(c: q_config_t; a: q_t) return ufixed;
  -- Return sfixed(c.msb downto c.lsb), c must be signed
  function to_sfixed(c: q_config_t; a: q_t) return sfixed;
  -- '1' for negative values, always '0' for unsigned formats
  function sign(c: q_config_t; a: q_t) return std_ulogic;
  function is_zero(c: q_config_t; a: q_t) return boolean;
  function to_string(c: q_config_t; a: q_t) return string;

  -- Format conversion following cr's policies
  function resize(cr, ca: q_config_t; a: q_t) return q_t;

  -- Multiplication by 2^n. Bits are unchanged, result has format
  -- scale_config(ca, n).
  function scale(ca: q_config_t; a: q_t; n: integer) return q_t;

  -- Arithmetic operations come in three forms:
  -- - op(cr, ca, a, cb, b): each operand with its format, result in
  --   format cr,
  -- - op(c, a, b): operands and result share format c,
  -- - op(cr, ca, a, b): b is a static real constant. Its format is
  --   deduced so that its quantization contributes less than half an
  --   LSB of cr to the result. A constant that quantizes to 0 for
  --   add and sub reduces to resize(cr, ca, a). For mul, see impl.
  function add(cr, ca: q_config_t; a: q_t; cb: q_config_t; b: q_t) return q_t;
  function add(c: q_config_t; a, b: q_t) return q_t;
  function add(cr, ca: q_config_t; a: q_t; b: real) return q_t;

  function sub(cr, ca: q_config_t; a: q_t; cb: q_config_t; b: q_t) return q_t;
  function sub(c: q_config_t; a, b: q_t) return q_t;
  function sub(cr, ca: q_config_t; a: q_t; b: real) return q_t;

  function mul(cr, ca: q_config_t; a: q_t; cb: q_config_t; b: q_t) return q_t;
  function mul(c: q_config_t; a, b: q_t) return q_t;
  function mul(cr, ca: q_config_t; a: q_t; b: real;
               impl: q_impl_t := q_impl_default_c) return q_t;

  function neg(cr, ca: q_config_t; a: q_t) return q_t;
  function neg(c: q_config_t; a: q_t) return q_t;

  function absolute(cr, ca: q_config_t; a: q_t) return q_t;
  function absolute(c: q_config_t; a: q_t) return q_t;

  -- Exact comparisons, same three forms as arithmetic operations
  -- without result format. lt and ge against a real whose comparison
  -- bound is 0 reduce to the sign bit.
  function eq(ca: q_config_t; a: q_t; cb: q_config_t; b: q_t) return boolean;
  function eq(c: q_config_t; a, b: q_t) return boolean;
  function eq(ca: q_config_t; a: q_t; b: real) return boolean;

  function ne(ca: q_config_t; a: q_t; cb: q_config_t; b: q_t) return boolean;
  function ne(c: q_config_t; a, b: q_t) return boolean;
  function ne(ca: q_config_t; a: q_t; b: real) return boolean;

  function lt(ca: q_config_t; a: q_t; cb: q_config_t; b: q_t) return boolean;
  function lt(c: q_config_t; a, b: q_t) return boolean;
  function lt(ca: q_config_t; a: q_t; b: real) return boolean;

  function le(ca: q_config_t; a: q_t; cb: q_config_t; b: q_t) return boolean;
  function le(c: q_config_t; a, b: q_t) return boolean;
  function le(ca: q_config_t; a: q_t; b: real) return boolean;

  function gt(ca: q_config_t; a: q_t; cb: q_config_t; b: q_t) return boolean;
  function gt(c: q_config_t; a, b: q_t) return boolean;
  function gt(ca: q_config_t; a: q_t; b: real) return boolean;

  function ge(ca: q_config_t; a: q_t; cb: q_config_t; b: q_t) return boolean;
  function ge(c: q_config_t; a, b: q_t) return boolean;
  function ge(ca: q_config_t; a: q_t; b: real) return boolean;

end package fixed_point;

package body fixed_point is

  function q_config(msb, lsb: integer;
                    is_signed: boolean;
                    round: q_round_t := Q_ROUND_TRUNCATE;
                    overflow: q_overflow_t := Q_OVERFLOW_WRAP) return q_config_t
  is
  begin
    assert msb >= lsb
      report "q_config: msb " & integer'image(msb)
      & " below lsb " & integer'image(lsb)
      severity failure;
    assert msb - lsb + 1 <= q_max_width_c
      report "q_config: width " & integer'image(msb - lsb + 1)
      & " exceeds " & integer'image(q_max_width_c)
      severity failure;

    return (msb => msb, lsb => lsb, is_signed => is_signed,
            round => round, overflow => overflow);
  end function;

  function uq(msb, lsb: integer;
              round: q_round_t := Q_ROUND_TRUNCATE;
              overflow: q_overflow_t := Q_OVERFLOW_WRAP) return q_config_t
  is
  begin
    return q_config(msb, lsb, false, round, overflow);
  end function;

  function sq(msb, lsb: integer;
              round: q_round_t := Q_ROUND_TRUNCATE;
              overflow: q_overflow_t := Q_OVERFLOW_WRAP) return q_config_t
  is
  begin
    return q_config(msb, lsb, true, round, overflow);
  end function;

  function with_round(c: q_config_t; round: q_round_t) return q_config_t
  is
    variable ret: q_config_t := c;
  begin
    ret.round := round;
    return ret;
  end function;

  function with_overflow(c: q_config_t; overflow: q_overflow_t) return q_config_t
  is
    variable ret: q_config_t := c;
  begin
    ret.overflow := overflow;
    return ret;
  end function;

  function q_impl(max_terms: positive := 2;
                  complex_multipliers: natural range 3 to 4 := 4) return q_impl_t
  is
  begin
    return (max_terms => max_terms, complex_multipliers => complex_multipliers);
  end function;

  function width(c: q_config_t) return natural
  is
  begin
    return c.msb - c.lsb + 1;
  end function;

  function same_format(ca, cb: q_config_t) return boolean
  is
  begin
    return ca.msb = cb.msb
      and ca.lsb = cb.lsb
      and ca.is_signed = cb.is_signed;
  end function;

  function min_real(c: q_config_t) return real
  is
  begin
    if c.is_signed then
      return -(2.0 ** c.msb);
    end if;
    return 0.0;
  end function;

  function max_real(c: q_config_t) return real
  is
  begin
    if c.is_signed then
      return 2.0 ** c.msb - 2.0 ** c.lsb;
    end if;
    return 2.0 ** (c.msb + 1) - 2.0 ** c.lsb;
  end function;

  function epsilon(c: q_config_t) return real
  is
  begin
    return 2.0 ** c.lsb;
  end function;

  function to_string(c: q_config_t) return string
  is
  begin
    if c.is_signed then
      return "sq(" & integer'image(c.msb) & "," & integer'image(c.lsb) & ")";
    end if;
    return "uq(" & integer'image(c.msb) & "," & integer'image(c.lsb) & ")";
  end function;

  -- Index of the top bit of a value of format c held as signed, i.e.
  -- with an extra sign bit for unsigned formats.
  function signed_msb(c: q_config_t) return integer
  is
  begin
    if c.is_signed then
      return c.msb;
    end if;
    return c.msb + 1;
  end function;

  -- Exponent of the bound on the magnitude of values of format c
  function magnitude_msb(c: q_config_t) return integer
  is
  begin
    if c.is_signed then
      return c.msb;
    end if;
    return c.msb + 1;
  end function;

  function add_config(ca, cb: q_config_t) return q_config_t
  is
  begin
    if not ca.is_signed and not cb.is_signed then
      return q_config(nsl_math.arith.max(ca.msb, cb.msb) + 1,
                      nsl_math.arith.min(ca.lsb, cb.lsb),
                      false, ca.round, ca.overflow);
    end if;
    return q_config(nsl_math.arith.max(signed_msb(ca), signed_msb(cb)) + 1,
                    nsl_math.arith.min(ca.lsb, cb.lsb),
                    true, ca.round, ca.overflow);
  end function;

  function sub_config(ca, cb: q_config_t) return q_config_t
  is
  begin
    if not ca.is_signed and not cb.is_signed then
      return q_config(nsl_math.arith.max(ca.msb, cb.msb) + 1,
                      nsl_math.arith.min(ca.lsb, cb.lsb),
                      true, ca.round, ca.overflow);
    end if;
    return q_config(nsl_math.arith.max(signed_msb(ca), signed_msb(cb)) + 1,
                    nsl_math.arith.min(ca.lsb, cb.lsb),
                    true, ca.round, ca.overflow);
  end function;

  function mul_config(ca, cb: q_config_t) return q_config_t
  is
  begin
    return q_config(ca.msb + cb.msb + 1,
                    ca.lsb + cb.lsb,
                    ca.is_signed or cb.is_signed,
                    ca.round, ca.overflow);
  end function;

  function neg_config(c: q_config_t) return q_config_t
  is
  begin
    return q_config(c.msb + 1, c.lsb, true, c.round, c.overflow);
  end function;

  function absolute_config(c: q_config_t) return q_config_t
  is
  begin
    return q_config(c.msb, c.lsb, false, c.round, c.overflow);
  end function;

  function sum_config(c: q_config_t; terms: positive) return q_config_t
  is
  begin
    return q_config(c.msb + nsl_math.arith.log2(terms), c.lsb,
                    c.is_signed, c.round, c.overflow);
  end function;

  function union_config(ca, cb: q_config_t) return q_config_t
  is
  begin
    if not ca.is_signed and not cb.is_signed then
      return q_config(nsl_math.arith.max(ca.msb, cb.msb),
                      nsl_math.arith.min(ca.lsb, cb.lsb),
                      false, ca.round, ca.overflow);
    end if;
    return q_config(nsl_math.arith.max(signed_msb(ca), signed_msb(cb)),
                    nsl_math.arith.min(ca.lsb, cb.lsb),
                    true, ca.round, ca.overflow);
  end function;

  function scale_config(c: q_config_t; n: integer) return q_config_t
  is
  begin
    return q_config(c.msb + n, c.lsb + n, c.is_signed, c.round, c.overflow);
  end function;

  -- Real helpers. Values handled here are integers held as reals.

  function round_real(s: real; r: q_round_t) return real
  is
    constant f: real := floor(s);
  begin
    case r is
      when Q_ROUND_TRUNCATE =>
        return f;
      when Q_ROUND_TOWARD_ZERO =>
        if s < 0.0 then
          return ceil(s);
        end if;
        return f;
      when Q_ROUND_HALF_UP =>
        return floor(s + 0.5);
      when Q_ROUND_HALF_EVEN =>
        if s - f > 0.5 then
          return f + 1.0;
        elsif s - f < 0.5 then
          return f;
        elsif f - 2.0 * floor(f / 2.0) /= 0.0 then
          return f + 1.0;
        end if;
        return f;
    end case;
  end function;

  -- Two's complement of n modulo 2^w
  function real_bits(n: real; w: positive) return std_ulogic_vector
  is
    variable m: real := n - 2.0 ** w * floor(n / 2.0 ** w);
    variable ret: std_ulogic_vector(w-1 downto 0) := (others => '0');
  begin
    for i in w-1 downto 0
    loop
      if m >= 2.0 ** i then
        ret(i) := '1';
        m := m - 2.0 ** i;
      end if;
    end loop;
    return ret;
  end function;

  -- n clamped to the range of a w-bit signed
  function real_clamped(n: real; w: positive) return signed
  is
    constant hi: real := 2.0 ** (w-1) - 1.0;
    constant lo: real := -(2.0 ** (w-1));
  begin
    if n > hi then
      return signed(real_bits(hi, w));
    elsif n < lo then
      return signed(real_bits(lo, w));
    end if;
    return signed(real_bits(n, w));
  end function;

  function signed_width(n: real) return positive
  is
    variable k: positive := 1;
  begin
    while n < -(2.0 ** (k-1)) or n > 2.0 ** (k-1) - 1.0
    loop
      k := k + 1;
    end loop;
    return k;
  end function;

  -- Nearest integer of value / 2^lsb
  function const_n(value: real; lsb: integer) return real
  is
  begin
    return floor(value * 2.0 ** (-lsb) + 0.5);
  end function;

  function trailing_zeros(n: real) return natural
  is
    variable m: real := n;
    variable ret: natural := 0;
  begin
    while m /= 0.0 and m / 2.0 = floor(m / 2.0)
    loop
      m := m / 2.0;
      ret := ret + 1;
    end loop;
    return ret;
  end function;

  -- A constant quantized to the nearest multiple of 2^lsb is held
  -- as a signed integer const_signed(value, lsb) of weight
  -- 2^const_lsb(value, lsb), without trailing zeros.
  function const_lsb(value: real; lsb: integer) return integer
  is
  begin
    return lsb + trailing_zeros(const_n(value, lsb));
  end function;

  function const_signed(value: real; lsb: integer) return signed
  is
    constant n: real := const_n(value, lsb) / 2.0 ** trailing_zeros(const_n(value, lsb));
  begin
    return signed(real_bits(n, signed_width(n)));
  end function;

  function real_config(value: real; lsb: integer) return q_config_t
  is
    constant n: real := const_n(value, lsb);
    variable k: positive := 1;
  begin
    if value < 0.0 then
      return sq(lsb + signed_width(n) - 1, lsb);
    end if;
    while n > 2.0 ** k - 1.0
    loop
      k := k + 1;
    end loop;
    return uq(lsb + k - 1, lsb);
  end function;

  -- Canonical signed digit form of integer n: digits d(i) in
  -- {-1, 0, 1} with n = sum(d(i) * 2^i) and no two adjacent non-zero
  -- digits. csd_digit(n, i) is d(i), csd_length(n) is the count of
  -- digits up to the last non-zero one.

  function csd_digit(n: real; i: natural) return integer
  is
    variable m: real := n;
    variable d: integer := 0;
  begin
    for k in 0 to i
    loop
      if m - 2.0 * floor(m / 2.0) = 0.0 then
        d := 0;
      elsif m - 4.0 * floor(m / 4.0) = 1.0 then
        d := 1;
      else
        d := -1;
      end if;
      m := (m - real(d)) / 2.0;
    end loop;
    return d;
  end function;

  function csd_length(n: real) return natural
  is
    variable m: real := n;
    variable ret: natural := 0;
  begin
    while m /= 0.0
    loop
      if m - 2.0 * floor(m / 2.0) /= 0.0 then
        if m - 4.0 * floor(m / 4.0) = 1.0 then
          m := m - 1.0;
        else
          m := m + 1.0;
        end if;
      end if;
      m := m / 2.0;
      ret := ret + 1;
    end loop;
    return ret;
  end function;

  function csd_terms(n: real) return natural
  is
    variable ret: natural := 0;
  begin
    for i in 0 to csd_length(n) - 1
    loop
      if csd_digit(n, i) /= 0 then
        ret := ret + 1;
      end if;
    end loop;
    return ret;
  end function;

  -- Index of the first positive CSD digit of n, -1 if none
  function csd_first_positive(n: real) return integer
  is
  begin
    for i in 0 to csd_length(n) - 1
    loop
      if csd_digit(n, i) = 1 then
        return i;
      end if;
    end loop;
    return -1;
  end function;

  -- Value plumbing

  procedure format_check(c: q_config_t; a: q_t; context: string)
  is
  begin
    -- pragma translate_off
    assert not a.tagged or same_format(c, a.tag)
      report context & ": value of format " & to_string(a.tag)
      & " used as " & to_string(c)
      severity failure;
    -- pragma translate_on
  end procedure;

  function make(c: q_config_t; bits: std_ulogic_vector) return q_t
  is
    variable ret: q_t;
  begin
    ret.bits := (others => '-');
    ret.bits(width(c)-1 downto 0) := bits;
    -- pragma translate_off
    ret.tagged := true;
    ret.tag := c;
    -- pragma translate_on
    return ret;
  end function;

  -- Value of a as a signed integer of weight 2^c.lsb
  function ext(c: q_config_t; a: q_t; context: string) return signed
  is
    constant w: natural := width(c);
    variable ret: signed(signed_msb(c) - c.lsb downto 0);
  begin
    format_check(c, a, context);
    if c.is_signed then
      ret := signed(a.bits(w-1 downto 0));
    else
      ret := signed(std_ulogic_vector'('0' & a.bits(w-1 downto 0)));
    end if;
    return ret;
  end function;

  -- Sum or difference of signed integers x of weight 2^xl and y of
  -- weight 2^yl, of weight 2^min(xl, yl).
  function sum_s(x: signed; xl: integer;
                 y: signed; yl: integer;
                 subtract: boolean) return signed
  is
    constant l: integer := nsl_math.arith.min(xl, yl);
    constant m: integer := nsl_math.arith.max(xl + x'length - 1, yl + y'length - 1) + 1;
    variable xa, ya: signed(m - l downto 0);
  begin
    xa := shift_left(resize(x, m - l + 1), xl - l);
    ya := shift_left(resize(y, m - l + 1), yl - l);
    if subtract then
      return xa - ya;
    end if;
    return xa + ya;
  end function;

  -- Signed integer x of weight 2^x_lsb brought into format cr
  function narrow(cr: q_config_t; x: signed; x_lsb: integer) return q_t
  is
    alias xn: signed(x'length-1 downto 0) is x;
    constant w: natural := width(cr);
    constant d: integer := cr.lsb - x_lsb;
    constant el: natural := nsl_math.arith.max(x'length, d + 1) + 1;
    constant yl: natural := x'length - d + (el - x'length) * boolean'pos(d > 0);
    constant zl: natural := nsl_math.arith.max(yl, w + 1);
    variable e: signed(el-1 downto 0);
    variable y: signed(yl-1 downto 0);
    variable z, hi, lo: signed(zl-1 downto 0);
    variable round_up: boolean;
  begin
    if d > 0 then
      e := resize(xn, el);
      y := e(el-1 downto d);
      case cr.round is
        when Q_ROUND_TRUNCATE =>
          round_up := false;
        when Q_ROUND_TOWARD_ZERO =>
          round_up := e(el-1) = '1' and e(d-1 downto 0) /= 0;
        when Q_ROUND_HALF_UP =>
          round_up := e(d-1) = '1';
        when Q_ROUND_HALF_EVEN =>
          round_up := e(d-1) = '1'
                      and (y(0) = '1' or (d > 1 and e(d-2 downto 0) /= 0));
      end case;
      if round_up then
        y := y + 1;
      end if;
    else
      y := shift_left(resize(xn, yl), -d);
    end if;

    z := resize(y, zl);
    hi := (others => '0');
    lo := (others => '0');
    if cr.is_signed then
      hi(w-2 downto 0) := (others => '1');
      lo(zl-1 downto w-1) := (others => '1');
    else
      hi(w-1 downto 0) := (others => '1');
    end if;

    case cr.overflow is
      when Q_OVERFLOW_WRAP =>
        null;
      when Q_OVERFLOW_SATURATE =>
        if z > hi then
          z := hi;
        elsif z < lo then
          z := lo;
        end if;
      when Q_OVERFLOW_ASSERT =>
        null;
        -- pragma translate_off
        assert is_x(std_ulogic_vector(z)) or (z <= hi and z >= lo)
          report "Overflow when converting to " & to_string(cr)
          severity failure;
        -- pragma translate_on
    end case;

    return make(cr, std_ulogic_vector(z(w-1 downto 0)));
  end function;

  -- Value construction

  function zero(c: q_config_t) return q_t
  is
    constant bits: std_ulogic_vector(width(c)-1 downto 0) := (others => '0');
  begin
    return make(c, bits);
  end function;

  function highest(c: q_config_t) return q_t
  is
    variable bits: std_ulogic_vector(width(c)-1 downto 0) := (others => '1');
  begin
    if c.is_signed then
      bits(bits'left) := '0';
    end if;
    return make(c, bits);
  end function;

  function lowest(c: q_config_t) return q_t
  is
    variable bits: std_ulogic_vector(width(c)-1 downto 0) := (others => '0');
  begin
    if c.is_signed then
      bits(bits'left) := '1';
    end if;
    return make(c, bits);
  end function;

  function to_q(c: q_config_t; value: real) return q_t
  is
    constant w: natural := width(c);
    constant lo: real := min_real(c) * 2.0 ** (-c.lsb);
    constant hi: real := max_real(c) * 2.0 ** (-c.lsb);
    variable n: real := round_real(value * 2.0 ** (-c.lsb), c.round);
  begin
    case c.overflow is
      when Q_OVERFLOW_WRAP =>
        null;
      when Q_OVERFLOW_SATURATE =>
        if n > hi then
          n := hi;
        elsif n < lo then
          n := lo;
        end if;
      when Q_OVERFLOW_ASSERT =>
        assert n <= hi and n >= lo
          report "Overflow when converting " & real'image(value)
          & " to " & to_string(c)
          severity failure;
    end case;
    return make(c, real_bits(n, w));
  end function;

  function to_q(c: q_config_t; value: unsigned) return q_t
  is
  begin
    if value'length = 0 then
      return zero(c);
    end if;
    return narrow(c, signed('0' & value), 0);
  end function;

  function to_q(c: q_config_t; value: signed) return q_t
  is
  begin
    if value'length = 0 then
      return zero(c);
    end if;
    return narrow(c, value, 0);
  end function;

  function to_q(c: q_config_t; value: ufixed) return q_t
  is
  begin
    if value'length = 0 then
      return zero(c);
    end if;
    return narrow(c, signed(std_ulogic_vector'('0' & to_suv(value))), value'right);
  end function;

  function to_q(c: q_config_t; value: sfixed) return q_t
  is
  begin
    if value'length = 0 then
      return zero(c);
    end if;
    return narrow(c, signed(to_suv(value)), value'right);
  end function;

  function to_suv(c: q_config_t; a: q_t) return std_ulogic_vector
  is
    constant ret: std_ulogic_vector(width(c)-1 downto 0) := a.bits(width(c)-1 downto 0);
  begin
    format_check(c, a, "to_suv");
    return ret;
  end function;

  function from_suv(c: q_config_t; bits: std_ulogic_vector) return q_t
  is
  begin
    assert bits'length = width(c)
      report "from_suv: " & integer'image(bits'length)
      & " bits for " & to_string(c)
      severity failure;
    return make(c, bits);
  end function;

  -- Value extraction

  function to_real(c: q_config_t; a: q_t) return real
  is
    constant w: natural := width(c);
    variable ret: real := 0.0;
  begin
    format_check(c, a, "to_real");
    for i in w-1 downto 0
    loop
      ret := ret * 2.0;
      case a.bits(i) is
        when '1' | 'H' => ret := ret + 1.0;
        when '0' | 'L' => null;
        when others =>
          report "to_real: metavalue detected, taken as 0" severity warning;
      end case;
    end loop;
    if c.is_signed and to_x01(a.bits(w-1)) = '1' then
      ret := ret - 2.0 ** w;
    end if;
    return ret * 2.0 ** c.lsb;
  end function;

  function to_ufixed(c: q_config_t; a: q_t) return ufixed
  is
    variable ret: ufixed(c.msb downto c.lsb);
  begin
    assert not c.is_signed
      report "to_ufixed: format " & to_string(c) & " is signed"
      severity failure;
    format_check(c, a, "to_ufixed");
    for i in ret'range
    loop
      ret(i) := a.bits(i - c.lsb);
    end loop;
    return ret;
  end function;

  function to_sfixed(c: q_config_t; a: q_t) return sfixed
  is
    variable ret: sfixed(c.msb downto c.lsb);
  begin
    assert c.is_signed
      report "to_sfixed: format " & to_string(c) & " is unsigned"
      severity failure;
    format_check(c, a, "to_sfixed");
    for i in ret'range
    loop
      ret(i) := a.bits(i - c.lsb);
    end loop;
    return ret;
  end function;

  function sign(c: q_config_t; a: q_t) return std_ulogic
  is
  begin
    format_check(c, a, "sign");
    if c.is_signed then
      return a.bits(width(c)-1);
    end if;
    return '0';
  end function;

  function is_zero(c: q_config_t; a: q_t) return boolean
  is
  begin
    format_check(c, a, "is_zero");
    for i in width(c)-1 downto 0
    loop
      if a.bits(i) /= '0' then
        return false;
      end if;
    end loop;
    return true;
  end function;

  function to_string(c: q_config_t; a: q_t) return string
  is
  begin
    return real'image(to_real(c, a)) & " " & to_string(c);
  end function;

  function resize(cr, ca: q_config_t; a: q_t) return q_t
  is
  begin
    return narrow(cr, ext(ca, a, "resize"), ca.lsb);
  end function;

  function scale(ca: q_config_t; a: q_t; n: integer) return q_t
  is
    variable ret: q_t := a;
  begin
    format_check(ca, a, "scale");
    -- pragma translate_off
    ret.tag := scale_config(ca, n);
    -- pragma translate_on
    return ret;
  end function;

  -- Arithmetic

  function add(cr, ca: q_config_t; a: q_t; cb: q_config_t; b: q_t) return q_t
  is
  begin
    return narrow(cr,
                  sum_s(ext(ca, a, "add"), ca.lsb, ext(cb, b, "add"), cb.lsb, false),
                  nsl_math.arith.min(ca.lsb, cb.lsb));
  end function;

  function add(c: q_config_t; a, b: q_t) return q_t
  is
  begin
    return add(c, c, a, c, b);
  end function;

  -- Constant with quantization error at most a quarter LSB of cr
  function add(cr, ca: q_config_t; a: q_t; b: real) return q_t
  is
    constant bl: integer := const_lsb(b, cr.lsb - 1);
  begin
    if const_n(b, cr.lsb - 1) = 0.0 then
      return resize(cr, ca, a);
    end if;
    return narrow(cr,
                  sum_s(ext(ca, a, "add"), ca.lsb, const_signed(b, cr.lsb - 1), bl, false),
                  nsl_math.arith.min(ca.lsb, bl));
  end function;

  function sub(cr, ca: q_config_t; a: q_t; cb: q_config_t; b: q_t) return q_t
  is
  begin
    return narrow(cr,
                  sum_s(ext(ca, a, "sub"), ca.lsb, ext(cb, b, "sub"), cb.lsb, true),
                  nsl_math.arith.min(ca.lsb, cb.lsb));
  end function;

  function sub(c: q_config_t; a, b: q_t) return q_t
  is
  begin
    return sub(c, c, a, c, b);
  end function;

  function sub(cr, ca: q_config_t; a: q_t; b: real) return q_t
  is
  begin
    return add(cr, ca, a, -b);
  end function;

  function mul(cr, ca: q_config_t; a: q_t; cb: q_config_t; b: q_t) return q_t
  is
  begin
    return narrow(cr, ext(ca, a, "mul") * ext(cb, b, "mul"), ca.lsb + cb.lsb);
  end function;

  function mul(c: q_config_t; a, b: q_t) return q_t
  is
  begin
    return mul(c, c, a, c, b);
  end function;

  -- Constant error times |a| <= 2^magnitude_msb(ca) stays within a
  -- quarter LSB of cr
  function mul(cr, ca: q_config_t; a: q_t; b: real;
               impl: q_impl_t := q_impl_default_c) return q_t
  is
    constant lb: integer := cr.lsb - magnitude_msb(ca) - 1;
    constant bl: integer := const_lsb(b, lb);
    -- Quantized constant is n * 2^bl, n odd
    constant n: real := const_n(b, lb) / 2.0 ** (bl - lb);
    constant x: signed := ext(ca, a, "mul");
    constant digits: natural := csd_length(n);
    constant first: integer := csd_first_positive(n);
    -- Partial sums of CSD terms stay below 2^digits in magnitude
    variable acc: signed(x'length + digits - 1 downto 0);
  begin
    if csd_terms(n) <= impl.max_terms then
      acc := (others => '0');
      if first >= 0 then
        acc := shift_left(resize(x, acc'length), first);
      end if;
      for i in 0 to digits - 1
      loop
        next when i = first;
        case csd_digit(n, i) is
          when 1 => acc := acc + shift_left(resize(x, acc'length), i);
          when -1 => acc := acc - shift_left(resize(x, acc'length), i);
          when others => null;
        end case;
      end loop;
      return narrow(cr, acc, ca.lsb + bl);
    end if;
    return narrow(cr, x * const_signed(b, lb), ca.lsb + bl);
  end function;

  function neg(cr, ca: q_config_t; a: q_t) return q_t
  is
    constant x: signed := ext(ca, a, "neg");
  begin
    return narrow(cr, -resize(x, x'length + 1), ca.lsb);
  end function;

  function neg(c: q_config_t; a: q_t) return q_t
  is
  begin
    return neg(c, c, a);
  end function;

  function absolute(cr, ca: q_config_t; a: q_t) return q_t
  is
    constant x: signed := ext(ca, a, "absolute");
  begin
    return narrow(cr, abs(resize(x, x'length + 1)), ca.lsb);
  end function;

  function absolute(c: q_config_t; a: q_t) return q_t
  is
  begin
    return absolute(c, c, a);
  end function;

  -- Comparisons

  function diff(ca: q_config_t; a: q_t; cb: q_config_t; b: q_t) return signed
  is
  begin
    return sum_s(ext(ca, a, "compare"), ca.lsb, ext(cb, b, "compare"), cb.lsb, true);
  end function;

  function eq(ca: q_config_t; a: q_t; cb: q_config_t; b: q_t) return boolean
  is
  begin
    return diff(ca, a, cb, b) = 0;
  end function;

  function lt(ca: q_config_t; a: q_t; cb: q_config_t; b: q_t) return boolean
  is
    constant d: signed := diff(ca, a, cb, b);
  begin
    return d(d'left) = '1';
  end function;

  -- Comparing a to a real reduces to comparing integer x = a / 2^lsb
  -- to an integer bound on s = b / 2^lsb: x < s iff x < ceil(s),
  -- x <= s iff x <= floor(s). Bounds are clamped to a range wider
  -- than x, which preserves results.

  function eq(ca: q_config_t; a: q_t; b: real) return boolean
  is
    constant x: signed := ext(ca, a, "compare");
    constant s: real := b * 2.0 ** (-ca.lsb);
  begin
    return floor(s) = s and x = real_clamped(s, x'length + 1);
  end function;

  function lt(ca: q_config_t; a: q_t; b: real) return boolean
  is
    constant x: signed := ext(ca, a, "compare");
  begin
    if ceil(b * 2.0 ** (-ca.lsb)) = 0.0 then
      return sign(ca, a) = '1';
    end if;
    return x < real_clamped(ceil(b * 2.0 ** (-ca.lsb)), x'length + 1);
  end function;

  function le(ca: q_config_t; a: q_t; b: real) return boolean
  is
    constant x: signed := ext(ca, a, "compare");
  begin
    return x <= real_clamped(floor(b * 2.0 ** (-ca.lsb)), x'length + 1);
  end function;

  function eq(c: q_config_t; a, b: q_t) return boolean
  is
  begin
    return eq(c, a, c, b);
  end function;

  function ne(ca: q_config_t; a: q_t; cb: q_config_t; b: q_t) return boolean
  is
  begin
    return not eq(ca, a, cb, b);
  end function;

  function ne(c: q_config_t; a, b: q_t) return boolean
  is
  begin
    return not eq(c, a, c, b);
  end function;

  function ne(ca: q_config_t; a: q_t; b: real) return boolean
  is
  begin
    return not eq(ca, a, b);
  end function;

  function lt(c: q_config_t; a, b: q_t) return boolean
  is
  begin
    return lt(c, a, c, b);
  end function;

  function le(ca: q_config_t; a: q_t; cb: q_config_t; b: q_t) return boolean
  is
  begin
    return not lt(cb, b, ca, a);
  end function;

  function le(c: q_config_t; a, b: q_t) return boolean
  is
  begin
    return not lt(c, b, c, a);
  end function;

  function gt(ca: q_config_t; a: q_t; cb: q_config_t; b: q_t) return boolean
  is
  begin
    return lt(cb, b, ca, a);
  end function;

  function gt(c: q_config_t; a, b: q_t) return boolean
  is
  begin
    return lt(c, b, c, a);
  end function;

  function gt(ca: q_config_t; a: q_t; b: real) return boolean
  is
  begin
    return not le(ca, a, b);
  end function;

  function ge(ca: q_config_t; a: q_t; cb: q_config_t; b: q_t) return boolean
  is
  begin
    return not lt(ca, a, cb, b);
  end function;

  function ge(c: q_config_t; a, b: q_t) return boolean
  is
  begin
    return not lt(c, a, c, b);
  end function;

  function ge(ca: q_config_t; a: q_t; b: real) return boolean
  is
  begin
    return not lt(ca, a, b);
  end function;

end package body fixed_point;
