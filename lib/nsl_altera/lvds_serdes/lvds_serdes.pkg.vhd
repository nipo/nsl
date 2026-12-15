library ieee;
use ieee.std_logic_1164.all;

library nsl_io;

-- LVDS SERDES of Agilex 5 HSIO banks.
--
-- An HSIO byte has twelve pins, six differential pairs.  Each pair of
-- a byte may serialize or deserialize by a factor of 4 (J=4), the
-- only factor transmitters support.  A byte is clocked by an IOPLL of
-- its bank running at the bit rate, which also generates the core
-- clock, a quarter of the bit rate, all bytes of the interface
-- exchange their words on.
--
-- Receivers run in DPA-FIFO mode: each pair picks the VCO phase that
-- best centers its bits and crosses to the PLL clock through a FIFO,
-- so the far end must be clocked from the same reference
-- (mesochronous).  Word alignment is the user's, through the bitslip
-- control.
package lvds_serdes is

  type lvds_serdes_pair_usage_t is (
    LVDS_SERDES_UNUSED,
    LVDS_SERDES_TX,
    LVDS_SERDES_RX
    );
  type lvds_serdes_pair_usage_vector is array(natural range <>) of lvds_serdes_pair_usage_t;

  -- A parallel word of a pair, element 0 is the first bit on the
  -- wire.
  subtype lvds_serdes_word_t is std_ulogic_vector(0 to 3);
  type lvds_serdes_word_vector is array(natural range <>) of lvds_serdes_word_t;

  -- Periphery clocks from the PLL to the bytes it clocks.  These run
  -- on dedicated routing, they may only be connected from a
  -- lvds_serdes_pll to bytes of the same bank.
  type lvds_serdes_clocks_t is record
    phy : std_ulogic;
    sync : std_ulogic;
    vco_periph : std_ulogic;
    vco : std_ulogic_vector(7 downto 0);
    lock : std_ulogic;
  end record;

  -- IOPLL in LVDS mode and the clock generator of the core clock.
  --
  -- The VCO runs at the bit rate, which must be an integer multiple
  -- of the reference.  The core clock runs at a quarter of the bit
  -- rate.  When fabric_divisor_c is not 0, fabric_clock_o runs at the
  -- bit rate divided by it, frequency-locked to the core clock but
  -- with no defined phase relationship to it.  locked_o is
  -- asynchronous, it rises once both the PLL and the core clock phase
  -- alignment are locked.
  component lvds_serdes_pll is
    generic(
      reference_hz_c : natural;
      bit_rate_c : natural;
      fabric_divisor_c : natural := 0
      );
    port(
      reset_n_i : in std_ulogic;
      reference_i : in std_ulogic;

      clocks_o : out lvds_serdes_clocks_t;
      core_clock_o : out std_ulogic;
      fabric_clock_o : out std_ulogic;
      locked_o : out std_ulogic
      );
  end component;

  -- One HSIO byte, six pairs, pair n on pins 2n (p) and 2n+1 (n).
  --
  -- pad_o drives transmitter pairs and must go straight to top-level
  -- ports, pad_i is read on receiver pairs.  Elements of other pairs
  -- are ignored or driven low.
  --
  -- Words and receiver controls are in the core clock domain of the
  -- PLL.  Words are registered once on each side, as the transfer
  -- between core and periphery requires.  rx_bitslip_i rotates the
  -- received word by one bit per cycle it is asserted.
  -- rx_dpa_reset_i restarts the phase search, rx_fifo_reset_i
  -- recenters the FIFO and should be pulsed once rx_dpa_locked_o
  -- rises.  rx_dpa_locked_o and rx_bitslip_max_o are asynchronous.
  component lvds_serdes_byte is
    generic(
      pair_c : lvds_serdes_pair_usage_vector(0 to 5)
      );
    port(
      clocks_i : in lvds_serdes_clocks_t;
      core_clock_i : in std_ulogic;

      pad_o : out nsl_io.diff.diff_pair_vector(0 to 5);
      pad_i : in nsl_io.diff.diff_pair_vector(0 to 5);

      tx_data_i : in lvds_serdes_word_vector(0 to 5);
      rx_data_o : out lvds_serdes_word_vector(0 to 5);

      rx_bitslip_i : in std_ulogic_vector(0 to 5) := (others => '0');
      rx_bitslip_reset_i : in std_ulogic_vector(0 to 5) := (others => '0');
      rx_dpa_reset_i : in std_ulogic_vector(0 to 5) := (others => '0');
      rx_fifo_reset_i : in std_ulogic_vector(0 to 5) := (others => '0');
      rx_dpa_locked_o : out std_ulogic_vector(0 to 5);
      rx_bitslip_max_o : out std_ulogic_vector(0 to 5)
      );
  end component;

end package;
