library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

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

  type result_t is
  record
    -- Last value read
    value : value_t;
    -- A value was read since reset
    valid : std_ulogic;
    -- Asserted for a cycle when a value is stored
    strobe : std_ulogic;
  end record;

  constant result_none_c : result_t := (
    value => (others => '0'),
    valid => '0',
    strobe => '0'
    );

  type result_vector is array(register_t) of result_t;

  -- Transactor divisor for the fastest SCK at or below sck_hz, from
  -- the transactor clock (SCK = clock_hz / (2 * divisor)). The
  -- device accepts up to 10 MHz.
  function sck_divisor(clock_hz : real; sck_hz : real := 10.0e6)
    return natural;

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
      -- SCK = clock_i / (2 * divisor_c), 10 MHz max, see
      -- sck_divisor()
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

      -- Result of each register
      result_o : out result_vector
      );
  end component;

end package ina229;

package body ina229 is

  function sck_divisor(clock_hz : real; sck_hz : real := 10.0e6)
    return natural
  is
    constant ratio : real := clock_hz / sck_hz / 2.0;
  begin
    if ratio <= 1.0 then
      return 1;
    end if;
    assert ratio <= 128.0
      report "SCK cannot be that slow" severity failure;
    return integer(ceil(ratio));
  end function;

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
