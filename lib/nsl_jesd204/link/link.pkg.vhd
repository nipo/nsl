library ieee;
use ieee.std_logic_1164.all;

library nsl_data, nsl_transceiver, nsl_jesd204;
use nsl_data.bytestream.all;

-- Link layer of one JESD204 lane.
--
-- Between these blocks and the transport layer, a lane is a sequence
-- of words of config_c.lane_octet_count clear octets. Words start at
-- frame boundaries: a multiframe is a whole number of words.
package link is

  constant max_lane_octet_count_c : natural := 8;

  type rx_word_t is
  record
    -- First octet received at index 0
    data : byte_string(0 to max_lane_octet_count_c-1);
    -- Octets that may be wrong
    error : std_ulogic_vector(0 to max_lane_octet_count_c-1);
    -- Lanes are aligned on this word. 8b/10b: first word after the
    -- alignment sequence. 64b/66b: first word of every extended
    -- multiblock.
    start : std_ulogic;
    valid : std_ulogic;
  end record;

  type rx_word_vector is array (natural range <>) of rx_word_t;

  type rx_status_t is
  record
    -- Code groups or multiblocks are framed
    locked : std_ulogic;
    -- 8b/10b: the transmitter described another link than config_c in
    -- its alignment sequence. Data still flows.
    mismatch : std_ulogic;
    -- For one cycle: a multiblock got corrected
    corrected : std_ulogic;
  end record;

  -- Both receivers work on the lane clock. While enable_i is low they
  -- forget about the link and emit nothing.
  --
  -- The 8b/10b receiver is locked once it saw 4 /K/ in a row. It
  -- unlocks on code errors or alignment characters where none
  -- belongs, which is a request for the transmitter to synchronize
  -- again.
  component lane_receiver_8b10b is
    generic(
      config_c : nsl_jesd204.jesd204.config_t
      );
    port(
      clock_i : in std_ulogic;
      reset_n_i : in std_ulogic;

      enable_i : in std_ulogic;

      lane_i : in nsl_transceiver.lane.rx_master_t;
      lane_o : out nsl_transceiver.lane.rx_slave_t;

      word_o : out rx_word_t;
      status_o : out rx_status_t
      );
  end component;

  -- Parity of a multiblock comes with the next one. The receiver
  -- delays data by as much as it takes to have octets flagged, or
  -- corrected, exactly: 64 blocks with a CRC, 101 with FEC.
  --
  -- FEC corrects one burst of 9 bits at most per multiblock. Most of
  -- what is beyond gets flagged, but some of it, below one percent,
  -- looks like another burst and gets wrongly corrected.
  component lane_receiver_64b66b is
    generic(
      config_c : nsl_jesd204.jesd204.config_t
      );
    port(
      clock_i : in std_ulogic;
      reset_n_i : in std_ulogic;

      enable_i : in std_ulogic;

      lane_i : in nsl_transceiver.lane.rx_master_t;
      lane_o : out nsl_transceiver.lane.rx_slave_t;

      word_o : out rx_word_t;
      status_o : out rx_status_t
      );
  end component;

  -- Transmitters take the word on data_i in cycles take_o is high.
  -- The first one taken is the start of a frame, and all lanes of a
  -- link take words in the same cycles provided their transceiver
  -- lanes are ready in the same cycles.
  --
  -- lane_c is the logical lane.
  component lane_transmitter_8b10b is
    generic(
      config_c : nsl_jesd204.jesd204.config_t;
      lane_c : natural
      );
    port(
      clock_i : in std_ulogic;
      reset_n_i : in std_ulogic;

      -- Receiver asks for /K/ when low, synchronous to clock_i
      sync_n_i : in std_ulogic;

      data_i : in byte_string(0 to config_c.lane_octet_count-1);
      take_o : out std_ulogic;

      lane_o : out nsl_transceiver.lane.tx_master_t;
      lane_i : in nsl_transceiver.lane.tx_slave_t
      );
  end component;

  component lane_transmitter_64b66b is
    generic(
      config_c : nsl_jesd204.jesd204.config_t;
      lane_c : natural
      );
    port(
      clock_i : in std_ulogic;
      reset_n_i : in std_ulogic;

      data_i : in byte_string(0 to config_c.lane_octet_count-1);
      take_o : out std_ulogic;

      lane_o : out nsl_transceiver.lane.tx_master_t;
      lane_i : in nsl_transceiver.lane.tx_slave_t
      );
  end component;

end package link;
