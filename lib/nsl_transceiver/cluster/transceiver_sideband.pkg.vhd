library ieee;
use ieee.std_logic_1164.all;

-- Run time sideband of a lane that carries a PHY Interface (PIPE)
-- protocol: USB 3, and what PCI Express or SATA would need. Past the
-- data, such a protocol controls the electrical idle, the power
-- state, the receiver detection and the loopback of its transceiver
-- cycle by cycle, and reads its squelch and its elastic buffer.
--
-- The GTX and GTH channels of Xilinx have the same ports for it, with
-- the same encodings (UG476, UG576), so one layout can serve the
-- backends of both and one protocol adapter drive either; the GTHE4
-- backend uses it. A lane has this sideband when its configuration
-- says so (lane.config_t.pipe_sideband).
--
-- The vectors of lane.pkg carry it: tx_master_t.control, synchronous
-- to the transmit clock of the lane, and rx_master_t.status,
-- synchronous to its receive clock. An all zero control vector is a
-- plain link. Both directions must run on the transmit clock: the
-- controls of the receiver are taken on it.
package transceiver_sideband is

  -- Bits of tx_master_t.control --------------------------------------

  -- TXELECIDLE: both lines at the common mode.
  constant sideband_tx_elec_idle_c : natural := 0;
  -- TXDETECTRX: starts a receiver detection in power state P1. The
  -- lane configuration has to ask for it (receiver_detect).
  constant sideband_tx_detect_rx_c : natural := 1;
  -- TXPD and RXPD together, 2 bits: P0 is 00, P1 is 10.
  constant sideband_power_down_lsb_c : natural := 2;
  -- Inverts the received data.
  constant sideband_rx_polarity_c : natural := 4;
  -- LOOPBACK, 3 bits. 000 leaves it to the lane configuration.
  constant sideband_loopback_lsb_c : natural := 5;
  -- TX8B10BBYPASS, bit i for byte i of a 4-byte lane. A bypassed byte
  -- is sent as the code group {aux bit 1, aux bit 2, data byte}, bits
  -- 9 to 0, and its aux bit 0 must be low.
  constant sideband_tx_bypass_lsb_c : natural := 8;
  -- TXPOSTCURSOR from the next field instead of the lane
  -- configuration.
  constant sideband_tx_postcursor_override_c : natural := 12;
  -- TXPOSTCURSOR, 5 bits.
  constant sideband_tx_postcursor_lsb_c : natural := 13;
  -- RXBUFRESET: empties the elastic buffer of the receiver.
  constant sideband_rx_buf_reset_c : natural := 18;
  -- Resets the receiver, its clock recovery and equalizer included.
  -- The transmitter and the clocks of the lane keep running.
  constant sideband_rx_reset_c : natural := 19;
  -- Removes the termination of the receiver: the common mode of the
  -- line floats, and a receiver detection of the far end finds
  -- nobody.
  constant sideband_rx_termination_off_c : natural := 20;
  -- RXCDRHOLD: the clock recovery keeps its state instead of following
  -- the line. For the time the line carries no data.
  constant sideband_rx_cdr_hold_c : natural := 21;

  -- Bits of rx_master_t.status ---------------------------------------

  -- PHYSTATUS: end of a receiver detection, along with RXSTATUS.
  constant sideband_phy_status_c : natural := 0;
  -- RXSTATUS, 3 bits.
  constant sideband_rx_status_lsb_c : natural := 1;
  constant sideband_rx_valid_c : natural := 4;
  -- RXBUFSTATUS, 3 bits: 101 underflow, 110 overflow.
  constant sideband_rx_buf_status_lsb_c : natural := 5;
  -- RXCLKCORCNT, 2 bits: 00 nothing done, 11 a clock correction
  -- sequence added, 01 or 10 one or two removed.
  constant sideband_clk_cor_cnt_lsb_c : natural := 8;
  constant sideband_rx_reset_done_c : natural := 10;

  -- Bits of tx_slave_t.status ----------------------------------------
  -- Synchronous to the transmit clock.

  -- The transmitter, the receiver are out of their reset sequence.
  constant sideband_tx_done_c : natural := 0;
  constant sideband_rx_done_c : natural := 1;

end package transceiver_sideband;
