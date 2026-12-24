library ieee;
use ieee.std_logic_1164.all;

library nsl_simulation, nsl_isolation, work;
use nsl_isolation.decoupler.all;

entity tb is
end tb;

architecture arch of tb is

  signal clock_s, reset_n_s : std_ulogic;
  signal done_s : std_ulogic_vector(0 to 23);

begin

  -- Store-and-forward region acknowledging: nothing is ever lost
  shutdown: work.bench.decoupler_bench
    generic map(
      name_c => "shutdown", cycle_count_c => 1, ack_c => true, never_ack_c => false,
      cancel_c => 0.0, in_policy_c => STREAM_HOLD, out_policy_c => STREAM_HOLD,
      pipelined_c => false, stall_c => 0.3, lossless_c => true)
    port map(clock_i => clock_s, done_o => done_s(0 to 2));

  -- No acknowledge: what the region holds is lost, whole packets only
  boundary: work.bench.decoupler_bench
    generic map(
      name_c => "boundary", cycle_count_c => 4, ack_c => false, never_ack_c => false,
      cancel_c => 0.0, in_policy_c => STREAM_HOLD, out_policy_c => STREAM_HOLD,
      pipelined_c => false, stall_c => 0.3, lossless_c => false)
    port map(clock_i => clock_s, done_o => done_s(3 to 5));

  -- Pipelined region, no acknowledge: inputs close first, so the
  -- pipeline drains and decoupling never stalls
  pipelined: work.bench.decoupler_bench
    generic map(
      name_c => "pipelined", cycle_count_c => 2, ack_c => false, never_ack_c => false,
      cancel_c => 0.0, in_policy_c => STREAM_HOLD, out_policy_c => STREAM_HOLD,
      pipelined_c => true, stall_c => 0.3, lossless_c => false)
    port map(clock_i => clock_s, done_o => done_s(6 to 8));

  -- Pipelined region acknowledging: nothing lost
  pipelined_ack: work.bench.decoupler_bench
    generic map(
      name_c => "pipelined_ack", cycle_count_c => 3, ack_c => true, never_ack_c => false,
      cancel_c => 0.0, in_policy_c => STREAM_HOLD, out_policy_c => STREAM_HOLD,
      pipelined_c => true, stall_c => 0.5, lossless_c => true)
    port map(clock_i => clock_s, done_o => done_s(9 to 11));

  -- Drop on both sides, slow consumer: the producer never waits on a
  -- closed gate, packets are dropped whole
  drop: work.bench.decoupler_bench
    generic map(
      name_c => "drop", cycle_count_c => 2, ack_c => false, never_ack_c => false,
      cancel_c => 0.0, in_policy_c => STREAM_DROP, out_policy_c => STREAM_DROP,
      pipelined_c => true, stall_c => 0.8, lossless_c => false)
    port map(clock_i => clock_s, done_o => done_s(12 to 14));

  -- Drop on the input, hold on the output, store-and-forward
  drop_in: work.bench.decoupler_bench
    generic map(
      name_c => "drop_in", cycle_count_c => 1, ack_c => true, never_ack_c => false,
      cancel_c => 0.2, in_policy_c => STREAM_DROP, out_policy_c => STREAM_HOLD,
      pipelined_c => false, stall_c => 0.5, lossless_c => false)
    port map(clock_i => clock_s, done_o => done_s(15 to 17));

  -- Requests often withdrawn while closing: nothing lost, the
  -- region only reset when decoupling completes
  cancel: work.bench.decoupler_bench
    generic map(
      name_c => "cancel", cycle_count_c => 2, ack_c => true, never_ack_c => false,
      cancel_c => 0.6, in_policy_c => STREAM_HOLD, out_policy_c => STREAM_HOLD,
      pipelined_c => false, stall_c => 0.5, lossless_c => true)
    port map(clock_i => clock_s, done_o => done_s(18 to 20));

  -- Region that never acknowledges: every request withdrawn, gates
  -- never closed, nothing lost
  never_ack: work.bench.decoupler_bench
    generic map(
      name_c => "never_ack", cycle_count_c => 1, ack_c => true, never_ack_c => true,
      cancel_c => 0.0, in_policy_c => STREAM_HOLD, out_policy_c => STREAM_HOLD,
      pipelined_c => false, stall_c => 0.3, lossless_c => true)
    port map(clock_i => clock_s, done_o => done_s(21 to 23));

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
