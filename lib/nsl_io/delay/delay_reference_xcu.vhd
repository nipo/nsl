library ieee;
use ieee.std_logic_1164.all;

library nsl_clocking;

entity delay_reference is
  port(
    -- 300 MHz, which is what the delay lines of this family are told
    -- to expect, and the minimum on UltraScale+ (REFCLK max period
    -- 3.333 ns in Vivado)
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;

    ready_o : out std_ulogic
    );
end entity;

architecture xcu of delay_reference is

  attribute BOX_TYPE : string;

  component IDELAYCTRL
    generic (
      SIM_DEVICE : string := "ULTRASCALE"
      );
    port (
      RDY : out std_ulogic;
      REFCLK : in std_ulogic;
      RST : in std_ulogic
      );
  end component;
  attribute BOX_TYPE of
    IDELAYCTRL : component is "PRIMITIVE";

  -- RST must stay high 52 ns at least (DS931 table 34, TMINPER_RST).
  -- The synchronizer alone releases it a few cycles after a short
  -- request on reset_n_i, so it is held this many more cycles of
  -- clock_i: 64 covers 52 ns up to the 800 MHz top of the REFCLK range.
  constant hold_cycles_c : natural := 64;

  signal reset_n_s, reset_s : std_ulogic;
  signal hold_s : natural range 0 to hold_cycles_c - 1;

begin

  -- UltraScale IDELAYCTRL RST must come from a flip-flop on REFCLK
  -- (DRC REQP-1817): asynchronous assertion, deassertion synchronous
  -- to clock_i.
  reset_sync: nsl_clocking.async.async_multi_reset
    generic map(
      domain_count_c => 1
      )
    port map(
      clock_i(0) => clock_i,
      master_i => reset_n_i,
      slave_o(0) => reset_n_s
      );

  hold: process(clock_i, reset_n_s) is
  begin
    if rising_edge(clock_i) then
      if hold_s /= 0 then
        hold_s <= hold_s - 1;
      else
        reset_s <= '0';
      end if;
    end if;

    if reset_n_s = '0' then
      hold_s <= hold_cycles_c - 1;
      reset_s <= '1';
    end if;
  end process;

  inst: idelayctrl
    generic map(
      sim_device => "ULTRASCALE" -- IDELAYCTRL only knows 7SERIES and ULTRASCALE
      )
    port map(
      rdy => ready_o,
      refclk => clock_i,
      rst => reset_s
      );

end architecture;
