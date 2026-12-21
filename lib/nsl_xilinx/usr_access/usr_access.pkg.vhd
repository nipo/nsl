library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- 32-bit value of the configuration, set when writing the bitstream
-- (BITSTREAM.CONFIG.USR_ACCESS in Vivado), read back by the design.
-- 7 series and UltraScale(+) devices.
package usr_access is

  -- value_o is constant once out of reset. In simulation, it is
  -- simulation_value_c.
  component usr_access_reader is
    generic(
      simulation_value_c : unsigned(31 downto 0) := x"00000000"
      );
    port(
      clock_i : in std_ulogic;
      reset_n_i : in std_ulogic;

      value_o : out unsigned(31 downto 0)
      );
  end component;

end package usr_access;
