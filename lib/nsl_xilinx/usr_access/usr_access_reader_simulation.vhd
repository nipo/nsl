library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity usr_access_reader is
  generic(
    simulation_value_c : unsigned(31 downto 0) := x"00000000"
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;

    value_o : out unsigned(31 downto 0)
    );
end entity;

architecture sim of usr_access_reader is
begin

  value_o <= simulation_value_c when reset_n_i = '1' else (others => '0');

end architecture;
