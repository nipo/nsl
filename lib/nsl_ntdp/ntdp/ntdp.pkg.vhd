library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_data, nsl_time;
use nsl_data.bytestream.all;
use nsl_data.crc.all;
use nsl_data.endian.all;
use nsl_time.timestamp.all;

-- NTDP (NSL Time Distribution Protocol) protocol layer definitions.
--
-- Frame layout, CRC parameters, pack/unpack and validity helpers.
-- See lib/nsl_ntdp/index.rst for the specification.
package ntdp is

  -- Protocol frame sizing, in bytes.
  constant frame_size_c    : natural := 30;
  -- Bytes covered by the CRC (header .. sideband).
  constant payload_size_c  : natural := 28;
  constant crc_size_c      : natural := 2;
  constant sideband_size_c : natural := 15;

  -- Field offsets.
  constant header_offset_c     : natural := 0;
  constant second_offset_c     : natural := 1;
  constant nanosecond_offset_c : natural := 7;
  constant sequence_offset_c   : natural := 11;
  constant length_offset_c     : natural := 12;
  constant sideband_offset_c   : natural := 13;
  constant crc_offset_c        : natural := 28;

  -- Header fields.
  constant version_c          : natural := 0;
  constant header_time_valid_c : natural := 4;

  subtype frame_second_t is unsigned(47 downto 0);
  subtype frame_sequence_t is unsigned(7 downto 0);
  subtype frame_sideband_length_t is natural range 0 to sideband_size_c;
  subtype frame_sideband_t is byte_string(0 to sideband_size_c-1);
  subtype frame_bytes_t is byte_string(0 to frame_size_c-1);
  subtype frame_payload_t is byte_string(0 to payload_size_c-1);

  -- Decoded frame contents.
  type frame_t is
  record
    time_valid      : std_ulogic;
    second          : frame_second_t;
    nanosecond      : timestamp_nanosecond_t;
    sequence        : frame_sequence_t;
    sideband_length : frame_sideband_length_t;
    -- Bytes beyond sideband_length are sent as 0.
    sideband        : frame_sideband_t;
  end record;

  constant frame_zero_c : frame_t := (
    time_valid      => '0',
    second          => (others => '0'),
    nanosecond      => (others => '0'),
    sequence        => (others => '0'),
    sideband_length => 0,
    sideband        => (others => (others => '0'))
    );

  -- CRC-16, polynomial 0x15935, init 0xFFFF, reflected input and
  -- output, no final XOR, low byte first. Residue 0x0000 over a
  -- payload with its CRC appended.
  constant crc_params_c : crc_params_t := crc_params(
    poly             => x"15935",
    init             => x"ffff",
    complement_input => false,
    complement_state => false,
    byte_bit_order   => BIT_ORDER_ASCENDING,
    spill_order      => EXP_ORDER_DESCENDING,
    byte_order       => BYTE_ORDER_INCREASING
    );

  -- Serialize the CRC-covered part of a frame (bytes 0 .. 27).
  -- Sideband bytes beyond sideband_length are zeroed.
  function pack_payload(f : frame_t) return frame_payload_t;

  -- Serialize a full frame, CRC included (bytes 0 .. 29).
  function pack(f : frame_t) return frame_bytes_t;

  -- Decode fields from a payload (bytes 0 .. 27 at least; extra
  -- bytes are ignored). Does not check validity.
  function unpack(b : byte_string) return frame_t;

  -- Field-level validity of a payload (bytes 0 .. 27): version,
  -- length and nanosecond range. Does not check the CRC.
  function payload_is_valid(b : byte_string) return boolean;

  -- Full validity of a 30-byte frame: CRC and fields.
  function frame_is_valid(b : byte_string) return boolean;

  -- frame_t <-> timestamp_t mapping. Until 2106, the 48-bit on-wire
  -- second is mapped to/from a 32-bit timestamp_t.second; widen these
  -- two functions when timestamp_second_t grows.
  function frame_timestamp(f : frame_t) return timestamp_t;
  function with_timestamp(f : frame_t; ts : timestamp_t) return frame_t;

