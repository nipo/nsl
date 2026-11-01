library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_data, nsl_time;
use nsl_data.bytestream.all;
use nsl_data.endian.all;
use nsl_time.timestamp.all;

-- pcapng (draft-ietf-opsawg-pcapng) block definitions, and the record
-- fragment stream feeding the ring writer.
--
-- Blocks are emitted little-endian: the section header block written
-- by software declares this byte order.
package pcapng is

  constant pcapng_block_shb_c : natural := 16#0A0D0D0A#;
  constant pcapng_block_idb_c : natural := 16#00000001#;
  constant pcapng_block_epb_c : natural := 16#00000006#;
  -- Custom block, not to be copied by tools rewriting a file.
  constant pcapng_block_custom_nocopy_c : unsigned(31 downto 0) := x"40000BAD";

  -- Enhanced Packet Block fixed part: type, total length, interface
  -- id, timestamp high, timestamp low, captured length, original
  -- length.  Payload follows, then options, then the trailing total
  -- length.
  constant pcapng_epb_header_length_c : natural := 28;
  constant pcapng_trailer_length_c : natural := 4;

  constant pcapng_opt_endofopt_c : natural := 0;
  constant pcapng_opt_epb_flags_c : natural := 2;
  constant pcapng_opt_epb_dropcount_c : natural := 4;

  -- Private Enterprise Number put in Custom Blocks and options.
  -- 18092 is SSJI's.
  constant pcapng_pen_default_c : natural := 18092;

  -- Subtypes of our custom blocks, 32-bit word right after the PEN.
  constant pcapng_custom_padding_c : natural := 0;
  constant pcapng_custom_chunk_index_c : natural := 1;
  constant pcapng_custom_footer_index_c : natural := 2;

  -- Smallest custom padding block: type, length, PEN, subtype,
  -- trailing length.
  constant pcapng_padding_min_length_c : natural := 20;

  -- Record fragment stream.
  --
  -- One AXI4-Stream frame per fragment: a fixed prefix of
  -- pcapng_fragment_header_length_c bytes, network byte order, then
  -- the fragment payload.  Prefix layout:
  --
  --   0..1    track
  --   2       flags: bit 7 first, bit 6 last, bit 5 abort
  --   3       reserved, zero
  --   4..7    drop count
  --   8..11   timestamp, seconds
  --   12..15  timestamp, nanoseconds
  --   16..17  fragment payload length, bytes
  --   18..23  reserved, zero
  --
  -- Drop count and timestamp are meaningful on first fragments only.
  --
  -- Fragment length is the number of payload bytes following the
  -- prefix.  A fragment whose actual payload length differs is
  -- malformed: the consumer discards it and aborts the record open on
  -- its track.  This lets a producer that only detects truncation
  -- after the prefix is gone still keep a short record from being
  -- stored.  The prefix length keeps payload beat-aligned for stream
  -- widths up to 8 bytes.
  -- They describe the record the fragment begins: drop count is the
  -- number of records lost on this track since the previous record.
  --
  -- Fragments of one track arrive in order; fragments of different
  -- tracks interleave at frame granularity.  A record is the
  -- sequence of fragments of a track from a first fragment to a last
  -- fragment, both flags set on a single-fragment record.
  --
  -- An abort fragment has no payload, only the abort flag, and
  -- discards the record open on its track.  Its length field is zero.
  constant pcapng_fragment_header_length_c : natural := 24;
  subtype pcapng_fragment_header_bytes_t is byte_string(0 to pcapng_fragment_header_length_c-1);

  subtype pcapng_track_t is unsigned(15 downto 0);

  type pcapng_fragment_header_t is
  record
    track: pcapng_track_t;
    first: boolean;
    last: boolean;
    abort: boolean;
    drop_count: unsigned(31 downto 0);
    timestamp: timestamp_t;
    length: unsigned(15 downto 0);
  end record;

  constant pcapng_fragment_header_null_c : pcapng_fragment_header_t := (
    track => (others => '0'),
    first => false,
    last => false,
    abort => false,
    drop_count => (others => '0'),
    timestamp => timestamp_zero_c,
    length => (others => '0')
    );

  function to_bytes(h: pcapng_fragment_header_t) return pcapng_fragment_header_bytes_t;
  function pcapng_fragment_header_from_bytes(data: byte_string) return pcapng_fragment_header_t;

end package;

package body pcapng is

  constant flag_first_c : natural := 7;
  constant flag_last_c : natural := 6;
  constant flag_abort_c : natural := 5;

  function to_bytes(h: pcapng_fragment_header_t) return pcapng_fragment_header_bytes_t
  is
    variable ret: pcapng_fragment_header_bytes_t := (others => x"00");
  begin
    ret(0 to 1) := to_be(h.track);
    if h.first then
      ret(2)(flag_first_c) := '1';
    end if;
    if h.last then
      ret(2)(flag_last_c) := '1';
    end if;
    if h.abort then
      ret(2)(flag_abort_c) := '1';
    end if;
    ret(4 to 7) := to_be(h.drop_count);
    ret(8 to 11) := to_be(h.timestamp.second);
    ret(12 to 15) := to_be(resize(h.timestamp.nanosecond, 32));
    ret(16 to 17) := to_be(h.length);
    return ret;
  end function;

  function pcapng_fragment_header_from_bytes(data: byte_string) return pcapng_fragment_header_t
  is
    alias xd: byte_string(0 to pcapng_fragment_header_length_c-1) is data;
    variable ret: pcapng_fragment_header_t := pcapng_fragment_header_null_c;
  begin
    assert data'length = pcapng_fragment_header_length_c
      report "Bad fragment header length"
      severity failure;

    ret.track := from_be(xd(0 to 1));
    ret.first := xd(2)(flag_first_c) = '1';
    ret.last := xd(2)(flag_last_c) = '1';
    ret.abort := xd(2)(flag_abort_c) = '1';
    ret.drop_count := from_be(xd(4 to 7));
    ret.timestamp.second := from_be(xd(8 to 11));
    ret.timestamp.nanosecond := resize(from_be(xd(12 to 15)), 30);
    ret.length := from_be(xd(16 to 17));
    return ret;
  end function;

end package body;
