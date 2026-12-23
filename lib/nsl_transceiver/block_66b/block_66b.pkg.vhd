library ieee;
use ieee.std_logic_1164.all;

library nsl_transceiver;

-- 64b/66b blocks over transceivers that only carry raw bits.
package block_66b is

  -- Converts between a lane of 8 bytes configured for ENCODING_RAW
  -- (line_*) and one that looks like it was configured for
  -- ENCODING_64B66B (block_*). Data is neither scrambled nor
  -- interpreted beyond the sync header.
  --
  -- Transmit side takes a block in 32 of 33 cycles. When there is
  -- none it sends one of its own, alternating bits with a correct
  -- header, which the other end receives like any other.
  --
  -- Receive side hands over a block in 32 of 33 cycles. It locks
  -- after 64 correct headers in a row, and unlocks after 16 wrong
  -- ones in a window of 64, or when the lane loses its PMA lock.
  component block_66b_lane is
    port(
      tx_clock_i : in std_ulogic;
      tx_reset_n_i : in std_ulogic;
      rx_clock_i : in std_ulogic;
      rx_reset_n_i : in std_ulogic;

      line_tx_o : out nsl_transceiver.lane.tx_master_t;
      line_tx_i : in nsl_transceiver.lane.tx_slave_t;
      line_rx_i : in nsl_transceiver.lane.rx_master_t;
      line_rx_o : out nsl_transceiver.lane.rx_slave_t;

      block_tx_i : in nsl_transceiver.lane.tx_master_t;
      block_tx_o : out nsl_transceiver.lane.tx_slave_t;
      block_rx_o : out nsl_transceiver.lane.rx_master_t;
      block_rx_i : in nsl_transceiver.lane.rx_slave_t
      );
  end component;

end package;
