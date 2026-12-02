library ieee;
use ieee.std_logic_1164.all;

library nsl_data, work;
use nsl_data.bytestream.byte;
use work.ntdp.all;

-- NTDP protocol layer: frame <-> byte stream.
--
-- The byte stream carries the 30 protocol bytes of each frame
-- (header .. CRC). Frame delimitation on the line (SOF / TICK
-- markers) is the transport's business.
package framer is

  -- Serializes a frame to its 30 bytes, CRC computed on the fly.
  --
  -- A frame is captured when valid_i and ready_o are both asserted.
  -- Bytes are then presented on byte_o/valid_o and consumed when
  -- ready_i is asserted, with last_o on the CRC high byte. ready_o is
  -- asserted only while no frame is being serialized.
  component ntdp_framer is
    port(
      clock_i   : in std_ulogic;
      reset_n_i : in std_ulogic;

      frame_i : in frame_t;
      valid_i : in std_ulogic;
      ready_o : out std_ulogic;

      byte_o  : out byte;
      last_o  : out std_ulogic;
      valid_o : out std_ulogic;
      ready_i : in std_ulogic
      );
  end component;

  -- Deserializes and checks a frame from its 30 bytes.
  --
  -- Bytes are pushed with valid_i; first_i flags byte 0 of a frame
  -- and (re)starts reception, discarding any partial frame. Bytes
  -- received outside a frame (no first_i yet, or beyond byte 29) are
  -- ignored.
  --
  -- One cycle after byte 29, either valid_o (CRC and fields good,
  -- frame_o updated) or error_o pulses for one cycle. frame_o holds
  -- the last valid frame otherwise.
  component ntdp_unframer is
    port(
      clock_i   : in std_ulogic;
      reset_n_i : in std_ulogic;

      byte_i  : in byte;
      first_i : in std_ulogic;
      valid_i : in std_ulogic;

      frame_o : out frame_t;
      valid_o : out std_ulogic;
      error_o : out std_ulogic
      );
  end component;

end package;
