library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

library nsl_ntdp, nsl_data, nsl_clocking, nsl_simulation, nsl_time;
use nsl_ntdp.ntdp.all;
use nsl_ntdp.transport_bmc.all;
use nsl_ntdp.transceiver.all;
use nsl_data.bytestream.all;
use nsl_data.text.all;
use nsl_time.timestamp.all;
use nsl_simulation.logging.all;
use nsl_simulation.driver.all;

-- One NTDP sender, several receivers with different clocks and line
-- conditions. Every timed tick is checked against the sender time at
-- its own tick edge.
entity tb is
end tb;

architecture arch of tb is

  constant bit_rate_c   : natural := 5_000_000;
  constant ui_c         : time := 1 sec / (2 * bit_rate_c);
  constant tx_hz_c      : natural := 100_000_000;
  constant tx_period_c  : time := 10 ns;
  constant link_delay_c : time := 37 ns;
  -- Timed ticks each receiver must get.
  constant timed_target_c : natural := 40;

  constant rx_count_c : natural := 7;
  type nat_vector is array(natural range <>) of natural;
  type bool_vector is array(natural range <>) of boolean;

  constant rx_hz_c : nat_vector(0 to rx_count_c-1) := (
    100_000_000, 100_000_000, 100_000_000, 80_000_000, 100_000_000, 100_000_000, 80_000_000);
  constant rx_period_c : time_vector(0 to rx_count_c-1) := (
    10.00001 ns,  -- 1 ppm, phase drifts against TX
    9.9985 ns,    -- +150 ppm
    10.0015 ns,   -- -150 ppm
    12.5 ns,      -- 80 MHz
    10.0003 ns,   -- inverted line
    9.9993 ns,    -- glitches
    12.49919 ns   -- 65 ppm, jittered line
    );
  constant rx_inverted_c : bool_vector(0 to rx_count_c-1) := (
    false, false, false, false, true, false, false);
  constant rx_glitched_c : bool_vector(0 to rx_count_c-1) := (
    false, false, false, false, false, true, false);
  -- Random delay added to each line edge.
  constant rx_jitter_c : time_vector(0 to rx_count_c-1) := (
    0 ns, 0 ns, 0 ns, 0 ns, 0 ns, 0 ns, 2 ns);

  signal s_clk : std_ulogic_vector(0 to rx_count_c);
  signal s_resetn_async : std_ulogic;
  signal s_resetn : std_ulogic_vector(0 to rx_count_c);
  signal s_done : std_ulogic_vector(0 to rx_count_c-1) := (others => '0');

  -- TX side
  alias tx_clk : std_ulogic is s_clk(rx_count_c);
  alias tx_resetn : std_ulogic is s_resetn(rx_count_c);
  signal s_tx_time : timestamp_t := (
    abs_change => '0', second => x"65a1b2c3", nanosecond => to_unsigned(999_500_000, 30));
  signal s_tx_data, s_tx_tick, s_tx_sb_ready : std_ulogic;
  signal s_sb_count : natural range 0 to 255 := 0;
  signal s_tx_sideband : frame_sideband_t;
  signal s_tx_sideband_length : frame_sideband_length_t;

  -- Sender records, indexed by sequence.
  type ts_array_t is array(0 to 255) of timestamp_t;
  type time_array_t is array(0 to 255) of time;
  signal s_tx_tick_ts : ts_array_t;
  signal s_tx_tick_at : time_array_t;

  signal s_line : std_ulogic;
  signal s_glitch : std_ulogic := '0';

  function sideband_of(seq : natural) return frame_sideband_t is
    variable r : frame_sideband_t := (others => x"00");
  begin
    for k in 0 to (seq mod 16) - 1 loop
      r(k) := to_byte((seq * 7 + k) mod 256);
    end loop;
    return r;
  end function;

