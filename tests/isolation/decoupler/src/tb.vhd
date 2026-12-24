library ieee;
use ieee.std_logic_1164.all;

library nsl_simulation, work;

entity tb is
end tb;

architecture arch of tb is

  signal clock_s, reset_n_s : std_ulogic;
  signal done_s : std_ulogic_vector(0 to 14);

begin

  -- The region acknowledges, nothing is ever lost nor cut
  shutdown: work.bench.decoupler_bench
    generic map(
      name_c => "shutdown", cycle_count_c => 1, timeout_cycles_c => 2**16,
      ack_c => true, stall_c => 0.3, lossless_c => true, truncations_c => false)
    port map(clock_i => clock_s, done_o => done_s(0 to 2));

  -- No acknowledge: packets in the region are lost, never cut
  boundary: work.bench.decoupler_bench
    generic map(
      name_c => "boundary", cycle_count_c => 4, timeout_cycles_c => 2**16,
      ack_c => false, stall_c => 0.3, lossless_c => false, truncations_c => false)
    port map(clock_i => clock_s, done_o => done_s(3 to 5));

  -- Slow consumer, short timeout: packets are cut, and ended cleanly
  timeout: work.bench.decoupler_bench
    generic map(
      name_c => "timeout", cycle_count_c => 2, timeout_cycles_c => 6,
      ack_c => true, stall_c => 0.8, lossless_c => false, truncations_c => true)
    port map(clock_i => clock_s, done_o => done_s(6 to 8));

  timeout_no_ack: work.bench.decoupler_bench
    generic map(
      name_c => "timeout_no_ack", cycle_count_c => 3, timeout_cycles_c => 3,
      ack_c => false, stall_c => 0.8, lossless_c => false, truncations_c => true)
    port map(clock_i => clock_s, done_o => done_s(9 to 11));

  -- Immediate cut
  immediate: work.bench.decoupler_bench
    generic map(
      name_c => "immediate", cycle_count_c => 1, timeout_cycles_c => 0,
      ack_c => false, stall_c => 0.5, lossless_c => false, truncations_c => true)
    port map(clock_i => clock_s, done_o => done_s(12 to 14));

  watchdog: process
  begin
    wait for 5 ms;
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
