library ieee;
use ieee.std_logic_1164.all;

library nsl_simulation, work;

entity tb is
end tb;

architecture arch of tb is

  signal clock_s : std_ulogic_vector(0 to 0);
  signal reset_n_s : std_ulogic_vector(0 to 0);
  signal done_s : std_ulogic_vector(0 to 1);

begin

  w1: entity work.loopback_harness
    generic map(
      w_c => 1
      )
    port map(
      clock_i => clock_s(0),
      reset_n_i => reset_n_s(0),
      done_o => done_s(0)
      );

  w4: entity work.loopback_harness
    generic map(
      w_c => 4
      )
    port map(
      clock_i => clock_s(0),
      reset_n_i => reset_n_s(0),
      done_o => done_s(1)
      );

  watchdog: process
  begin
    wait for 2 ms;
    assert false
      report "Timeout"
      severity failure;
    wait;
  end process;

  driver: nsl_simulation.driver.simulation_driver
    generic map(
      clock_count => 1,
      reset_count => 1,
      done_count => done_s'length
      )
    port map(
      clock_period(0) => 10 ns,
      reset_duration(0) => 32 ns,
      reset_n_o => reset_n_s,
      clock_o => clock_s,
      done_i => done_s
      );

end architecture;