begin

  resets : for i in s_clk'range generate
    rs : nsl_clocking.async.async_edge port map(
      data_i  => s_resetn_async,
      data_o  => s_resetn(i),
      clock_i => s_clk(i));
  end generate;

  -- Sender time: exactly 10 ns per TX clock cycle.
  tx_time : process(tx_clk) is
  begin
    if rising_edge(tx_clk) then
      if s_tx_time.nanosecond >= 1_000_000_000 - 10 then
        s_tx_time.nanosecond <= s_tx_time.nanosecond + 10 - 1_000_000_000;
        s_tx_time.second <= s_tx_time.second + 1;
      else
        s_tx_time.nanosecond <= s_tx_time.nanosecond + 10;
      end if;
    end if;
  end process;

  s_tx_sideband <= sideband_of(s_sb_count);
  s_tx_sideband_length <= s_sb_count mod 16;

  tx_records : process(tx_clk) is
    variable index : natural range 0 to 255 := 0;
  begin
    if rising_edge(tx_clk) then
      if tx_resetn = '0' then
        index := 0;
        s_sb_count <= 0;
      else
        if s_tx_sb_ready = '1' then
          s_sb_count <= (s_sb_count + 1) mod 256;
        end if;
        if s_tx_tick = '1' then
          s_tx_tick_ts(index) <= s_tx_time;
          s_tx_tick_at(index) <= now;
          index := (index + 1) mod 256;
        end if;
      end if;
    end if;
  end process;

  tx : nsl_ntdp.transceiver.ntdp_tx
    generic map(
      clock_i_hz_c => tx_hz_c,
      bit_rate_c   => bit_rate_c
      )
    port map(
      clock_i           => tx_clk,
      reset_n_i         => tx_resetn,
      timestamp_i       => s_tx_time,
      time_valid_i      => '1',
      sideband_i        => s_tx_sideband,
      sideband_length_i => s_tx_sideband_length,
      sideband_ready_o  => s_tx_sb_ready,
      tick_o            => s_tx_tick,
      data_o            => s_tx_data
      );

  s_line <= transport s_tx_data after link_delay_c;

  glitcher : process
  begin
    wait for 1200 us;
    s_glitch <= '1', '0' after 30 ns;
    wait for 333 us;
    s_glitch <= '1', '0' after 60 ns;
    wait for 100 us;
    s_glitch <= '1', '0' after 20 ns;
    wait;
  end process;

  receivers : for i in 0 to rx_count_c-1 generate
    signal rx_data, rx_line, rx_tick, rx_frame_valid, rx_synced, rx_error : std_ulogic;
    signal rx_frame : frame_t;
    signal rx_ts : timestamp_t;
  begin

    rx_line <= s_line xor s_glitch when rx_glitched_c(i)
               else not s_line when rx_inverted_c(i)
               else s_line;

    jitter : process
      variable seed1, seed2 : positive := 42 + i;
      variable x : real;
    begin
      wait on rx_line;
      uniform(seed1, seed2, x);
      rx_data <= transport rx_line after x * rx_jitter_c(i);
    end process;

    rx : nsl_ntdp.transceiver.ntdp_rx
      generic map(
        clock_i_hz_c => rx_hz_c(i),
        bit_rate_c   => bit_rate_c
        )
      port map(
        clock_i       => s_clk(i),
        reset_n_i     => s_resetn(i),
        data_i        => rx_data,
        tick_o        => rx_tick,
        frame_valid_o => rx_frame_valid,
        frame_o       => rx_frame,
        timestamp_o   => rx_ts,
        synced_o      => rx_synced,
        frame_error_o => rx_error
        );

    checker : process(s_clk(i)) is
      constant ctx : string := "rx" & integer'image(i);
      variable ticks, timed, untimed_after_lock, errors : natural := 0;
      variable locked : boolean := false;
      variable last_seq : natural range 0 to 255;
      variable seq : natural range 0 to 255;
      variable latency, lat_min, lat_max : time;
      variable expected : timestamp_t;
      variable sb : frame_sideband_t;
    begin
      if rising_edge(s_clk(i)) and s_done(i) = '0' then
        if rx_error = '1' then
          errors := errors + 1;
        end if;

        if rx_tick = '1' then
          ticks := ticks + 1;

          if rx_frame_valid = '0' then
            assert locked or ticks <= 4
              report ctx & ": too many ticks before lock" severity failure;
            if locked then
              untimed_after_lock := untimed_after_lock + 1;
              assert rx_glitched_c(i)
                report ctx & ": untimed tick after lock"
                severity failure;
            end if;
          else
            seq := to_integer(rx_frame.sequence);
            expected := s_tx_tick_ts(seq);
            latency := now - s_tx_tick_at(seq);

            assert rx_frame.time_valid = '1'
              report ctx & ": time not valid" severity failure;
            assert rx_ts.second = expected.second
              and rx_ts.nanosecond = expected.nanosecond
              report ctx & ": seq " & integer'image(seq)
              & " timestamp " & to_string(rx_ts.second) & "." & to_string(to_integer(rx_ts.nanosecond))
              & " expected " & to_string(expected.second) & "." & to_string(to_integer(expected.nanosecond))
              severity failure;
            assert latency > 0 ns and latency < 2 us
              report ctx & ": tick latency " & time'image(latency)
              severity failure;

            sb := sideband_of(seq);
            assert rx_frame.sideband_length = seq mod 16
              and rx_frame.sideband = sb
              report ctx & ": sideband mismatch at seq " & integer'image(seq)
              severity failure;

            if locked and not rx_glitched_c(i) then
              assert seq = (last_seq + 1) mod 256
                report ctx & ": sequence jump " & integer'image(last_seq)
                & " -> " & integer'image(seq)
                severity failure;
            end if;

            assert (rx_ts.abs_change = '1') = (not locked or untimed_after_lock > 0)
              or rx_glitched_c(i)
              report ctx & ": unexpected abs_change" severity failure;

            if not locked then
              log_info(ctx, "first timed tick at " & time'image(now)
                       & ", seq " & integer'image(seq));
              lat_min := latency;
              lat_max := latency;
            end if;
            if latency < lat_min then lat_min := latency; end if;
            if latency > lat_max then lat_max := latency; end if;

            locked := true;
            last_seq := seq;
            timed := timed + 1;

            if timed = timed_target_c then
              log_info(ctx, integer'image(timed) & " timed / "
                       & integer'image(ticks) & " ticks, "
                       & integer'image(errors) & " frame errors, "
                       & integer'image(untimed_after_lock) & " untimed after lock, "
                       & "latency " & time'image(lat_min) & " .. " & time'image(lat_max));
              -- Latency: link delay + 7 UI + (UI in RX cycles + 5) RX
              -- cycles, plus up to one RX cycle of edge quantization
              -- and the line jitter. Both ends are stamped at the end
              -- of the cycle showing their event: one RX cycle more,
              -- one TX cycle less.
              assert lat_min >= link_delay_c + ui_c * 7 - tx_period_c
                + (rx_hz_c(i) / (2 * bit_rate_c) + 6) * rx_period_c(i)
                and lat_max <= link_delay_c + ui_c * 7 - tx_period_c
                + (rx_hz_c(i) / (2 * bit_rate_c) + 7) * rx_period_c(i)
                + rx_jitter_c(i)
                report ctx & ": latency out of expected range"
                severity failure;
              assert lat_max - lat_min <= rx_period_c(i) + rx_jitter_c(i)
                report ctx & ": latency jitter too large"
                severity failure;
              if rx_glitched_c(i) then
                assert errors > 0 report ctx & ": glitches not seen" severity failure;
              end if;
              s_done(i) <= '1';
            end if;
          end if;
        end if;
      end if;
    end process;
  end generate;

  watchdog : process
  begin
    wait for 5 ms;
    assert false report "timeout, done = " & to_string(s_done) severity failure;
    wait;
  end process;

  driver : nsl_simulation.driver.simulation_driver
    generic map(
      clock_count => rx_count_c + 1,
      reset_count => 1,
      done_count  => rx_count_c
      )
    port map(
      clock_period(0 to rx_count_c-1) => rx_period_c,
      clock_period(rx_count_c) => tx_period_c,
      reset_duration(0) => 100 ns,
      reset_n_o(0)      => s_resetn_async,
      clock_o           => s_clk,
      done_i            => s_done
      );

end;
