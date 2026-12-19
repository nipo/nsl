library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_time, nsl_simulation, nsl_math;
use nsl_math.timing.all;
use nsl_math.fixed.all;
use nsl_simulation.logging.all;
use nsl_time.timestamp.all;
use nsl_time.discipline.all;

entity tb is
end tb;

architecture arch of tb is

  function ts(sec, ns : natural) return timestamp_t is
  begin
    return (abs_change => '0',
            second => to_unsigned(sec, 32),
            nanosecond => to_unsigned(ns, 30));
  end function;

  function image(t : timestamp_t) return string is
  begin
    return integer'image(to_integer(t.second)) & "."
      & integer'image(to_integer(t.nanosecond));
  end function;

  signal done_s : std_ulogic_vector(0 to 1) := (others => '0');

  -- Unit test: direct stimuli, average of 4.
  constant u_delay_c : natural := 7;
  constant u_threshold_c : natural := 1000;

  signal u_clock_s, u_reset_n_s : std_ulogic;
  signal u_tick_s : std_ulogic := '0';
  signal u_reference_s, u_local_s : timestamp_t := ts(0, 0);
  signal u_offset_s, u_sample_s : timestamp_nanosecond_offset_t;
  signal u_offset_valid_s, u_sample_valid_s, u_step_valid_s : std_ulogic;
  signal u_step_reference_s, u_step_sync_s : timestamp_t;

  -- Closed loop.  The servo gains fold the measurement period in; the
  -- source's averaging is meant to give a measurement about every
  -- second.  There, the default gains (kp 2, ki 6) leave a slow pole
  -- at 0.91 per measurement: a 30 ppm initial error peaks near 100 us
  -- and takes over a minute to pull in.  kp 1, ki 4 put the poles at
  -- 0.85 and 0.59, peak at 56 us and settle in about 40 measurements,
  -- which keeps the run short.  The loop runs off a 100 kHz clock to
  -- simulate enough measurements.
  -- Reference ticks every 251.337 us, a period that slides against
  -- the local clock so the strobe quantization dithers; 4096 of them
  -- make a measurement every 1.03 s.
  constant l_clock_hz_c : natural := 100_000;
  -- Local oscillator 30 ppm fast.
  constant l_ppm_c : real := 30.0;
  constant l_clock_period_c : time
    := seconds_to_time(1.0 / (real(l_clock_hz_c) * (1.0 + l_ppm_c * 1.0e-6)));
  constant l_tick_period_c : time := 251337 ns;
  constant l_latency_c : time := 3 us;
  -- Strobe lands on the first local edge after the latency: half a
  -- clock period later on average.
  constant l_delay_ns_c : natural := 3000 + 5000;
  constant l_average_l2_c : natural := 12;
  constant l_threshold_c : natural := 100_000;
  constant l_epoch_c : natural := 1_700_000_000;
  constant l_settle_count_c : natural := 45;
  constant l_check_count_c : natural := 15;

  signal l_clock_s, l_reset_n_s : std_ulogic;
  signal l_tick_s : std_ulogic := '0';
  signal l_reference_s, l_local_s, l_step_time_s : timestamp_t;
  signal l_step_set_s : std_ulogic;
  signal l_step_reference_s, l_step_sync_s : timestamp_t;
  signal l_step_valid_s : std_ulogic;
  signal l_offset_s : timestamp_nanosecond_offset_t;
  signal l_offset_valid_s : std_ulogic;
  signal l_ppb_s : frequency_ppb_t;
  signal l_inc_s : ufixed(15 downto -20);

