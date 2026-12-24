library ieee;
use ieee.std_logic_1164.all;

library nsl_simulation, work;

entity tb is
end tb;

architecture arch of tb is

  signal clock_s, reset_n_s : std_ulogic;
  signal done_s : std_ulogic_vector(0 to 2);

begin

  full: entity work.mm_bench
    generic map(name_c => "full", lite_c => false, cancel_c => 0.2,
                stall_c => 0.3, transaction_count_c => 400)
    port map(clock_i => clock_s, done_o => done_s(0));

  lite: entity work.mm_bench
    generic map(name_c => "lite", lite_c => true, cancel_c => 0.2,
                stall_c => 0.3, transaction_count_c => 1200)
    port map(clock_i => clock_s, done_o => done_s(1));

  -- Slow master, many withdrawn requests: draining waits on responses
  stall: entity work.mm_bench
    generic map(name_c => "stall", lite_c => false, cancel_c => 0.5,
                stall_c => 0.85, transaction_count_c => 500)
    port map(clock_i => clock_s, done_o => done_s(2));

  watchdog: process
  begin
    wait for 10 ms;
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
