library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_data, nsl_fixed_point;
use nsl_data.bytestream.all;
use nsl_data.endian.all;
use nsl_fixed_point.fixed_point.all;

-- Byte serialization of fixed point values.
--
-- A value is held in a container of whole bytes. A serialization
-- configuration (q_serial_t) gives how the value bits are coded, the
-- container size, where the value sits in it, what fills the remaining
-- bits and the byte order. The format itself is never serialized: both
-- ends must agree on it.
--
-- In a vector, values are serialized one after the other, element of
-- lowest index first.
--
-- Deserialization only reads the bits of the value, padding is
-- ignored.
package serialization is

  type q_alignment_t is (
    -- Value in the low bits of the container
    Q_ALIGN_RIGHT,
    -- Value in the high bits of the container
    Q_ALIGN_LEFT
    );

  type q_coding_t is (
    Q_CODING_TWOS_COMPLEMENT,
    -- Signed values only: the two's complement value with its most
    -- significant bit inverted, i.e. the value offset by half the range
    -- of the format, as an unsigned number
    Q_CODING_OFFSET_BINARY
    );

  type q_padding_t is (
    -- Sign extension above a right aligned two's complement signed
    -- value, zero everywhere else
    Q_PAD_EXTEND,
    Q_PAD_ZERO,
    Q_PAD_DONT_CARE
    );

  -- Values must only be built through q_serial().
  type q_serial_t is
  record
    coding: q_coding_t;
    -- Container size, 0 for the fewest bytes holding the format
    bytes: natural;
    alignment: q_alignment_t;
    padding: q_padding_t;
    endian: endian_t;
  end record;

  constant q_serial_default_c : q_serial_t := (
    coding => Q_CODING_TWOS_COMPLEMENT,
    bytes => 0,
    alignment => Q_ALIGN_RIGHT,
    padding => Q_PAD_EXTEND,
    endian => ENDIAN_LITTLE
    );

  function q_serial(bytes: natural := 0;
                    alignment: q_alignment_t := Q_ALIGN_RIGHT;
                    padding: q_padding_t := Q_PAD_EXTEND;
                    endian: endian_t := ENDIAN_LITTLE;
                    coding: q_coding_t := Q_CODING_TWOS_COMPLEMENT) return q_serial_t;

  -- Container size for a value of format c. Fails if the container is
  -- too small for the format.
  function container_bytes(c: q_config_t; s: q_serial_t) return positive;

  function to_bytes(c: q_config_t; s: q_serial_t; v: q_t) return byte_string;
  function to_bytes(c: q_config_t; s: q_serial_t; v: q_vector) return byte_string;
  -- data must hold exactly one container
  function from_bytes(c: q_config_t; s: q_serial_t; data: byte_string) return q_t;
  -- data must hold a whole count of containers
  function vector_from_bytes(c: q_config_t; s: q_serial_t; data: byte_string) return q_vector;

end package serialization;

package body serialization is

  function q_serial(bytes: natural := 0;
                    alignment: q_alignment_t := Q_ALIGN_RIGHT;
                    padding: q_padding_t := Q_PAD_EXTEND;
                    endian: endian_t := ENDIAN_LITTLE;
                    coding: q_coding_t := Q_CODING_TWOS_COMPLEMENT) return q_serial_t
  is
  begin
    return (coding => coding, bytes => bytes, alignment => alignment,
            padding => padding, endian => endian);
  end function;

  function container_bytes(c: q_config_t; s: q_serial_t) return positive
  is
  begin
    assert c.is_signed or s.coding = Q_CODING_TWOS_COMPLEMENT
      report "container_bytes: offset binary coding of unsigned " & to_string(c)
      severity failure;
    if s.bytes = 0 then
      return (width(c) + 7) / 8;
    end if;
    assert s.bytes * 8 >= width(c)
      report "container_bytes: " & integer'image(s.bytes)
      & " bytes cannot hold " & to_string(c)
      severity failure;
    return s.bytes;
  end function;

  function to_bytes(c: q_config_t; s: q_serial_t; v: q_t) return byte_string
  is
    constant w: natural := width(c);
    constant cw: natural := container_bytes(c, s) * 8;
    variable field: std_ulogic_vector(w-1 downto 0) := to_suv(c, v);
    variable pad: std_ulogic;
    variable word: std_ulogic_vector(cw-1 downto 0);
  begin
    if s.coding = Q_CODING_OFFSET_BINARY then
      field(w-1) := not field(w-1);
    end if;

    case s.padding is
      when Q_PAD_EXTEND =>
        if c.is_signed and s.coding = Q_CODING_TWOS_COMPLEMENT
          and s.alignment = Q_ALIGN_RIGHT then
          pad := field(w-1);
        else
          pad := '0';
        end if;
      when Q_PAD_ZERO =>
        pad := '0';
      when Q_PAD_DONT_CARE =>
        pad := '-';
    end case;

    word := (others => pad);
    if s.alignment = Q_ALIGN_RIGHT then
      word(w-1 downto 0) := field;
    else
      word(cw-1 downto cw-w) := field;
    end if;

    return to_endian(unsigned(word), s.endian);
  end function;

  function to_bytes(c: q_config_t; s: q_serial_t; v: q_vector) return byte_string
  is
    alias xv: q_vector(0 to v'length-1) is v;
    constant cb: positive := container_bytes(c, s);
    variable ret: byte_string(0 to v'length * cb - 1);
  begin
    for i in xv'range
    loop
      ret(i * cb to i * cb + cb - 1) := to_bytes(c, s, xv(i));
    end loop;
    return ret;
  end function;

  function from_bytes(c: q_config_t; s: q_serial_t; data: byte_string) return q_t
  is
    constant w: natural := width(c);
    constant cw: natural := container_bytes(c, s) * 8;
    variable word: std_ulogic_vector(cw-1 downto 0);
    variable field: std_ulogic_vector(w-1 downto 0);
  begin
    assert data'length * 8 = cw
      report "from_bytes: " & integer'image(data'length)
      & " bytes for a container of " & integer'image(cw / 8)
      severity failure;

    word := std_ulogic_vector(from_endian(data, s.endian));
    if s.alignment = Q_ALIGN_RIGHT then
      field := word(w-1 downto 0);
    else
      field := word(cw-1 downto cw-w);
    end if;
    if s.coding = Q_CODING_OFFSET_BINARY then
      field(w-1) := not field(w-1);
    end if;
    return from_suv(c, field);
  end function;

  function vector_from_bytes(c: q_config_t; s: q_serial_t; data: byte_string) return q_vector
  is
    alias xd: byte_string(0 to data'length-1) is data;
    constant cb: positive := container_bytes(c, s);
    variable ret: q_vector(0 to data'length / cb - 1);
  begin
    assert data'length mod cb = 0
      report "vector_from_bytes: " & integer'image(data'length)
      & " bytes is not a whole count of " & integer'image(cb) & " byte containers"
      severity failure;

    for i in ret'range
    loop
      ret(i) := from_bytes(c, s, xd(i * cb to i * cb + cb - 1));
    end loop;
    return ret;
  end function;

end package body serialization;