begin

  -- Unit test

  u_dut : nsl_time.discipline.discipline_tick_source
    generic map(
      average_l2_c => 2,
      step_threshold_ns_c => u_threshold_c,
      input_delay_ns_c => u_delay_c
      )
    port map(
      clock_i => u_clock_s,
      reset_n_i => u_reset_n_s,
      tick_i => u_tick_s,
      reference_i => u_reference_s,
      timestamp_i => u_local_s,
      offset_o => u_offset_s,
      offset_valid_o => u_offset_valid_s,
      sample_o => u_sample_s,
      sample_valid_o => u_sample_valid_s,
      step_reference_o => u_step_reference_s,
      step_sync_o => u_step_sync_s,
      step_valid_o => u_step_valid_s
      );

  u_stim : process
    -- Sends one tick and checks what comes out of it.  kind is 's'
    -- for a sample, 'm' for a sample completing a mean, 'x' for a
    -- step.
    procedure tick(local, reference : timestamp_t; kind : character;
                   sample, mean : integer := 0;
                   step_ref : timestamp_t := ts(0, 0)) is
      variable seen_sample, seen_mean, seen_step : boolean := false;
    begin
      u_local_s <= local;
      u_reference_s <= reference;
      u_tick_s <= '1';
      wait until rising_edge(u_clock_s);
      u_tick_s <= '0';
      for i in 0 to 9 loop
        wait until rising_edge(u_clock_s);
        if u_sample_valid_s = '1' then
          seen_sample := true;
          assert u_sample_s = sample
            report "sample " & integer'image(to_integer(u_sample_s))
            & ", expected " & integer'image(sample) severity failure;
        end if;
        if u_offset_valid_s = '1' then
          seen_mean := true;
          assert u_offset_s = mean
            report "mean " & integer'image(to_integer(u_offset_s))
            & ", expected " & integer'image(mean) severity failure;
        end if;
        if u_step_valid_s = '1' then
          seen_step := true;
          assert u_step_reference_s.second = step_ref.second
            and u_step_reference_s.nanosecond = step_ref.nanosecond
            report "step reference " & image(u_step_reference_s)
            & ", expected " & image(step_ref) severity failure;
          assert u_step_sync_s.second = local.second
            and u_step_sync_s.nanosecond = local.nanosecond
            report "step sync " & image(u_step_sync_s) severity failure;
        end if;
      end loop;
      assert seen_sample = (kind /= 'x') report "sample presence" severity failure;
      assert seen_mean = (kind = 'm') report "mean presence" severity failure;
      assert seen_step = (kind = 'x') report "step presence" severity failure;
    end procedure;
  begin
    wait until rising_edge(u_clock_s) and u_reset_n_s = '1';

    -- Seconds away: step to reference + delay.
    tick(ts(0, 100), ts(1_700_000_000, 500), 'x',
         step_ref => ts(1_700_000_000, 507));
    -- Reference + delay crosses a second.
    tick(ts(3, 0), ts(5, 999_999_995), 'x', step_ref => ts(6, 2));

    -- Four samples, rounded mean of 10, 20, 30, 41 = 25.25 -> 25.
    tick(ts(10, 1017), ts(10, 1000), 's', sample => 10);
    tick(ts(10, 2027), ts(10, 2000), 's', sample => 20);
    tick(ts(10, 3037), ts(10, 3000), 's', sample => 30);
    tick(ts(10, 4048), ts(10, 4000), 'm', sample => 41, mean => 25);

    -- Across second boundaries, both ways.  Local ahead: reference
    -- + delay is 4.999999997, local 5.000000003, offset +6.
    tick(ts(5, 3), ts(4, 999_999_990), 's', sample => 6);
    -- Local behind: local 6.999999990, reference + delay
    -- 7.000000002, offset -12.
    tick(ts(6, 999_999_990), ts(6, 999_999_995), 's', sample => -12);

    -- Beyond threshold: step, running average dropped.
    tick(ts(20, 5000), ts(20, 0), 'x', step_ref => ts(20, 7));

    -- Four fresh samples: -1, -2, -3, -6, mean -3.
    tick(ts(30, 6), ts(30, 0), 's', sample => -1);
    tick(ts(30, 5), ts(30, 0), 's', sample => -2);
    tick(ts(30, 4), ts(30, 0), 's', sample => -3);
    tick(ts(30, 1), ts(30, 0), 'm', sample => -6, mean => -3);

    -- Exactly at the threshold: sample.
    tick(ts(40, u_threshold_c + u_delay_c), ts(40, 0), 's', sample => u_threshold_c);

    log_info("unit", "OK");
    done_s(0) <= '1';
    wait;
  end process;

  -- Closed loop

  l_dut : nsl_time.discipline.discipline_tick_source
    generic map(
      average_l2_c => l_average_l2_c,
      step_threshold_ns_c => l_threshold_c,
      input_delay_ns_c => l_delay_ns_c
      )
    port map(
      clock_i => l_clock_s,
      reset_n_i => l_reset_n_s,
      tick_i => l_tick_s,
      reference_i => l_reference_s,
      timestamp_i => l_local_s,
      offset_o => l_offset_s,
      offset_valid_o => l_offset_valid_s,
      sample_o => open,
      sample_valid_o => open,
      step_reference_o => l_step_reference_s,
      step_sync_o => l_step_sync_s,
      step_valid_o => l_step_valid_s
      );

  l_servo : nsl_time.discipline.discipline_pi_servo
    generic map(
      kp_l2_c => 1,
      ki_l2_c => 4
      )
    port map(
      clock_i => l_clock_s,
      reset_n_i => l_reset_n_s,
      offset_i => l_offset_s,
      offset_valid_i => l_offset_valid_s,
      freq_offset_ppb_o => l_ppb_s
      );

  l_driver : nsl_time.discipline.discipline_clock_driver
    generic map(
      clock_hz_c => l_clock_hz_c
      )
    port map(
      reset_n_i => l_reset_n_s,
      clock_i => l_clock_s,
      freq_offset_ppb_i => l_ppb_s,
      rtc_clock_i => l_clock_s,
      sub_nanosecond_inc_o => l_inc_s
      );

  l_stepper : nsl_time.discipline.discipline_step_applier
    port map(
      reset_n_i => l_reset_n_s,
      clock_i => l_clock_s,
      reference_i => l_step_reference_s,
      sync_i => l_step_sync_s,
      valid_i => l_step_valid_s,
      rtc_clock_i => l_clock_s,
      timestamp_i => l_local_s,
      timestamp_o => l_step_time_s,
      timestamp_set_o => l_step_set_s
      );

  l_time_base : nsl_time.clock.clock_adjustable
    port map(
      clock_i => l_clock_s,
      reset_n_i => l_reset_n_s,
      sub_nanosecond_inc_i => l_inc_s,
      timestamp_i => l_step_time_s,
      timestamp_set_i => l_step_set_s,
      timestamp_o => l_local_s
      );

  -- Reference ticks: event k at true time k * period, strobed on the
  -- first local edge after the latency.
  l_ticker : process
    variable k : natural := 1;
    variable t : time;
  begin
    wait until l_reset_n_s = '1';
    loop
      t := k * l_tick_period_c;
      wait for t + l_latency_c - now;
      wait until rising_edge(l_clock_s);
      l_reference_s <= ts(l_epoch_c + t / 1 sec,
                          (t - (t / 1 sec) * 1 sec) / 1 ns);
      l_tick_s <= '1';
      wait until rising_edge(l_clock_s);
      l_tick_s <= '0';
      k := k + 1;
    end loop;
  end process;

  l_check : process
    variable steps, measurements : natural := 0;
    variable worst : integer := 0;
    variable ppb_min, ppb_max : integer;
  begin
    wait until l_reset_n_s = '1';
    loop
      wait until rising_edge(l_clock_s);
      if l_step_valid_s = '1' then
        steps := steps + 1;
        log_info("loop", "step to " & image(l_step_reference_s)
                 & " at " & time'image(now));
      end if;
      if l_offset_valid_s = '1' then
        measurements := measurements + 1;
        if measurements = l_settle_count_c then
          ppb_min := to_integer(l_ppb_s);
          ppb_max := ppb_min;
        elsif measurements > l_settle_count_c then
          if abs(to_integer(l_offset_s)) > abs(worst) then
            worst := to_integer(l_offset_s);
          end if;
          if to_integer(l_ppb_s) < ppb_min then ppb_min := to_integer(l_ppb_s); end if;
          if to_integer(l_ppb_s) > ppb_max then ppb_max := to_integer(l_ppb_s); end if;
        end if;
        exit when measurements = l_settle_count_c + l_check_count_c;
      end if;
    end loop;

    log_info("loop", integer'image(steps) & " step(s), worst settled offset "
             & integer'image(worst) & " ns, frequency "
             & integer'image(ppb_min) & " .. " & integer'image(ppb_max) & " ppb");

    assert steps = 1 report "expected exactly one step" severity failure;
    assert abs(worst) <= 300 report "settled offset too large" severity failure;
    -- Local oscillator 30 ppm fast: the servo slows it down by as much.
    assert ppb_min >= -30500 and ppb_max <= -29500
      report "frequency correction off" severity failure;

    done_s(1) <= '1';
    wait;
  end process;

  driver : nsl_simulation.driver.simulation_driver
    generic map(
      clock_count => 2,
      reset_count => 2,
      done_count => done_s'length
      )
    port map(
      clock_period(0) => 10 us,
      clock_period(1) => l_clock_period_c,
      reset_duration(0) => 35 us,
      reset_duration(1) => 35 us,
      reset_n_o(0) => u_reset_n_s,
      reset_n_o(1) => l_reset_n_s,
      clock_o(0) => u_clock_s,
      clock_o(1) => l_clock_s,
      done_i => done_s
      );

end;
