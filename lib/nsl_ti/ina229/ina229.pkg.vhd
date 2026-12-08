library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_bnoc;

package ina229 is

  -- Result registers the poller can read
  type register_t is (
    REG_VSHUNT,
    REG_VBUS,
    REG_DIETEMP,
    REG_CURRENT,
    REG_POWER,
    REG_DIAG_ALRT
    );

  type register_mask_t is array(register_t) of boolean;
  constant vbus_current_c : register_mask_t := (
    REG_VBUS => true, REG_CURRENT => true, others => false);

  -- Register address and size in bytes
  function register_address(reg : register_t) return natural;
  function register_bytes(reg : register_t) return natural;

  -- Raw register value, right aligned (16-bit registers in bits 15:0).
  --
  -- - VSHUNT: signed shunt voltage in bits 23:4,
  -- - VBUS: unsigned bus voltage in bits 23:4, 195.3125 uV per LSB,
  -- - DIETEMP: signed die temperature in bits 15:4, 7.8125 m°C per LSB,
  -- - CURRENT: signed current in bits 23:4, CURRENT_LSB from the
  --   SHUNT_CAL setting,
  -- - POWER: unsigned power, 3.2 CURRENT_LSB per LSB,
  -- - DIAG_ALRT: alert flags, reading it clears latched alerts.
  subtype value_t is std_ulogic_vector(23 downto 0);
  type value_vector is array(register_t) of value_t;
  type register_bits is array(register_t) of std_ulogic;

  -- Reads result registers of an INA229 in turn through an nsl_spi
  -- framed transactor, possibly shared with other devices behind a
  -- framed arbiter.
  --
  -- Every register read is a self-contained command frame: clock
  -- divisor, select (mode 1), register read, unselect, so that an
  -- arbiter may give the bus to another master between two reads.
  --
  -- The poller never writes the device: configuration (ADC_CONFIG,
  -- SHUNT_CAL, ...) is left to another master on the same bus.
  -- enable_i lets that master hold polling while it does so; a frame
  -- in progress is always completed.
  component ina229_framed_poller is
    generic(
      -- Registers read, in register_t order
      registers_c : register_mask_t := vbus_current_c;
      -- Chip select of the device on the transactor
      slave_no_c : natural range 0 to 6;
      -- SCK = clock_i / (2 * divisor_c), 10 MHz max
      divisor_c : natural range 1 to 128;
      -- Clock cycles between the end of a frame and the start of the
      -- next one, sets the polling rate
      frame_gap_c : natural := 0
      );
    port(
      reset_n_i : in std_ulogic;
      clock_i   : in std_ulogic;

      enable_i : in std_ulogic := '1';

      cmd_o : out nsl_bnoc.framed.framed_req;
      cmd_i : in  nsl_bnoc.framed.framed_ack;
      rsp_i : in  nsl_bnoc.framed.framed_req;
      rsp_o : out nsl_bnoc.framed.framed_ack;

      -- Last value of each register
      value_o : out value_vector;
      -- A value was read since reset
      valid_o : out register_bits;
      -- Asserted for a cycle when a value is stored
      strobe_o : out register_bits
      );
  end component;

end package ina229;

package body ina229 is

  function register_address(reg : register_t) return natural
  is
  begin
    case reg is
      when REG_VSHUNT => return 16#04#;
      when REG_VBUS => return 16#05#;
      when REG_DIETEMP => return 16#06#;
      when REG_CURRENT => return 16#07#;
      when REG_POWER => return 16#08#;
      when REG_DIAG_ALRT => return 16#0b#;
    end case;
  end function;

  function register_bytes(reg : register_t) return natural
  is
  begin
    case reg is
      when REG_DIETEMP | REG_DIAG_ALRT => return 2;
      when others => return 3;
    end case;
  end function;

end package body ina229;
