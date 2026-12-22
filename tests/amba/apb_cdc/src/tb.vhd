library ieee;
use ieee.std_logic_1164.all;

library nsl_simulation, work;

entity tb is
end tb;

architecture arch of tb is

  signal clock_s : std_ulogic_vector(0 to 2);
  signal reset_n_s : std_ulogic_vector(0 to 0);
  signal done_s : std_ulogic_vector(0 to 3);

begin

  close: work.bench.crossing_bench
    generic map(name_c => "close clocks")
    port map(
      clock_i(0) => clock_s(0),
      clock_i(1) => clock_s(1),
      reset_n_i => reset_n_s(0),
      done_o => done_s(0)
      );

  to_slow: work.bench.crossing_bench
    generic map(name_c => "to a slow clock")
    port map(
      clock_i(0) => clock_s(0),
      clock_i(1) => clock_s(2),
      reset_n_i => reset_n_s(0),
      done_o => done_s(1)
      );

  from_slow: work.bench.crossing_bench
    generic map(name_c => "from a slow clock")
    port map(
      clock_i(0) => clock_s(2),
      clock_i(1) => clock_s(0),
      reset_n_i => reset_n_s(0),
      done_o => done_s(2)
      );

  same: work.bench.crossing_bench
    generic map(name_c => "same clock")
    port map(
      clock_i(0) => clock_s(1),
      clock_i(1) => clock_s(1),
      reset_n_i => reset_n_s(0),
      done_o => done_s(3)
      );

  watchdog: process is
  begin
    wait for 1 ms;
    assert false report "Timeout" severity failure;
  end process;

  driver: nsl_simulation.driver.simulation_driver
    generic map(
      clock_count => clock_s'length,
      reset_count => reset_n_s'length,
      done_count => done_s'length
      )
    port map(
      clock_period(0) => 20 ns,
      clock_period(1) => 16667 ps,
      clock_period(2) => 137 ns,
      reset_duration => (others => 400 ns),
      clock_o => clock_s,
      reset_n_o => reset_n_s,
      done_i => done_s
      );

end;
