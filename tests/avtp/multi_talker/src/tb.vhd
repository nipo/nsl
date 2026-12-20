library ieee;
use ieee.std_logic_1164.all;

library nsl_simulation, work;

entity tb is
end tb;

architecture arch of tb is

  signal clock_s : std_ulogic_vector(0 to 0);
  signal reset_n_s : std_ulogic_vector(0 to 0);
  signal done_s : std_ulogic_vector(0 to 3);

begin

  w1_t: entity work.multi_harness
    generic map(
      w_c => 1,
      producer_timestamp_c => false
      )
    port map(
      clock_i => clock_s(0),
      reset_n_i => reset_n_s(0),
      done_o => done_s(0)
      );

  w1_p: entity work.multi_harness
    generic map(
      w_c => 1,
      producer_timestamp_c => true
      )
    port map(
      clock_i => clock_s(0),
      reset_n_i => reset_n_s(0),
      done_o => done_s(1)
      );

  w4_t: entity work.multi_harness
    generic map(
      w_c => 4,
      producer_timestamp_c => false
      )
    port map(
      clock_i => clock_s(0),
      reset_n_i => reset_n_s(0),
      done_o => done_s(2)
      );

  w4_p: entity work.multi_harness
    generic map(
      w_c => 4,
      producer_timestamp_c => true
      )
    port map(
      clock_i => clock_s(0),
      reset_n_i => reset_n_s(0),
      done_o => done_s(3)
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
