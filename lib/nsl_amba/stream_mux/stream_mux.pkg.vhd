library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_data;
use nsl_data.bytestream.all;
use nsl_data.uuid.all;

-- Channel multiplexer: several independent, flow-controlled frame
-- streams over one frame link. The wire format is specified in
-- stream_mux.md, next to this file.
--
-- The link is a byte stream with last, one link frame per mux frame.
-- A channel is a byte stream with one user bit and last: the packed
-- side of nsl_amba/stream_meta/serialization.md. The user bit crosses
-- the link as the user-on-first chunk prefix.
package stream_mux is

  -- Link streams, both directions: one byte per beat, with last.
  constant link_config_c : nsl_amba.axi4_stream.config_t
    := nsl_amba.axi4_stream.config(bytes => 1, last => true);

  -- Channel streams, both directions: one byte per beat, one user bit,
  -- with last. A stream_apb bridge binds to channel 0 with its user
  -- left at 0.
  constant channel_config_c : nsl_amba.axi4_stream.config_t
    := nsl_amba.axi4_stream.config(bytes => 1, user => 1, last => true);

  -- Type of the identify object.
  constant STREAM_MUX_UUID_C : uuid_t
    := uuid("c3106657-57e8-4de0-a3dd-afff8d91040f");

  -- Headers. Data is 0b0Lcccccc, credit 0b10cccccc.
  constant STREAM_MUX_USER_FIRST_C : byte := x"e0";
  constant STREAM_MUX_SYNC_C : byte := x"fe";
  constant STREAM_MUX_IDENTIFY_C : byte := x"ff";

  constant STREAM_MUX_MAX_CHANNELS_C : natural := 64;

  -- The identify reply, as a whole link frame: the 0xff tag, the
  -- identify object, then a 0x00 status byte.
  --
  --   [ type, h2d-channels, d2h-channels, max-payload ]
  function stream_mux_identify(
    h2d_channel_count : natural;
    d2h_channel_count : natural;
    max_payload : natural) return byte_string;

  -- Device end of the mux.
  --
  -- Answers identify and sync, chunks every device-to-host channel to
  -- at most max_payload_c bytes, serves channel 0 first and the other
  -- channels round-robin, and runs the credit counters of both
  -- directions.
  --
  -- Each host-to-device channel has a receive buffer of h2d_depth_c
  -- bytes; the credit it grants is what that buffer can take. Credit is
  -- refreshed when it has moved enough for the host never to be
  -- starved of a full chunk, and, when refresh_cycles_c is not zero,
  -- for every channel after that many cycles of an idle link, which
  -- is what recovers from a lost credit frame on a lossy link.
  --
  -- Each device-to-host channel stages chunks in a buffer of
  -- d2h_depth_c bytes, which must hold at least one full chunk.
  --
  -- The device sends nothing but identify replies until the first
  -- sync, and data on a device-to-host channel only once the host has
  -- granted credit for it.
  --
  -- A host overrunning the credit it was granted is backpressured
  -- rather than dropped: the link stalls until the channel drains.
  component axi4_stream_mux_device is
    generic (
      h2d_channel_count_c : integer range 1 to STREAM_MUX_MAX_CHANNELS_C;
      d2h_channel_count_c : integer range 1 to STREAM_MUX_MAX_CHANNELS_C;
      max_payload_c : integer range 1 to 4096 := 64;
      h2d_depth_c : integer range 4 to 65536 := 128;
      d2h_depth_c : integer range 4 to 65536 := 128;
      refresh_cycles_c : natural := 0
      );
    port (
      clock_i : in std_ulogic;
      reset_n_i : in std_ulogic;

      -- Link, host to device, link_config_c
      rx_i : in nsl_amba.axi4_stream.master_t;
      rx_o : out nsl_amba.axi4_stream.slave_t;
      -- Link, device to host, link_config_c
      tx_o : out nsl_amba.axi4_stream.master_t;
      tx_i : in nsl_amba.axi4_stream.slave_t;

      -- Host-to-device channels, channel_config_c
      h2d_o : out nsl_amba.axi4_stream.master_vector(0 to h2d_channel_count_c-1);
      h2d_i : in nsl_amba.axi4_stream.slave_vector(0 to h2d_channel_count_c-1);
      -- Device-to-host channels, channel_config_c
      d2h_i : in nsl_amba.axi4_stream.master_vector(0 to d2h_channel_count_c-1);
      d2h_o : out nsl_amba.axi4_stream.slave_vector(0 to d2h_channel_count_c-1)
      );
  end component;

  -- Chunk framing alone (stream_mux.md, section 7): one channel stream
  -- on a link of its own. The framer cuts the channel into data frames
  -- of channel 0, of at most max_payload_c bytes, prefixed with
  -- user-on-first where their first byte has user set, staging chunks
  -- in a buffer of depth_c bytes that must hold one. The deframer takes
  -- them back, dropping any other frame.
  component axi4_stream_mux_framer is
    generic (
      max_payload_c : integer range 1 to 4096 := 64;
      depth_c : integer range 4 to 65536 := 128
      );
    port (
      clock_i : in std_ulogic;
      reset_n_i : in std_ulogic;

      -- channel_config_c
      in_i : in nsl_amba.axi4_stream.master_t;
      in_o : out nsl_amba.axi4_stream.slave_t;

      -- link_config_c
      out_o : out nsl_amba.axi4_stream.master_t;
      out_i : in nsl_amba.axi4_stream.slave_t
      );
  end component;

  component axi4_stream_mux_deframer is
    port (
      clock_i : in std_ulogic;
      reset_n_i : in std_ulogic;

      -- link_config_c
      in_i : in nsl_amba.axi4_stream.master_t;
      in_o : out nsl_amba.axi4_stream.slave_t;

      -- channel_config_c
      out_o : out nsl_amba.axi4_stream.master_t;
      out_i : in nsl_amba.axi4_stream.slave_t
      );
  end component;

  -- Internal to axi4_stream_mux_device and axi4_stream_mux_framer:
  -- cuts one channel stream into chunks of at most max_payload_c bytes,
  -- ending one at last, at max_payload_c and before every byte with
  -- user set. Chunk bytes go
  -- out on data (bytes only), and one descriptor per chunk on desc
  -- once the chunk is complete: two bytes of length minus one, little
  -- endian, user bit 0 for last, user bit 1 for user-on-first.
  constant chunk_data_config_c : nsl_amba.axi4_stream.config_t
    := nsl_amba.axi4_stream.config(bytes => 1);
  constant chunk_desc_config_c : nsl_amba.axi4_stream.config_t
    := nsl_amba.axi4_stream.config(bytes => 2, user => 2);

  component axi4_stream_mux_chunker is
    generic (
      max_payload_c : integer range 1 to 4096;
      depth_c : integer range 4 to 65536
      );
    port (
      clock_i : in std_ulogic;
      reset_n_i : in std_ulogic;

      in_i : in nsl_amba.axi4_stream.master_t;
      in_o : out nsl_amba.axi4_stream.slave_t;

      data_o : out nsl_amba.axi4_stream.master_t;
      data_i : in nsl_amba.axi4_stream.slave_t;

      desc_o : out nsl_amba.axi4_stream.master_t;
      desc_i : in nsl_amba.axi4_stream.slave_t
      );
  end component;

end package;

package body stream_mux is

  function stream_mux_identify(
    h2d_channel_count : natural;
    d2h_channel_count : natural;
    max_payload : natural) return byte_string
  is
    use nsl_data.cbor.all;
  begin
    return STREAM_MUX_IDENTIFY_C
      & cbor_array(
        cbor_tagged(37, cbor_bstr(STREAM_MUX_UUID_C)),
        cbor_positive(h2d_channel_count),
        cbor_positive(d2h_channel_count),
        cbor_positive(max_payload))
      & x"00";
  end function;

end package body;
