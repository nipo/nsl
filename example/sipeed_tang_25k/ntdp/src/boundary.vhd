library ieee;
use ieee.std_logic_1164.all;

library nsl_clocking, nsl_digilent, nsl_sipeed, nsl_event, nsl_time, work;
use nsl_time.timestamp.all;

-- NTDP sender and receiver on one Tang 25K, looped through a jumper
-- between J3 pins 9 and 10.
--
-- The sender runs off the board 50 MHz crystal (PLL to 100 MHz), the
-- receiver off the FPGA internal oscillator (105 MHz nominal, loose
-- tolerance), so the two time bases are fully independent.
entity boundary is
  port (
    clk_i     : in std_logic;
    s_i       : in std_logic_vector(1 to 2);
    j3_low_io : inout std_logic_vector(1 to 10);
    j4_io     : inout nsl_digilent.pmod.pmod_double_t;
    j5_io     : inout nsl_digilent.pmod.pmod_double_t;
    j6_io     : inout nsl_digilent.pmod.pmod_double_t
    );
end entity;

architecture arch of boundary is

  constant board_hz_c : natural := 50_000_000;
  constant tx_hz_c    : natural := 100_000_000;
  constant rx_hz_c    : natural := 105_000_000;
  constant bit_rate_c : natural := 5_000_000;

  constant pps_pulse_sec_c   : real := 0.010;
  constant tick_pulse_sec_c  : real := 100.0e-9;
  constant error_pulse_sec_c : real := 0.050;

  signal board_clock_s, startup_n_s, board_reset_n_s : std_ulogic;
  signal tx_pll_reset_n_s, tx_clock_s, tx_reset_n_s : std_ulogic;
  signal rx_osc_s, rx_clock_s, rx_startup_n_s, rx_reset_async_n_s, rx_reset_n_s : std_ulogic;

  signal tx_time_s, rx_time_s : timestamp_t;
  signal tx_pps_s, rx_pps_s, tx_tick_s, rx_tick_s : std_ulogic;
  signal tx_pps_pulse_s, rx_pps_pulse_s : std_ulogic;
  signal rx_synced_s, rx_locked_s, rx_error_s, rx_error_pulse_s : std_ulogic;
  signal led_s : std_ulogic_vector(1 to 8);

