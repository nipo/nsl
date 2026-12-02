library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library work, nsl_clocking, nsl_simulation, nsl_time;
use nsl_time.timestamp.all;
use nsl_simulation.logging.all;
use nsl_simulation.driver.all;

-- Demo sender and receivers, receivers running off oscillators a few
-- percent away from nominal (as an FPGA internal oscillator may be).
-- After convergence, receiver time must track sender time and both
-- PPS must coincide.
entity tb is
end tb;

architecture arch of tb is

  constant bit_rate_c : natural := 5_000_000;
  constant tx_hz_c : natural := 100_000_000;
  constant rx_hz_c : natural := 105_000_000;
  constant link_delay_c : time := 20 ns;

  constant rx_count_c : natural := 2;
  constant rx_period_c : time_vector(0 to rx_count_c-1) := (
    1 sec / rx_hz_c * 103 / 100,   -- 3% slow
    1 sec / rx_hz_c * 96 / 100     -- 4% fast
    );

  -- Second boundary at 6 ms.
  constant initial_c : timestamp_t := (
    abs_change => '0', second => to_unsigned(41, 32),
    nanosecond => to_unsigned(994_000_000, 30));

  constant check_from_c : time := 4 ms;
  constant check_until_c : time := 8 ms;
  constant max_error_c : time := 30 ns;

  signal s_clk : std_ulogic_vector(0 to rx_count_c);
  signal s_resetn_async : std_ulogic;
  signal s_resetn : std_ulogic_vector(0 to rx_count_c);
  signal s_done : std_ulogic_vector(0 to rx_count_c-1) := (others => '0');

  signal s_tx_time : timestamp_t;
  signal s_tx_pps, s_tx_ntdp, s_line : std_ulogic;
  signal s_tx_pps_at : time := 0 ns;

  function to_ns(t : timestamp_t) return integer is
  begin
    -- Seconds modulo 2 is enough to compare close times.
    return to_integer(t.second(0 downto 0)) * 1_000_000_000
      + to_integer(t.nanosecond);
  end function;

begin

  resets : for i in s_clk'range generate
    rs : nsl_clocking.async.async_edge port map(
      data_i  => s_resetn_async,
      data_o  => s_resetn(i),
      clock_i => s_clk(i));
  end generate;

  sender : entity work.ntdp_demo_sender
    generic map(
      clock_i_hz_c => tx_hz_c,
      bit_rate_c   => bit_rate_c
      )
    port map(
      clock_i     => s_clk(rx_count_c),
      reset_n_i   => s_resetn(rx_count_c),
      initial_i   => initial_c,
      timestamp_o => s_tx_time,
      pps_o       => s_tx_pps,
      tick_o      => open,
      ntdp_o      => s_tx_ntdp
      );

  s_line <= transport s_tx_ntdp after link_delay_c;

  tx_pps_mon : process(s_clk(rx_count_c)) is
  begin
    if rising_edge(s_clk(rx_count_c)) and s_tx_pps = '1' then
      s_tx_pps_at <= now;
      log_info("tx", "PPS at " & time'image(now));
    end if;
  end process;

  receivers : for i in 0 to rx_count_c-1 generate
    signal rx_time : timestamp_t;
    signal rx_pps, rx_locked, rx_synced : std_ulogic;
  begin

    receiver : entity work.ntdp_demo_receiver
      generic map(
        clock_i_hz_c    => rx_hz_c,
        bit_rate_c      => bit_rate_c,
        link_delay_ns_c => link_delay_c / 1 ns
        )
      port map(
        clock_i       => s_clk(i),
        reset_n_i     => s_resetn(i),
        ntdp_i        => s_line,
        timestamp_o   => rx_time,
        pps_o         => rx_pps,
        tick_o        => open,
        synced_o      => rx_synced,
        locked_o      => rx_locked,
        frame_error_o => open
        );

    checker : process(s_clk(i)) is
      constant ctx : string := "rx" & integer'image(i);
      variable diff, worst : integer := 0;
      variable first_lock : boolean := true;
      variable pps_seen : boolean := false;
      variable pps_delta : time;
    begin
      if rising_edge(s_clk(i)) and s_done(i) = '0' then
        if rx_locked = '1' and first_lock then
          log_info(ctx, "locked at " & time'image(now));
          first_lock := false;
        end if;

        if rx_pps = '1' and now > 1 ms then
          pps_delta := now - s_tx_pps_at;
          log_info(ctx, "PPS at " & time'image(now) & ", "
                   & time'image(pps_delta) & " after sender");
          assert pps_delta <= max_error_c
            report ctx & ": PPS too far from sender" severity failure;
          pps_seen := true;
        end if;

        if now >= check_from_c then
          assert rx_locked = '1' report ctx & ": not locked" severity failure;

          diff := to_ns(rx_time) - to_ns(s_tx_time);
          -- Seconds are taken modulo 2.
          if diff > 1_000_000_000 then
            diff := diff - 2_000_000_000;
          elsif diff < -1_000_000_000 then
            diff := diff + 2_000_000_000;
          end if;
          if abs(diff) > abs(worst) then
            worst := diff;
          end if;
          assert abs(diff) * 1 ns <= max_error_c
            report ctx & ": time error " & integer'image(diff) & " ns"
            severity failure;
        end if;

        if now >= check_until_c then
          assert pps_seen report ctx & ": no PPS" severity failure;
          log_info(ctx, "worst time error " & integer'image(worst) & " ns");
          s_done(i) <= '1';
        end if;
      end if;
    end process;
  end generate;

  driver : nsl_simulation.driver.simulation_driver
    generic map(
      clock_count => rx_count_c + 1,
      reset_count => 1,
      done_count  => rx_count_c
      )
    port map(
      clock_period(0 to rx_count_c-1) => rx_period_c,
      clock_period(rx_count_c) => 1 sec / tx_hz_c,
      reset_duration(0) => 100 ns,
      reset_n_o(0)      => s_resetn_async,
      clock_o           => s_clk,
      done_i            => s_done
      );

end;
