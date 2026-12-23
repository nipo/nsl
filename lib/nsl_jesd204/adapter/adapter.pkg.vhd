library ieee;
use ieee.std_logic_1164.all;

library nsl_transceiver, nsl_fixed_point, nsl_jesd204;
use nsl_jesd204.jesd204.all;

-- JESD204 links between transceiver lanes and streams of samples.
--
-- Lanes have to be configured with nsl_jesd204.jesd204.lane_configs().
-- Streams are of rx_stream_config() and tx_stream_config().
package adapter is

  type rx_status_t is
  record
    -- Samples flow
    up : std_ulogic;
    -- The transmitter describes the link otherwise than config_c in
    -- the alignment sequence of an 8b/10b link
    mismatch : std_ulogic;
    -- By logical lane. The last two are for one cycle: a word came
    -- with errors, a multiblock got corrected.
    lane_locked : lane_mask_t;
    lane_error : lane_mask_t;
    lane_corrected : lane_mask_t;
  end record;

  -- Receiver.
  --
  -- Every lane works on its own clock. Lanes are aligned in buffers
  -- they are read from on clock_i, which must be at least as fast as
  -- word_rate_khz(). Lanes may be apart by 12 words.
  --
  -- The link is subclass 0: latency changes every time it comes up.
  --
  -- As soon as a lane is lost, all restart. Samples stop, and the
  -- first beat after that is marked as such in the stream.
  component adapter_receiver is
    generic(
      config_c : nsl_jesd204.jesd204.config_t
      );
    port(
      reset_n_i : in std_ulogic;
      clock_i : in std_ulogic;

      lane_clock_i : in std_ulogic_vector(0 to config_c.lane_count-1);
      lane_i : in nsl_transceiver.lane.rx_master_vector(0 to config_c.lane_count-1);
      lane_o : out nsl_transceiver.lane.rx_slave_vector(0 to config_c.lane_count-1);

      -- 8b/10b only, to the transmitter. Synchronous to clock_i.
      sync_n_o : out std_ulogic;

      stream_o : out nsl_fixed_point.stream.master_vector(0 to config_c.stream_count-1);

      status_o : out rx_status_t
      );
  end component;

  -- Transmitter.
  --
  -- All lanes work on clock_i, the word clock of the transceiver. A
  -- beat is taken from all streams at once.
  --
  -- The link cannot wait for samples. When they are late, a beat of
  -- zeros goes instead and underrun_o is set for one cycle.
  component adapter_transmitter is
    generic(
      config_c : nsl_jesd204.jesd204.config_t
      );
    port(
      reset_n_i : in std_ulogic;
      clock_i : in std_ulogic;

      lane_o : out nsl_transceiver.lane.tx_master_vector(0 to config_c.lane_count-1);
      lane_i : in nsl_transceiver.lane.tx_slave_vector(0 to config_c.lane_count-1);

      -- 8b/10b only, from the receiver. Asynchronous.
      sync_n_i : in std_ulogic := '1';

      stream_i : in nsl_fixed_point.stream.master_vector(0 to config_c.stream_count-1);
      stream_o : out nsl_fixed_point.stream.slave_vector(0 to config_c.stream_count-1);

      underrun_o : out std_ulogic
      );
  end component;

  -- Changes the count of symbols per cycle, for many lanes at once.
  --
  -- in_ready_o does not depend on out_ready_i. A steady flow is
  -- sustained both ways.
  component adapter_gearbox is
    generic(
      lane_count_c : positive;
      symbol_width_c : positive;
      -- Symbols per lane
      in_count_c : positive;
      out_count_c : positive
      );
    port(
      reset_n_i : in std_ulogic;
      clock_i : in std_ulogic;

      -- Forgets all symbols
      clear_i : in std_ulogic := '0';

      -- Lane 0 first, then by order in the lane, from the left
      in_data_i : in std_ulogic_vector(0 to lane_count_c*in_count_c*symbol_width_c-1);
      in_valid_i : in std_ulogic;
      in_ready_o : out std_ulogic;

      out_data_o : out std_ulogic_vector(0 to lane_count_c*out_count_c*symbol_width_c-1);
      out_valid_o : out std_ulogic;
      out_ready_i : in std_ulogic;

      -- Taking a word now leaves less than one
      low_o : out std_ulogic
      );
  end component;

end package;
