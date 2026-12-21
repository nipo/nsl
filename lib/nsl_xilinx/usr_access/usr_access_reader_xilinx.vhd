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

architecture xil of usr_access_reader is

  attribute BOX_TYPE : string;
  component USR_ACCESSE2
    port (
      CFGCLK : out std_ulogic;
      DATA : out std_logic_vector(31 downto 0);
      DATAVALID : out std_ulogic
      );
  end component;
  attribute BOX_TYPE of
    USR_ACCESSE2 : component is "PRIMITIVE";

  signal data_s : std_logic_vector(31 downto 0);
  signal value_r : unsigned(31 downto 0);

begin

  inst: USR_ACCESSE2
    port map(
      CFGCLK => open,
      DATA => data_s,
      DATAVALID => open
      );

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      value_r <= unsigned(data_s);
    end if;
    if reset_n_i = '0' then
      value_r <= (others => '0');
    end if;
  end process;

  value_o <= value_r;

end architecture;
