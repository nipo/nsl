library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_data, nsl_inet, nsl_time;
use nsl_data.bytestream.all;
use nsl_data.endian.all;
use nsl_inet.mac.all;
use nsl_time.timestamp.all;

-- IEEE 1722 (AVTP) framing for record streams.
--
-- Each frame carries one AVTPDU, which carries one fragment of one
-- record.  The header is the 1722 common stream header with the
-- experimental stream format subtype, followed by a 4-byte
-- extension.  Format-specific fields are defined here, network byte
-- order:
--
--   0       subtype = EF_STREAM
--   1       sv (7) = 1, version (6..4) = 0, mr (3) = 0,
--           reserved (2..1), tv (0)
--   2       frame sequence, bits 7..0
--   3       reserved (7..1), tu (0) = 0
--   4..11   stream id
--   12..15  timestamp nanoseconds, if tv
--   16..19  timestamp seconds, if tv
--   20..21  stream_data_length: payload bytes
--   22      first (7), last (6), reserved (5..0)
--   23      frame sequence, bits 15..8
--   24..27  record sequence
--   28..    payload
--
-- A record is one or more fragments, first flag on the first one,
-- last flag on the last one, both on a single-fragment record.  A
-- zero-length record is one fragment with both flags and no payload.
-- All fragments of a record carry the same record sequence, which
-- increments by one per record.  Frame sequence increments by one per
-- frame of a stream.  tv is set on first fragments only, timestamp
-- is the record timestamp; fields are zero otherwise.
package avtp is

  constant avtp_ethertype_c : natural := 16#22F0#;

  -- Experimental format stream (EF_STREAM).
  constant avtp_subtype_ef_stream_c : natural := 16#7F#;

  constant avtp_ef_header_length_c : natural := 28;
  subtype avtp_ef_header_bytes_t is byte_string(0 to avtp_ef_header_length_c-1);

  -- Talker MAC address, then a 16-bit unique id, big endian.
  subtype avtp_stream_id_t is byte_string(0 to 7);
  type avtp_stream_id_vector is array(integer range <>) of avtp_stream_id_t;

  function avtp_stream_id(mac: mac48_t; unique_id: natural) return avtp_stream_id_t;

  type avtp_ef_header_t is
  record
    -- Subtype, sv and version as received; valid() checks them.
    subtype_byte: byte;
    sv_version: std_ulogic_vector(3 downto 0);
    tv: boolean;
    frame_sequence: unsigned(15 downto 0);
    stream_id: avtp_stream_id_t;
    timestamp: timestamp_t;
    length: unsigned(15 downto 0);
    first: boolean;
    last: boolean;
    record_sequence: unsigned(31 downto 0);
  end record;

  constant avtp_ef_header_null_c : avtp_ef_header_t := (
    subtype_byte => to_byte(avtp_subtype_ef_stream_c),
    sv_version => "1000",
    tv => false,
    frame_sequence => (others => '0'),
    stream_id => (others => x"00"),
    timestamp => timestamp_zero_c,
    length => (others => '0'),
    first => false,
    last => false,
    record_sequence => (others => '0')
    );

  -- Serializes a header.  Subtype, sv and version are always the
  -- EF_STREAM ones, whatever the record holds; timestamp is zeroed
  -- when tv is false.
  function to_bytes(h: avtp_ef_header_t) return avtp_ef_header_bytes_t;
  function avtp_ef_header_from_bytes(data: byte_string) return avtp_ef_header_t;

  -- Whether a received header has the EF_STREAM subtype, sv set and
  -- version 0.
  function is_valid(h: avtp_ef_header_t) return boolean;

end package;

package body avtp is

  function avtp_stream_id(mac: mac48_t; unique_id: natural) return avtp_stream_id_t
  is
  begin
    return mac & to_be(to_unsigned(unique_id, 16));
  end function;

  function to_bytes(h: avtp_ef_header_t) return avtp_ef_header_bytes_t
  is
    variable ret: avtp_ef_header_bytes_t := (others => x"00");
  begin
    ret(0) := to_byte(avtp_subtype_ef_stream_c);
    ret(1)(7 downto 4) := "1000";
    if h.tv then
      ret(1)(0) := '1';
      ret(12 to 15) := to_be(resize(h.timestamp.nanosecond, 32));
      ret(16 to 19) := to_be(h.timestamp.second);
    end if;
    ret(2) := byte(h.frame_sequence(7 downto 0));
    ret(4 to 11) := h.stream_id;
    ret(20 to 21) := to_be(h.length);
    if h.first then
      ret(22)(7) := '1';
    end if;
    if h.last then
      ret(22)(6) := '1';
    end if;
    ret(23) := byte(h.frame_sequence(15 downto 8));
    ret(24 to 27) := to_be(h.record_sequence);
    return ret;
  end function;

  function avtp_ef_header_from_bytes(data: byte_string) return avtp_ef_header_t
  is
    alias xd: byte_string(0 to avtp_ef_header_length_c-1) is data;
    variable ret: avtp_ef_header_t := avtp_ef_header_null_c;
  begin
    assert data'length = avtp_ef_header_length_c
      report "Bad AVTP EF header length"
      severity failure;

    ret.subtype_byte := xd(0);
    ret.sv_version := std_ulogic_vector(xd(1)(7 downto 4));
    ret.tv := xd(1)(0) = '1';
    ret.frame_sequence := unsigned(xd(23)) & unsigned(xd(2));
    ret.stream_id := xd(4 to 11);
    ret.timestamp.nanosecond := resize(from_be(xd(12 to 15)), 30);
    ret.timestamp.second := from_be(xd(16 to 19));
    ret.length := from_be(xd(20 to 21));
    ret.first := xd(22)(7) = '1';
    ret.last := xd(22)(6) = '1';
    ret.record_sequence := from_be(xd(24 to 27));
    return ret;
  end function;

  function is_valid(h: avtp_ef_header_t) return boolean
  is
  begin
    return h.subtype_byte = to_byte(avtp_subtype_ef_stream_c)
      and h.sv_version = "1000";
  end function;

end package body;
