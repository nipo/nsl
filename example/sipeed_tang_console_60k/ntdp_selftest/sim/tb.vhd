library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library work, nsl_clocking, nsl_simulation, nsl_time;
use nsl_time.timestamp.all;
use nsl_simulation.logging.all;
use nsl_simulation.driver.all;
use work.selftest.all;

-- Self-test core with three unrelated clocks.  The servo measures
-- about once a second on hardware, too slow to converge here (that is
-- tests/precise_clock/tick_source's job); this run checks everything
-- around it over a few milliseconds of real-rate operation: lock and
-- step, time agreement, PPS cross probes at two second boundaries,
-- fault injection, controller resets and the controller's counters.
entity tb is
end tb;

architecture arch of tb is

  constant tx_hz_c : natural := 80_000_000;
  constant rx_hz_c : natural := 80_000_000;
  constant ctl_hz_c : natural := 52_500_000;
  constant bit_rate_c : natural := 5_000_000;

  constant tx_period_c : time := 1 sec / tx_hz_c;
  -- Crystal 25 ppm fast.
  constant rx_period_c : time := 1 sec / rx_hz_c * 1_000_000 / 1_000_025;
  -- RC oscillator 3% fast.
  constant ctl_period_c : time := 1 sec / ctl_hz_c * 100 / 103;

  -- Second boundary 2 ms after each sender reset.
  constant initial_c : timestamp_t := (
    abs_change => '0', second => to_unsigned(41, 32),
    nanosecond => to_unsigned(998_000_000, 30));

  -- Receiver time against sender time while locked: the step applier
  -- lands three receiver cycles late (removed by the servo on
  -- hardware, but not within this run), the tick strobe is quantized
  -- to a receiver cycle, and the comparison itself is stale by up to a
  -- sender cycle.
  constant max_error_ns_c : integer := 5 * 1_000_000_000 / rx_hz_c + 5;
  constant max_skew_ns_c : integer := 50;

  signal clk_s : std_ulogic_vector(0 to 2);
  signal reset_n_s : std_ulogic;
  signal done_s : std_ulogic_vector(0 to 0) := "0";

  alias tx_clk : std_ulogic is clk_s(0);
  alias rx_clk : std_ulogic is clk_s(1);
  alias ctl_clk : std_ulogic is clk_s(2);

  signal reset_tx_s, reset_rx_s, cut_s, invert_s, glitch_s : std_ulogic := '0';
  signal status_s : status_t;
  signal tx_time_s, rx_time_s : timestamp_t;
  signal tx_pps_s, rx_pps_s, rx_locked_s : std_ulogic;
  signal check_s : boolean := false;
  signal worst_s : integer := 0;

  function to_ns(t : timestamp_t) return integer is
  begin
    return to_integer(t.second(0 downto 0)) * 1_000_000_000
      + to_integer(t.nanosecond);
  end function;

  function img(v : unsigned) return string is
  begin
    return integer'image(to_integer(v));
  end function;

  function img(v : signed) return string is
  begin
    return integer'image(to_integer(v));
  end function;

begin

  dut : entity work.selftest_core
    generic map(
      tx_clock_hz_c => tx_hz_c,
      rx_clock_hz_c => rx_hz_c,
      ctl_clock_hz_c => ctl_hz_c,
      bit_rate_c    => bit_rate_c,
      average_l2_c  => 4
      )
    port map(
      tx_clock_i    => tx_clk,
      tx_reset_n_i  => reset_n_s,
      rx_clock_i    => rx_clk,
      rx_reset_n_i  => reset_n_s,
      ctl_clock_i   => ctl_clk,
      ctl_reset_n_i => reset_n_s,
      tx_initial_i  => initial_c,
      reset_tx_i    => reset_tx_s,
      reset_rx_i    => reset_rx_s,
      line_cut_i    => cut_s,
      line_invert_i => invert_s,
      line_glitch_i => glitch_s,
      status_o      => status_s,
      tx_time_o     => tx_time_s,
      tx_pps_o      => tx_pps_s,
      rx_time_o     => rx_time_s,
      rx_pps_o      => rx_pps_s,
      rx_locked_o   => rx_locked_s,
      line_o        => open
      );

  -- Receiver time against sender time, whenever the receiver says it
  -- is locked and checking is enabled.
  agreement : process(rx_clk) is
    variable diff : integer;
  begin
    if rising_edge(rx_clk) and check_s and rx_locked_s = '1' then
      diff := to_ns(rx_time_s) - to_ns(tx_time_s);
      if diff > 1_000_000_000 then
        diff := diff - 2_000_000_000;
      elsif diff < -1_000_000_000 then
        diff := diff + 2_000_000_000;
      end if;
      if abs(diff) > abs(worst_s) then
        worst_s <= diff;
      end if;
      assert abs(diff) <= max_error_ns_c
        report "receiver locked but " & integer'image(diff) & " ns off"
        severity failure;
    end if;
  end process;

  scenario : process
    procedure strobe(signal s : out std_ulogic) is
    begin
      wait until rising_edge(ctl_clk);
      s <= '1';
      wait until rising_edge(ctl_clk);
      s <= '0';
    end procedure;

    procedure wait_locked(what : string) is
    begin
      wait until rx_locked_s = '0' for 200 us;
      if rx_locked_s /= '1' then
        wait until rx_locked_s = '1' for 2 ms;
      end if;
      assert rx_locked_s = '1' report what & ": not locked" severity failure;
      log_info("tb", what & ": locked at " & time'image(now)
               & ", steps " & img(status_s.steps));
    end procedure;

    procedure expect(what : string; value : unsigned; expected : natural) is
    begin
      assert value = expected
        report what & " = " & img(value) & ", expected " & integer'image(expected)
        severity failure;
    end procedure;

    -- After a second boundary: both probes must have fired since the
    -- given counts, and agree.
    procedure check_probes(what : string; rx_count, tx_count : unsigned) is
      variable skew, latency : integer;
    begin
      wait for 50 us;
      assert status_s.probe_rx_count /= rx_count
        and status_s.probe_tx_count /= tx_count
        report what & ": probes did not fire" severity failure;
      skew := (to_integer(status_s.probe_rx) - to_integer(status_s.probe_tx)) / 2;
      latency := (to_integer(status_s.probe_rx) + to_integer(status_s.probe_tx)) / 2;
      log_info("tb", what & ": probe_rx " & img(status_s.probe_rx)
               & " ns, probe_tx " & img(status_s.probe_tx)
               & " ns -> receiver lead " & integer'image(skew)
               & " ns, probing latency " & integer'image(latency)
               & " ns; coarse " & img(status_s.coarse_skew) & " controller cycles");
      assert abs(skew) <= max_skew_ns_c
        report what & ": PPS skew too large" severity failure;
    end procedure;

    variable rx_count, tx_count, steps, errors, losses : unsigned(15 downto 0);
  begin
    wait until reset_n_s = '1';

    wait_locked("startup");
    expect("steps after startup", status_s.steps, 1);
    check_s <= true;

    -- First second boundary, 2 ms after the sender starts.
    rx_count := status_s.probe_rx_count;
    tx_count := status_s.probe_tx_count;
    wait until rx_pps_s = '1' and now > 1.5 ms;
    check_probes("boundary 1", rx_count, tx_count);

    -- Glitches: frames lost (as errors or sequence gaps), no step,
    -- time kept, lock regained.
    errors := status_s.frame_errors + status_s.seq_gaps;
    for i in 1 to 3 loop
      wait for 50 us;
      strobe(glitch_s);
      end loop;
    wait_locked("after glitches");
    -- Counters cross to the controller after the lock flag does.
    wait for 2 us;
    assert status_s.frame_errors + status_s.seq_gaps /= errors
      report "glitches unseen" severity failure;
    expect("steps after glitches", status_s.steps, 1);
    log_info("tb", "glitches: " & img(status_s.frame_errors + status_s.seq_gaps - errors)
             & " frame errors and sequence gaps");

    -- Line cut: sync lost, regained, no step.
    losses := status_s.sync_losses;
    wait until rising_edge(ctl_clk);
    cut_s <= '1';
    wait for 200 us;
    assert status_s.rx_synced = '0' report "sync not lost" severity failure;
    wait until rising_edge(ctl_clk);
    cut_s <= '0';
    wait_locked("after cut");
    assert status_s.sync_losses /= losses report "sync loss not counted" severity failure;
    expect("steps after cut", status_s.steps, 1);

    -- Inverted line: BMC does not care.
    wait until rising_edge(ctl_clk);
    invert_s <= '1';
    wait for 300 us;
    assert rx_locked_s = '1' report "lost lock on inverted line" severity failure;
    expect("steps on inverted line", status_s.steps, 1);

    -- Receiver reset: its time restarts, a step sets it again.
    check_s <= false;
    strobe(reset_rx_s);
    wait_locked("after receiver reset");
    check_s <= true;
    expect("steps after receiver reset", status_s.steps, 2);

    -- Sender reset: its time jumps back, the receiver steps back,
    -- and the second boundary comes again.
    check_s <= false;
    rx_count := status_s.probe_rx_count;
    tx_count := status_s.probe_tx_count;
    strobe(reset_tx_s);
    wait_locked("after sender reset");
    check_s <= true;
    expect("steps after sender reset", status_s.steps, 3);

    wait until rx_pps_s = '1';
    check_probes("boundary 2", rx_count, tx_count);

    log_info("tb", "worst locked time error " & integer'image(worst_s) & " ns");
    log_info("tb", "counters: tx_pps " & img(status_s.tx_pps)
             & ", rx_pps " & img(status_s.rx_pps)
             & ", ticks " & img(status_s.ticks)
             & ", timed " & img(status_s.timed_ticks)
             & ", frame errors " & img(status_s.frame_errors)
             & ", sequence gaps " & img(status_s.seq_gaps)
             & ", steps " & img(status_s.steps)
             & ", measurements " & img(status_s.measurements)
             & ", sync losses " & img(status_s.sync_losses)
             & ", resets tx " & img(status_s.tx_resets)
             & " rx " & img(status_s.rx_resets));
    log_info("tb", "seconds tx " & img(status_s.tx_second)
             & " rx " & img(status_s.rx_second)
             & ", last sample " & img(status_s.rx_sample)
             & " ns, last offset " & img(status_s.rx_offset)
             & " ns, ppb " & img(status_s.rx_ppb));

    expect("tx resets", status_s.tx_resets, 1);
    expect("rx resets", status_s.rx_resets, 1);
    assert status_s.sync_losses >= 3 report "sync losses" severity failure;
    -- 16 ticks per measurement, restarted on each step.
    assert status_s.measurements >= 3 report "measurements" severity failure;
    -- One tick every 51.2 us over 5.4 ms, minus acquisitions.
    assert status_s.timed_ticks > 70 report "timed ticks" severity failure;
    assert status_s.tx_second = 42 and status_s.rx_second = 42
      report "seconds" severity failure;

    done_s <= "1";
    wait;
  end process;

  watchdog : process
  begin
    wait for 10 ms;
    assert false report "timeout" severity failure;
    wait;
  end process;

  driver : nsl_simulation.driver.simulation_driver
    generic map(
      clock_count => 3,
      reset_count => 1,
      done_count  => 1
      )
    port map(
      clock_period(0)   => tx_period_c,
      clock_period(1)   => rx_period_c,
      clock_period(2)   => ctl_period_c,
      reset_duration(0) => 100 ns,
      reset_n_o(0)      => reset_n_s,
      clock_o           => clk_s,
      done_i            => done_s
      );

end;
