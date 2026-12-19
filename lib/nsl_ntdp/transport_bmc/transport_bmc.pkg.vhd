library ieee;
use ieee.std_logic_1164.all;

library nsl_data, work;
use nsl_data.bytestream.byte;
use work.ntdp.all;

-- NTDP BMC transport: biphase-mark coding on a single-ended line.
--
-- A transport frame is 32 byte slots (256 bit cells, 512 UI):
--
--   | SOF | 30 protocol bytes | TICK |
--
-- Transport frames are sent back-to-back, so the tick edge (UI 0 of
-- the TICK marker) is strictly periodic. See index.rst.
package transport_bmc is

  -- Slots in a transport frame.
  constant slot_count_c : natural := frame_size_c + 2;
  -- UI per slot (8 bit cells of 2 UI).
  constant slot_ui_c    : natural := 16;
  -- UI per transport frame.
  constant frame_ui_c   : natural := slot_count_c * slot_ui_c;
  -- UI from the SOF edge to the tick edge of the same frame.
  constant sof_to_tick_ui_c : natural := (slot_count_c - 1) * slot_ui_c;

  -- Markers in the transition domain ('1' = line toggles at the start
  -- of the UI), index 0 first on the wire.
  subtype marker_t is std_ulogic_vector(0 to slot_ui_c-1);
  subtype preamble_t is std_ulogic_vector(0 to 7);
  constant sof_preamble_c  : preamble_t := "10011100";
  constant tick_preamble_c : preamble_t := "10010011";
  constant marker_pad_c    : preamble_t := "10101010";
  constant sof_marker_c    : marker_t := sof_preamble_c & marker_pad_c;
  constant tick_marker_c   : marker_t := tick_preamble_c & marker_pad_c;


  -- BMC-encodes a byte, LSB first, in the transition domain.
  function bmc_encode(b : byte) return marker_t;

  -- Line transmitter.
  --
  -- Emits one UI per ui_tick_i, back-to-back transport frames from
  -- reset. Protocol bytes are taken from byte_i/valid_i at UI 0 of
  -- each data slot (ready_o pulses when one is consumed). If no byte
  -- is available, 0x00 is sent instead and underflow_o pulses; the
  -- frame is then rejected by receivers, but the tick stays periodic.
  --
  -- sof_o and tick_o pulse in the cycle data_o shows the SOF and tick
  -- edges respectively. Upstream should start a frame on sof_o: the
  -- first protocol byte is needed one slot later.
  component ntdp_bmc_tx is
    port(
      clock_i   : in std_ulogic;
      reset_n_i : in std_ulogic;

      ui_tick_i : in std_ulogic;

      byte_i  : in byte;
      valid_i : in std_ulogic;
      ready_o : out std_ulogic;

      sof_o       : out std_ulogic;
      tick_o      : out std_ulogic;
      underflow_o : out std_ulogic;

      data_o : out std_ulogic
      );
  end component;

  -- Line receiver.
  --
  -- Oversamples data_i with clock_i, samples each UI at the nominal
  -- rate realigned on every line edge, finds markers and deserializes
  -- protocol bytes. clock_i_hz_c must be at least 12 * bit_rate_c. There is no phase or
  -- polarity search: markers set bit-cell alignment and BMC is
  -- polarity-agnostic.
  --
  -- byte_o/valid_o carry the 30 protocol bytes of each frame, with
  -- first_o on byte 0. A BMC violation inside a frame aborts it
  -- (error_o pulses, remaining bytes are not output).
  --
  -- tick_o pulses once per TICK marker, only where a tick is
  -- expected: in the slot right after a complete frame (even a
  -- corrupted one), or one transport frame after the previous tick. False matches during
  -- acquisition are not reported.
  --
  -- tick_o lags the tick edge on the line by 7 UI (the TICK preamble
  -- can only be recognized at its end; its last UI starts with an
  -- edge) plus ceil(clock_i_hz_c / (2 * bit_rate_c)) + 4 clock_i
  -- cycles (input synchronizer, edge detection, delay and output
  -- registers), plus up to one clock_i cycle as edge detection is
  -- quantized to clock_i.
  --
  -- synced_o tells line edges keep coming at most 4 UI apart.
  component ntdp_bmc_rx is
    generic(
      clock_i_hz_c : natural;
      bit_rate_c   : natural
      );
    port(
      clock_i   : in std_ulogic;
      reset_n_i : in std_ulogic;

      data_i : in std_ulogic;

      synced_o : out std_ulogic;

      byte_o  : out byte;
      first_o : out std_ulogic;
      valid_o : out std_ulogic;
      error_o : out std_ulogic;

      tick_o : out std_ulogic
      );
  end component;

end package;

package body transport_bmc is

  function bmc_encode(b : byte) return marker_t
  is
    variable r : marker_t;
  begin
    for i in 0 to 7 loop
      r(2*i) := '1';
      r(2*i+1) := b(i);
    end loop;
    return r;
  end function;

end package body;
