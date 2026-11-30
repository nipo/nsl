library ieee;
use ieee.std_logic_1164.all;

-- Behavioral stand-in, DATA_WIDTH 8 DDR only: D captured on CLKDIV,
-- sent D0 first over four CLK periods, both edges. CLK and CLKDIV are
-- assumed edge aligned.
entity OSERDESE3 is
  generic (
    DATA_WIDTH : integer := 8;
    INIT : bit := '0';
    IS_CLKDIV_INVERTED : bit := '0';
    IS_CLK_INVERTED : bit := '0';
    IS_RST_INVERTED : bit := '0';
    ODDR_MODE : string := "FALSE";
    OSERDES_D_BYPASS : string := "FALSE";
    OSERDES_T_BYPASS : string := "FALSE";
    SIM_DEVICE : string := "ULTRASCALE"
    );
  port (
    OQ : out std_ulogic;
    T_OUT : out std_ulogic;
    CLK : in std_ulogic;
    CLKDIV : in std_ulogic;
    D : in std_logic_vector(7 downto 0);
    RST : in std_ulogic;
    T : in std_ulogic
    );
end entity;

architecture beh of OSERDESE3 is
  signal held, shreg : std_logic_vector(7 downto 0) := (others => '0');
  signal phase : integer range 0 to 3 := 0;
begin
  T_OUT <= T;

  capture: process(CLKDIV)
  begin
    if rising_edge(CLKDIV) then
      held <= D;
    end if;
  end process;

  serial: process(CLK, RST)
  begin
    if RST = '1' then
      OQ <= '0';
      phase <= 0;
    elsif rising_edge(CLK) then
      if phase = 0 then
        shreg <= held;
        OQ <= held(0);
      else
        OQ <= shreg(2 * phase);
      end if;
      phase <= (phase + 1) mod 4;
    elsif falling_edge(CLK) then
      if phase = 1 then
        OQ <= shreg(1);
      else
        OQ <= shreg((2 * ((phase + 3) mod 4)) + 1);
      end if;
    end if;
  end process;
end architecture;

library ieee;
use ieee.std_logic_1164.all;

-- Behavioral stand-in, DATA_WIDTH 8 DDR only: D sampled on both CLK
-- edges, the last eight bits handed out on CLKDIV, Q0 the oldest.
entity ISERDESE3 is
  generic (
    DATA_WIDTH : integer := 8;
    FIFO_ENABLE : string := "FALSE";
    FIFO_SYNC_MODE : string := "FALSE";
    IDDR_MODE : string := "FALSE";
    IS_CLK_B_INVERTED : bit := '0';
    IS_CLK_INVERTED : bit := '0';
    IS_RST_INVERTED : bit := '0';
    SIM_DEVICE : string := "ULTRASCALE"
    );
  port (
    FIFO_EMPTY : out std_ulogic;
    INTERNAL_DIVCLK : out std_ulogic;
    Q : out std_logic_vector(7 downto 0);
    CLK : in std_ulogic;
    CLKDIV : in std_ulogic;
    CLK_B : in std_ulogic;
    D : in std_ulogic;
    FIFO_RD_CLK : in std_ulogic;
    FIFO_RD_EN : in std_ulogic;
    RST : in std_ulogic
    );
end entity;

architecture beh of ISERDESE3 is
  signal shreg : std_logic_vector(7 downto 0) := (others => '0');
begin
  FIFO_EMPTY <= '0';
  INTERNAL_DIVCLK <= '0';

  sample: process(CLK)
  begin
    if rising_edge(CLK) or falling_edge(CLK) then
      shreg <= D & shreg(7 downto 1);
    end if;
  end process;

  hand: process(CLKDIV, RST)
  begin
    if RST = '1' then
      Q <= (others => '0');
    elsif rising_edge(CLKDIV) then
      Q <= shreg;
    end if;
  end process;
end architecture;
