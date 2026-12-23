library ieee;
use ieee.std_logic_1164.all;

entity signal_decoupler is
  generic(
    rest_c : std_ulogic_vector
    );
  port(
    decouple_i : in std_ulogic;

    value_i : in std_ulogic_vector(rest_c'length - 1 downto 0);
    value_o : out std_ulogic_vector(rest_c'length - 1 downto 0)
    );
end entity;

architecture beh of signal_decoupler is
begin

  value_o <= rest_c when decouple_i = '1' else value_i;

end architecture;
