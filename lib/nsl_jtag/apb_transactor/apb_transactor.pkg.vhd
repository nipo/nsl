library ieee;
use ieee.std_logic_1164.all;

library nsl_amba, nsl_jtag;

-- JTAG master behind APB registers, for a CPU to run JTAG operations
-- with one access each.
package apb_transactor is

  -- 32-bit registers, by register number.  They are those of
  -- nsl_jtag.axi4lite_transactor.

  -- TCK runs at clock_i / 2 / (DIVISOR + 1).  Slowest at reset.
  constant JTAG_APB_REG_DIVISOR     : integer := 0;
  -- Write: goes to Test-Logic-Reset, value + 1 cycles with TMS high.
  -- Value in bits 4-0.
  constant JTAG_APB_REG_RESET       : integer := 1;
  -- Write: goes to Run-Test/Idle, and spends value + 1 cycles there.
  -- Value in bits 4-0.
  constant JTAG_APB_REG_RTI         : integer := 2;
  -- Write: sends the SWD to JTAG switch sequence.
  constant JTAG_APB_REG_SWD_TO_JTAG : integer := 3;
  -- Write: goes to Capture-DR or Capture-IR, through the update of the
  -- register shifted before, if any.
  constant JTAG_APB_REG_DR_CAPTURE  : integer := 4;
  constant JTAG_APB_REG_IR_CAPTURE  : integer := 5;
  -- Write to SHIFT1 + n - 1: shifts n bits, 1 to 32, bit 0 first.
  -- Read of any of them: bits shifted out by the last shift, first one
  -- in bit 0, bits from n up undefined.
  constant JTAG_APB_REG_SHIFT1      : integer := 32;
  constant JTAG_APB_REG_SHIFT32     : integer := 32 + 31;

  -- Writes complete once the operation starts, any access waits for
  -- the operation in progress to finish: reading a SHIFT register
  -- after writing one yields its data, whatever the TCK rate.  The bus
  -- timeout must be longer than 36 TCK cycles.
  --
  -- The TAP state is followed from the first reset on.  Before it,
  -- captures and shifts are ignored.  So are shifts without a capture,
  -- the data read back being undefined.
  --
  -- The APB configuration needs a 32-bit data bus, 8 address bits at
  -- least, and ready.  Registers repeat every 256 bytes.
  component apb_jtag_transactor is
    generic(
      config_c : nsl_amba.apb.config_t;
      prescaler_width_c : natural range 1 to 32 := 18
      );
    port(
      clock_i : in std_ulogic;
      reset_n_i : in std_ulogic;

      apb_i : in nsl_amba.apb.master_t;
      apb_o : out nsl_amba.apb.slave_t;

      jtag_o : out nsl_jtag.jtag.jtag_ate_o;
      jtag_i : in nsl_jtag.jtag.jtag_ate_i
      );
  end component;

end package;
