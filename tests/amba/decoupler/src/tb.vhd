library ieee;
use ieee.std_logic_1164.all;

library nsl_simulation, work;

entity tb is
end tb;

architecture arch of tb is

  signal clock_s, reset_n_s : std_ulogic;
  signal done_s : std_ulogic_vector(0 to 3);

begin

  shortest: work.bench.decoupler_bench
    generic map(
      cycle_count_c => 1
      )
    port map(
      clock_i => clock_s,
      done_o => done_s(0 to 1)
      );

  longer: work.bench.decoupler_bench
    generic map(
      cycle_count_c => 4
      )
    port map(
      clock_i => clock_s,
      done_o => done_s(2 to 3)
      );

  watchdog: process
  begin
    wait for 2 ms;
    assert false report "Timeout" severity failure;
    wait;
  end process;

  simdrv: nsl_simulation.driver.simulation_driver
    generic map(
      clock_count => 1,
      reset_count => 1,
      done_count => done_s'length
      )
    port map(
      clock_period(0) => 10 ns,
      reset_duration => (others => 10 ns),
      clock_o(0) => clock_s,
      reset_n_o(0) => reset_n_s,
      done_i => done_s
      );

end;
