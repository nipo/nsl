library ieee;
use ieee.std_logic_1164.all;

library nsl_amba, nsl_data, nsl_fixed_point;

-- PCM audio over nsl_fixed_point.stream.
--
-- A beat is a frame: one sample of every channel, all of them at once,
-- and a channel is a lane.  Audio is slow, so a wide beat costs
-- registers rather than throughput -- eight channels of four bytes is
-- half the byte lanes a stream may have, at forty eight thousand beats
-- a second -- and every sink wants a frame at a time anyway.
--
-- A packet is a block of frames, TLAST on the last.  Blocks because
-- that is what IEC 60958 needs -- one bit of channel status per frame
-- per channel, so nothing can be read out of U or C until a whole
-- block of them has arrived, and a packet boundary is what tells a
-- reader where bit zero was.  A transport with no block of its own
-- picks whatever length suits it.
--
-- Beat sideband is two framing bits, telling what a packet boundary
-- cannot say by itself:
--
-- - BLOCK, on the first beat of a packet, when that packet really does
--   open a block of channel status.  A transport with no blocks never
--   sets it, and then U and C mean nothing.
-- - ERROR, on the TLAST beat, telling the packet is not to be trusted.
--
-- Channel sideband is lane sideband.  It goes to TUSER rather than
-- TDATA so that TDATA stays nothing but interleaved samples: a stream
-- written to memory is then a buffer something else can play, rather
-- than one with V, U and C bits scattered through it.
--
-- Samples take the fewest bytes, least significant byte first,
-- channel 0 first, right aligned and sign extended.
--
-- The rate is not here.  It travels beside the stream as an
-- nsl_audio.pcm.rate_t.
package pcm_stream is

  -- Framing bits in beat sideband
  constant user_block_c: natural := 0;
  constant user_error_c: natural := 1;
  constant framing_bits_c: natural := 2;

  -- Fails if the frame does not fit the maximum AXI4-Stream data width,
  -- or framing and sideband the maximum user width
  function config(
    channels: positive;
    format: nsl_fixed_point.fixed_point.q_config_t;
    sideband_bits: natural := 0;
    coding: nsl_fixed_point.serialization.q_coding_t := nsl_fixed_point.serialization.Q_CODING_TWOS_COMPLEMENT;
    id: natural range 0 to nsl_amba.axi4_stream.max_id_width_c := 0;
    dest: natural range 0 to nsl_amba.axi4_stream.max_dest_width_c := 0;
    ready: boolean := true) return nsl_fixed_point.stream.q_stream_config_t;

  -- Whether a configuration is laid out as config() makes it
  function is_pcm(cfg: nsl_fixed_point.stream.q_stream_config_t) return boolean;

  -- Beat opens a packet that is also a block of channel status.  Only
  -- meaningful on a beat opening a packet.
  function is_block(cfg: nsl_fixed_point.stream.q_stream_config_t;
                    m: nsl_amba.axi4_stream.master_t) return boolean;
  -- Packet the beat closes is not to be trusted.  Only meaningful on a
  -- beat closing a packet.
  function is_error(cfg: nsl_fixed_point.stream.q_stream_config_t;
                    m: nsl_amba.axi4_stream.master_t) return boolean;

  -- Beat sideband stating packet framing, see is_block() and is_error()
  function framing(block_start: boolean := false;
                   error: boolean := false) return std_ulogic_vector;

end package;

package body pcm_stream is

  function config(
    channels: positive;
    format: nsl_fixed_point.fixed_point.q_config_t;
    sideband_bits: natural := 0;
    coding: nsl_fixed_point.serialization.q_coding_t := nsl_fixed_point.serialization.Q_CODING_TWOS_COMPLEMENT;
    id: natural range 0 to nsl_amba.axi4_stream.max_id_width_c := 0;
    dest: natural range 0 to nsl_amba.axi4_stream.max_dest_width_c := 0;
    ready: boolean := true) return nsl_fixed_point.stream.q_stream_config_t
  is
  begin
    return nsl_fixed_point.stream.q_stream_config(
      format => format,
      channels => channels,
      serial => nsl_fixed_point.serialization.q_serial(coding => coding),
      user => framing_bits_c,
      lane_user => sideband_bits,
      id => id,
      dest => dest,
      ready => ready,
      last => true);
  end function;

  function is_pcm(cfg: nsl_fixed_point.stream.q_stream_config_t) return boolean
  is
    use nsl_fixed_point.serialization.all;
    use nsl_data.endian.all;
  begin
    return cfg.user = framing_bits_c
      and cfg.samples_per_beat = 1
      and not cfg.is_complex
      and cfg.stream.has_last
      and cfg.serial.bytes = 0
      and cfg.serial.alignment = Q_ALIGN_RIGHT
      and cfg.serial.padding = Q_PAD_EXTEND
      and cfg.serial.endian = ENDIAN_LITTLE;
  end function;

  function is_block(cfg: nsl_fixed_point.stream.q_stream_config_t;
                    m: nsl_amba.axi4_stream.master_t) return boolean
  is
  begin
    return nsl_fixed_point.stream.user(cfg, m)(user_block_c) = '1';
  end function;

  function is_error(cfg: nsl_fixed_point.stream.q_stream_config_t;
                    m: nsl_amba.axi4_stream.master_t) return boolean
  is
  begin
    return nsl_fixed_point.stream.user(cfg, m)(user_error_c) = '1';
  end function;

  function framing(block_start: boolean := false;
                   error: boolean := false) return std_ulogic_vector
  is
    variable ret: std_ulogic_vector(framing_bits_c-1 downto 0) := (others => '0');
  begin
    if block_start then
      ret(user_block_c) := '1';
    end if;
    if error then
      ret(user_error_c) := '1';
    end if;
    return ret;
  end function;

end package body;