end package ntdp;

package body ntdp is

  function pack_payload(f : frame_t) return frame_payload_t
  is
    variable r : frame_payload_t := (others => (others => '0'));
  begin
    r(header_offset_c)(3 downto 0) := std_ulogic_vector(to_unsigned(version_c, 4));
    r(header_offset_c)(header_time_valid_c) := f.time_valid;
    r(second_offset_c to second_offset_c+5) := to_be(f.second);
    r(nanosecond_offset_c to nanosecond_offset_c+3) := to_be(resize(f.nanosecond, 32));
    r(sequence_offset_c) := std_ulogic_vector(f.sequence);
    r(length_offset_c) := std_ulogic_vector(to_unsigned(f.sideband_length, 8));
    for i in 0 to sideband_size_c-1 loop
      if i < f.sideband_length then
        r(sideband_offset_c + i) := f.sideband(i);
      end if;
    end loop;
    return r;
  end function;

  function pack(f : frame_t) return frame_bytes_t
  is
    constant p : frame_payload_t := pack_payload(f);
  begin
    return p & crc_spill(crc_params_c,
                         crc_update(crc_params_c, crc_init(crc_params_c), p));
  end function;

  function unpack(b : byte_string) return frame_t
  is
    alias xb : byte_string(0 to b'length-1) is b;
    variable r : frame_t;
    variable len : natural range 0 to 255;
    variable ns : unsigned(31 downto 0);
  begin
    assert b'length >= payload_size_c
      report "ntdp.unpack: argument too short"
      severity failure;

    r.time_valid := xb(header_offset_c)(header_time_valid_c);
    r.second := from_be(xb(second_offset_c to second_offset_c+5));
    ns := from_be(xb(nanosecond_offset_c to nanosecond_offset_c+3));
    r.nanosecond := ns(r.nanosecond'range);
    r.sequence := unsigned(xb(sequence_offset_c));
    len := to_integer(unsigned(xb(length_offset_c)));
    if len > sideband_size_c then
      r.sideband_length := sideband_size_c;
    else
      r.sideband_length := len;
    end if;
    r.sideband := xb(sideband_offset_c to sideband_offset_c+sideband_size_c-1);
    return r;
  end function;

  function payload_is_valid(b : byte_string) return boolean
  is
    alias xb : byte_string(0 to b'length-1) is b;
    variable ns : unsigned(31 downto 0);
  begin
    if unsigned(xb(header_offset_c)(3 downto 0)) /= version_c then
      return false;
    end if;

    if unsigned(xb(length_offset_c)) > sideband_size_c then
      return false;
    end if;

    ns := from_be(xb(nanosecond_offset_c to nanosecond_offset_c+3));
    if xb(header_offset_c)(header_time_valid_c) = '1'
      and ns >= 1_000_000_000 then
      return false;
    end if;

    return true;
  end function;

  function frame_is_valid(b : byte_string) return boolean
  is
    alias xb : byte_string(0 to b'length-1) is b;
  begin
    assert b'length = frame_size_c
      report "ntdp.frame_is_valid: argument must be 30 bytes"
      severity failure;

    return crc_is_valid(crc_params_c, xb)
      and payload_is_valid(xb(0 to payload_size_c-1));
  end function;

  function frame_timestamp(f : frame_t) return timestamp_t
  is
    variable ts : timestamp_t;
  begin
    ts.second     := f.second(timestamp_second_t'length-1 downto 0);
    ts.nanosecond := f.nanosecond;
    ts.abs_change := '0';
    return ts;
  end function;

  function with_timestamp(f : frame_t; ts : timestamp_t) return frame_t
  is
    variable r : frame_t := f;
  begin
    r.second     := resize(ts.second, frame_second_t'length);
    r.nanosecond := ts.nanosecond;
    return r;
  end function;

end package body;
