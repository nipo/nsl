library ieee;
use ieee.std_logic_1164.all;

library nsl_amba, nsl_coresight;

-- SWD master behind APB registers, for a CPU to run DP and AP accesses
-- with one access for the transfer, one for its status.
package apb_transactor is

  -- 32-bit registers, by register number.

  -- DP and AP registers of the target: DP0 + n and AP0 + n are at
  -- address 4 * n of the DP, or of the selected AP bank.  A read runs
  -- an SWD read and returns its data, a write runs an SWD write.  As
  -- on SWD, AP reads return the data of the previous one.
  constant SWD_APB_REG_DP0        : integer := 0;
  constant SWD_APB_REG_AP0        : integer := 4;
  -- Read: outcome of the last DP or AP access.  Bits 2-0 are the
  -- acknowledge of the target, 1 OK, 2 WAIT, 4 FAULT, 7 usually being
  -- no target at all.  Bit 3 is set on a parity error of the data read.
  -- Data read is only meaningful when the status is 1.
  constant SWD_APB_REG_STATUS     : integer := 8;
  -- SWCLK runs at clock_i / 2 / (DIVISOR + 1).  Slowest at reset.
  constant SWD_APB_REG_DIVISOR    : integer := 9;
  -- Write: turnaround is value + 1 cycles, value in bits 1-0.  One
  -- cycle at reset.  It must match the one set in the DP.
  constant SWD_APB_REG_TURNAROUND : integer := 10;
  -- Write: runs value + 1 cycles with SWDIO low, or high, value in bits
  -- 5-0.
  constant SWD_APB_REG_RUN_LOW    : integer := 11;
  constant SWD_APB_REG_RUN_HIGH   : integer := 12;
  -- Write to BITS1 + n - 1: sends n raw bits, 1 to 32, bit 0 first, for
  -- protocol switch and dormant state sequences.
  constant SWD_APB_REG_BITS1      : integer := 32;
  constant SWD_APB_REG_BITS32     : integer := 32 + 31;

  -- Writes complete once the operation starts, reads once it is over.
  -- Any access waits for the operation in progress to finish.  The bus
  -- timeout must be longer than 65 SWCLK cycles.
  --
  -- Accesses are not repeated on WAIT, and errors do not hold the next
  -- ones: software reads the status and decides.
  --
  -- The APB configuration needs a 32-bit data bus, 8 address bits at
  -- least, and ready.  Registers repeat every 256 bytes.
  component apb_dp_transactor is
    generic(
      config_c : nsl_amba.apb.config_t;
      prescaler_width_c : natural range 1 to 32 := 18
      );
    port(
      clock_i : in std_ulogic;
      reset_n_i : in std_ulogic;

      apb_i : in nsl_amba.apb.master_t;
      apb_o : out nsl_amba.apb.slave_t;

      swd_o : out nsl_coresight.swd.swd_master_o;
      swd_i : in nsl_coresight.swd.swd_master_i
      );
  end component;

end package;
