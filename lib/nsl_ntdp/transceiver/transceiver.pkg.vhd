library ieee;
use ieee.std_logic_1164.all;

library nsl_time, work;
use nsl_time.timestamp.all;
use work.ntdp.all;

-- NTDP transceivers: protocol layer on top of the BMC transport.
package transceiver is

  -- Sender.
  --
  -- Emits back-to-back frames at bit_rate_c. clock_i_hz_c must be a
  -- multiple of 2 * bit_rate_c (one UI is an integer number of
  -- clock_i cycles).
  --
  -- timestamp_i is the sender's running time, maintained outside
  -- (e.g. nsl_time.clock.clock_adjustable), assumed to advance with
  -- clock_i. At each frame start, it is sampled and the fixed SOF to
  -- tick duration is added, so the frame carries the time of its
  -- tick edge on data_o.
  --
  -- time_valid_i, sideband_i and sideband_length_i are sampled at the
  -- same time; sideband_ready_o pulses then. Sideband bytes beyond
  -- sideband_length_i are not sent.
  --
  -- tick_o pulses in the cycle data_o shows the tick edge.
  component ntdp_tx is
    generic(
      clock_i_hz_c : natural;
      bit_rate_c   : natural
      );
    port(
      clock_i   : in std_ulogic;
      reset_n_i : in std_ulogic;

      timestamp_i  : in timestamp_t;
      time_valid_i : in std_ulogic := '1';

      sideband_i        : in frame_sideband_t := (others => (others => '0'));
      sideband_length_i : in frame_sideband_length_t := 0;
      sideband_ready_o  : out std_ulogic;

      tick_o : out std_ulogic;
      data_o : out std_ulogic
      );
  end component;

  -- Receiver.
  --
  -- tick_o pulses once per received tick. In the same cycle:
  -- - frame_valid_o tells whether a valid frame preceded this tick;
  --   if so, frame_o holds it (sequence, sideband, time_valid),
  -- - timestamp_o is the frame time, i.e. the time of the tick edge
  --   at the sender output. Only meaningful when frame_valid_o and
  --   frame_o.time_valid are set. Its abs_change is set when the
  --   previous tick was not timed.
  --
  -- tick_o lags the tick edge on data_i by a fixed latency (see
  -- transport_bmc.ntdp_bmc_rx) plus one cycle. That latency and the
  -- link propagation delay are not compensated here.
  --
  -- synced_o is set while ticks are timed. It drops on an untimed
  -- tick, or when no tick came for two transport frames (line lost).
  component ntdp_rx is
    generic(
      clock_i_hz_c : natural;
      bit_rate_c   : natural
      );
    port(
      clock_i   : in std_ulogic;
      reset_n_i : in std_ulogic;

      data_i : in std_ulogic;

      tick_o        : out std_ulogic;
      frame_valid_o : out std_ulogic;
      frame_o       : out frame_t;
      timestamp_o   : out timestamp_t;
      synced_o      : out std_ulogic;

      -- Frame-level diagnostics, one pulse per event.
      frame_error_o : out std_ulogic
      );
  end component;

end package;