begin

  -- Sender clock and reset. S2 resets the sender.
  board_buf : nsl_clocking.distribution.clock_buffer
    port map(
      clock_i => clk_i,
      clock_o => board_clock_s
      );

  board_startup : nsl_clocking.reset.reset_at_startup
    port map(
      clock_i   => board_clock_s,
      reset_n_o => startup_n_s
      );

  board_reset_sync : nsl_clocking.async.async_edge
    port map(
      clock_i => board_clock_s,
      data_i  => startup_n_s,
      data_o  => board_reset_n_s
      );

  tx_pll_reset_n_s <= board_reset_n_s and not s_i(2);

  tx_pll : nsl_clocking.pll.pll_basic
    generic map(
      input_hz_c  => board_hz_c,
      output_hz_c => tx_hz_c
      )
    port map(
      clock_i   => board_clock_s,
      reset_n_i => tx_pll_reset_n_s,
      clock_o   => tx_clock_s,
      locked_o  => open
      );

  tx_reset_sync : nsl_clocking.async.async_edge
    port map(
      clock_i => tx_clock_s,
      data_i  => tx_pll_reset_n_s,
      data_o  => tx_reset_n_s
      );

  -- Receiver clock and reset. S1 resets the receiver.
  rx_osc : nsl_clocking.oscillator.clock_internal
    port map(
      clock_o => rx_osc_s
      );

  rx_buf : nsl_clocking.distribution.clock_buffer
    port map(
      clock_i => rx_osc_s,
      clock_o => rx_clock_s
      );

  rx_startup : nsl_clocking.reset.reset_at_startup
    port map(
      clock_i   => rx_clock_s,
      reset_n_o => rx_startup_n_s
      );

  rx_reset_async_n_s <= rx_startup_n_s and not s_i(1);

  rx_reset_sync : nsl_clocking.async.async_edge
    port map(
      clock_i => rx_clock_s,
      data_i  => rx_reset_async_n_s,
      data_o  => rx_reset_n_s
      );

  sender : entity work.ntdp_demo_sender
    generic map(
      clock_i_hz_c => tx_hz_c,
      bit_rate_c   => bit_rate_c
      )
    port map(
      clock_i     => tx_clock_s,
      reset_n_i   => tx_reset_n_s,
      timestamp_o => tx_time_s,
      pps_o       => tx_pps_s,
      tick_o      => tx_tick_s,
      ntdp_o      => j3_low_io(9)
      );

  j3_low_io(10) <= 'Z';

  receiver : entity work.ntdp_demo_receiver
    generic map(
      clock_i_hz_c => rx_hz_c,
      bit_rate_c   => bit_rate_c
      )
    port map(
      clock_i       => rx_clock_s,
      reset_n_i     => rx_reset_n_s,
      ntdp_i        => j3_low_io(10),
      timestamp_o   => rx_time_s,
      pps_o         => rx_pps_s,
      tick_o        => rx_tick_s,
      synced_o      => rx_synced_s,
      locked_o      => rx_locked_s,
      frame_error_o => rx_error_s
      );

  -- Pulse stretchers for scope and LEDs.
  tx_pps_pulse : nsl_event.tick.tick_pulse
    generic map(clock_hz_c => tx_hz_c, assert_sec_c => pps_pulse_sec_c)
    port map(clock_i => tx_clock_s, reset_n_i => tx_reset_n_s,
             tick_i => tx_pps_s, pulse_o => tx_pps_pulse_s);

  rx_pps_pulse : nsl_event.tick.tick_pulse
    generic map(clock_hz_c => rx_hz_c, assert_sec_c => pps_pulse_sec_c)
    port map(clock_i => rx_clock_s, reset_n_i => rx_reset_n_s,
             tick_i => rx_pps_s, pulse_o => rx_pps_pulse_s);

  tx_tick_pulse : nsl_event.tick.tick_pulse
    generic map(clock_hz_c => tx_hz_c, assert_sec_c => tick_pulse_sec_c)
    port map(clock_i => tx_clock_s, reset_n_i => tx_reset_n_s,
             tick_i => tx_tick_s, pulse_o => j3_low_io(5));

  rx_tick_pulse : nsl_event.tick.tick_pulse
    generic map(clock_hz_c => rx_hz_c, assert_sec_c => tick_pulse_sec_c)
    port map(clock_i => rx_clock_s, reset_n_i => rx_reset_n_s,
             tick_i => rx_tick_s, pulse_o => j3_low_io(3));

  rx_error_pulse : nsl_event.tick.tick_pulse
    generic map(clock_hz_c => rx_hz_c, assert_sec_c => error_pulse_sec_c)
    port map(clock_i => rx_clock_s, reset_n_i => rx_reset_n_s,
             tick_i => rx_error_s, pulse_o => rx_error_pulse_s);

  j3_low_io(1) <= '0';
  j3_low_io(2) <= '0';
  j3_low_io(4) <= '1';
  j3_low_io(6) <= rx_locked_s;
  j3_low_io(7) <= tx_pps_pulse_s;
  j3_low_io(8) <= rx_pps_pulse_s;

  led_s(1) <= tx_pps_pulse_s;
  led_s(2) <= rx_pps_pulse_s;
  led_s(3) <= rx_synced_s;
  led_s(4) <= rx_locked_s;
  led_s(5) <= rx_error_pulse_s;
  led_s(6 to 8) <= (others => '0');

  leds : nsl_sipeed.pmod_8xled.pmod_8xled_driver
    port map(
      led_i   => led_s,
      pmod_io => j4_io
      );

  sender_second : nsl_sipeed.pmod_dtx2.pmod_dtx2_hex
    generic map(clock_i_hz_c => tx_hz_c)
    port map(clock_i => tx_clock_s, reset_n_i => tx_reset_n_s,
             value_i => tx_time_s.second(7 downto 0), pmod_io => j5_io);

  receiver_second : nsl_sipeed.pmod_dtx2.pmod_dtx2_hex
    generic map(clock_i_hz_c => rx_hz_c)
    port map(clock_i => rx_clock_s, reset_n_i => rx_reset_n_s,
             value_i => rx_time_s.second(7 downto 0), pmod_io => j6_io);

end architecture;
