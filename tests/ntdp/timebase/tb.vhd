library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_ntdp, nsl_data, nsl_clocking, nsl_math, nsl_simulation, nsl_time;
use nsl_math.fixed.all;
use nsl_time.timestamp.all;
use nsl_simulation.logging.all;
use nsl_simulation.driver.all;
use nsl_data.text.all;

-- One NTDP sender, two disciplined time bases: one frequency locked
-- to the sender (same clock tree, other rate, phase offset), one a
-- few ppm off. Once locked, each time base must stay close to the
-- sender time, latency compensation included, never step and never
-- go backwards.
--
-- Servo gains are scaled for measurements about a second apart; a
-- simulation affords milliseconds, so frequency errors stay small
-- here and the phase left by the acquisition step remains. The servo
-- itself is covered by the discipline benches.
entity tb is
end tb;

architecture arch of tb is

  constant bit_rate_c : natural := 3_125_000;
  constant tx_hz_c : natural := 125_000_000;
  constant tx_period_c : time := 8 ns;
  constant link_delay_c : time := 23 ns;

  constant rx_count_c : natural := 3;
  type nat_vector is array(natural range <>) of natural;
  constant rx_hz_c : nat_vector(0 to rx_count_c-1) := (50_000_000, 100_000_000, 62_500_000);
  constant rx_period_c : time_vector(0 to rx_count_c-1) := (
    20 ns,        -- frequency locked
    9.99997 ns,   -- +3 ppm
    16 ns         -- frequency locked
    );
  -- Allowed distance to sender time once locked, in receiver cycles
  -- plus nanoseconds: the step lands three cycles late (see
  -- discipline_step_applier), a lag the servo only absorbs over
  -- seconds, plus quantization on both sides.
  constant tolerance_cycles_c : integer := 4;
  constant tolerance_ns_c : integer := 16;
  -- Checks once locked.
  constant check_count_c : natural := 500;

  signal s_clk : std_ulogic_vector(0 to rx_count_c);
  signal s_resetn_async : std_ulogic;
  signal s_resetn : std_ulogic_vector(0 to rx_count_c);
  signal s_done : std_ulogic_vector(0 to rx_count_c-1) := (others => '0');

  signal s_tx_time : timestamp_t;
  signal s_tx_set : std_ulogic := '1';
  signal s_tx_line, s_rx_line : std_ulogic;

  type ts_vector is array(natural range <>) of timestamp_t;
  signal s_rx_time : ts_vector(0 to rx_count_c-1);
  signal s_locked, s_step : std_ulogic_vector(0 to rx_count_c-1);

  function ns_of(t : timestamp_t) return integer is
  begin
    -- Seconds modulo 2, enough for differences below a second.
    return to_integer(t.second(0 downto 0)) * 1_000_000_000
      + to_integer(t.nanosecond);
  end function;

begin

  reset_sync: for i in 0 to rx_count_c generate
    sync: nsl_clocking.async.async_edge
      port map(
        clock_i => s_clk(i),
        data_i => s_resetn_async,
        data_o => s_resetn(i)
        );
  end generate;

  tx_clock: nsl_time.clock.clock_adjustable
    port map(
      clock_i => s_clk(rx_count_c),
      reset_n_i => s_resetn(rx_count_c),
      sub_nanosecond_inc_i => to_ufixed(8.0, 7, -24),
      timestamp_i => (abs_change => '1', second => to_unsigned(1000, 32),
                      nanosecond => to_unsigned(123_456_789, 30)),
      timestamp_set_i => s_tx_set,
      timestamp_o => s_tx_time
      );

  tx_set: process(s_clk(rx_count_c)) is
  begin
    if rising_edge(s_clk(rx_count_c)) and s_resetn(rx_count_c) = '1' then
      s_tx_set <= '0';
    end if;
  end process;

  tx: nsl_ntdp.transceiver.ntdp_tx
    generic map(
      clock_i_hz_c => tx_hz_c,
      bit_rate_c => bit_rate_c
      )
    port map(
      clock_i => s_clk(rx_count_c),
      reset_n_i => s_resetn(rx_count_c),
      timestamp_i => s_tx_time,
      sideband_ready_o => open,
      tick_o => open,
      data_o => s_tx_line
      );

  s_rx_line <= s_tx_line after link_delay_c;

  rx: for i in 0 to rx_count_c-1 generate
    tb: nsl_ntdp.timebase.ntdp_timebase
      generic map(
        clock_hz_c => rx_hz_c(i),
        bit_rate_c => bit_rate_c,
        link_delay_ns_c => link_delay_c / 1 ns,
        average_l2_c => 4
        )
      port map(
        clock_i => s_clk(i),
        reset_n_i => s_resetn(i),
        data_i => s_rx_line,
        timestamp_o => s_rx_time(i),
        synced_o => open,
        locked_o => s_locked(i),
        tick_o => open,
        timed_o => open,
        frame_o => open,
        frame_error_o => open,
        step_o => s_step(i),
        sequence_gap_o => open,
        sample_o => open,
        sample_valid_o => open,
        offset_o => open,
        offset_valid_o => open,
        frequency_ppb_o => open
        );

    checker: process
      variable diff, worst, last, now_ns : integer;
      variable locked_since : time;
    begin
      wait until s_locked(i) = '1';
      -- Let the frequency loop settle.
      wait for 8 ms;
      locked_since := now;
      worst := 0;
      last := ns_of(s_rx_time(i));
      for n in 1 to check_count_c loop
        wait until rising_edge(s_clk(i));
        wait for 9.9 us;
        wait until falling_edge(s_clk(i));
        now_ns := ns_of(s_rx_time(i));
        diff := now_ns - ns_of(s_tx_time);
        if diff > 1_000_000_000 then
          diff := diff - 2_000_000_000;
        elsif diff < -1_000_000_000 then
          diff := diff + 2_000_000_000;
        end if;
        if abs(diff) > abs(worst) then
          worst := diff;
        end if;
        assert abs(diff) <= tolerance_ns_c
          + tolerance_cycles_c * (rx_period_c(i) / 1 ps) / 1000
          report "time base " & integer'image(i) & " is "
          & integer'image(diff) & " ns off"
          severity failure;
        assert s_locked(i) = '1'
          report "time base " & integer'image(i) & " lost lock"
          severity failure;
        assert (now_ns - last + 2_000_000_000) mod 2_000_000_000 < 1_000_000_000
          report "time base " & integer'image(i) & " went backwards"
          severity failure;
        last := now_ns;
      end loop;
      log_info("time base " & integer'image(i) & ": worst offset "
               & integer'image(worst) & " ns over "
               & time'image(now - locked_since));
      s_done(i) <= '1';
      wait;
    end process;

    step_watch: process
    begin
      wait until s_locked(i) = '1';
      wait for 8 ms;
      wait until s_step(i) = '1';
      assert s_done(i) = '1'
        report "time base " & integer'image(i) & " stepped once locked"
        severity failure;
      wait;
    end process;
  end generate;

  watchdog: process
  begin
    wait for 60 ms;
    assert false report "timeout, done = " & to_string(s_done) severity failure;
    wait;
  end process;

  driver: nsl_simulation.driver.simulation_driver
    generic map(
      clock_count => rx_count_c + 1,
      reset_count => 1,
      done_count => rx_count_c
      )
    port map(
      clock_period(0 to rx_count_c-1) => rx_period_c,
      clock_period(rx_count_c) => tx_period_c,
      reset_duration(0) => 100 ns,
      reset_n_o(0) => s_resetn_async,
      clock_o => s_clk,
      done_i => s_done
      );

end;
