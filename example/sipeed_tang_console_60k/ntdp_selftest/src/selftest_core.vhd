library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_clocking, nsl_time, work;
use nsl_time.timestamp.all;
use nsl_time.discipline.all;
use work.selftest.all;

-- NTDP self-test core: sender, receiver and controller in three
-- unrelated clock domains, the NTDP line crossing from the sender to
-- the receiver through fault injection.
--
-- Each domain's reset is the asynchronous *_reset_n_i (e.g. its PLL
-- lock) and the controller's request for it, released synchronously
-- in the domain.
entity selftest_core is
  generic(
    tx_clock_hz_c : natural;
    rx_clock_hz_c : natural;
    ctl_clock_hz_c : natural;
    bit_rate_c : natural;
    average_l2_c : natural := 14;
    kp_l2_c : natural := 1;
    ki_l2_c : natural := 4;
    step_threshold_ns_c : natural := 100_000;
    lock_threshold_ns_c : natural := 1_000
    );
  port(
    tx_clock_i   : in std_ulogic;
    tx_reset_n_i : in std_ulogic;
    rx_clock_i   : in std_ulogic;
    rx_reset_n_i : in std_ulogic;
    ctl_clock_i  : in std_ulogic;
    ctl_reset_n_i : in std_ulogic;

    -- Sender time at reset, sender domain.
    tx_initial_i : in timestamp_t := timestamp_zero_c;

    -- Controller domain commands: strobes, except line levels.
    reset_tx_i    : in std_ulogic := '0';
    reset_rx_i    : in std_ulogic := '0';
    line_cut_i    : in std_ulogic := '0';
    line_invert_i : in std_ulogic := '0';
    line_glitch_i : in std_ulogic := '0';

    status_o : out status_t;

    -- Observation, in their own domains.
    tx_time_o   : out timestamp_t;
    tx_pps_o    : out std_ulogic;
    rx_time_o   : out timestamp_t;
    rx_pps_o    : out std_ulogic;
    rx_locked_o : out std_ulogic;
    line_o      : out std_ulogic
    );
end entity;

architecture beh of selftest_core is

  signal tx_req_n_s, rx_req_n_s : std_ulogic;
  signal tx_rst_async_n_s, rx_rst_async_n_s : std_ulogic;
  signal tx_rst_n_s, rx_rst_n_s, ctl_rst_n_s : std_ulogic;

  signal tx_time_s, rx_time_s : timestamp_t;
  signal tx_pps_s, rx_pps_s, tx_line_s, rx_line_s : std_ulogic;

  signal rx_tick_s, rx_timed_s, rx_frame_error_s, rx_step_s, rx_seq_gap_s : std_ulogic;
  signal rx_sample_s, rx_offset_s : timestamp_nanosecond_offset_t;
  signal rx_sample_valid_s, rx_offset_valid_s : std_ulogic;
  signal rx_ppb_s : frequency_ppb_t;
  signal rx_synced_s, rx_locked_s : std_ulogic;

begin

  ctl_reset : nsl_clocking.async.async_edge
    port map(
      clock_i => ctl_clock_i,
      data_i  => ctl_reset_n_i,
      data_o  => ctl_rst_n_s
      );

  tx_rst_async_n_s <= tx_reset_n_i and tx_req_n_s;
  tx_reset : nsl_clocking.async.async_edge
    port map(
      clock_i => tx_clock_i,
      data_i  => tx_rst_async_n_s,
      data_o  => tx_rst_n_s
      );

  rx_rst_async_n_s <= rx_reset_n_i and rx_req_n_s;
  rx_reset : nsl_clocking.async.async_edge
    port map(
      clock_i => rx_clock_i,
      data_i  => rx_rst_async_n_s,
      data_o  => rx_rst_n_s
      );

  sender : entity work.selftest_sender
    generic map(
      clock_hz_c => tx_clock_hz_c,
      bit_rate_c => bit_rate_c
      )
    port map(
      clock_i     => tx_clock_i,
      reset_n_i   => tx_rst_n_s,
      initial_i   => tx_initial_i,
      timestamp_o => tx_time_s,
      pps_o       => tx_pps_s,
      ntdp_o      => tx_line_s
      );

  fault : entity work.selftest_line_fault
    generic map(
      glitch_cycles_c => (ctl_clock_hz_c / bit_rate_c + 1) * 4
      )
    port map(
      clock_i   => ctl_clock_i,
      reset_n_i => ctl_rst_n_s,
      cut_i     => line_cut_i,
      invert_i  => line_invert_i,
      glitch_i  => line_glitch_i,
      line_i    => tx_line_s,
      line_o    => rx_line_s
      );

  receiver : entity work.selftest_receiver
    generic map(
      clock_hz_c          => rx_clock_hz_c,
      bit_rate_c          => bit_rate_c,
      average_l2_c        => average_l2_c,
      kp_l2_c             => kp_l2_c,
      ki_l2_c             => ki_l2_c,
      step_threshold_ns_c => step_threshold_ns_c,
      lock_threshold_ns_c => lock_threshold_ns_c
      )
    port map(
      clock_i        => rx_clock_i,
      reset_n_i      => rx_rst_n_s,
      ntdp_i         => rx_line_s,
      timestamp_o    => rx_time_s,
      pps_o          => rx_pps_s,
      tick_o         => rx_tick_s,
      timed_o        => rx_timed_s,
      frame_error_o  => rx_frame_error_s,
      step_o         => rx_step_s,
      seq_gap_o      => rx_seq_gap_s,
      sample_o       => rx_sample_s,
      sample_valid_o => rx_sample_valid_s,
      offset_o       => rx_offset_s,
      offset_valid_o => rx_offset_valid_s,
      ppb_o          => rx_ppb_s,
      synced_o       => rx_synced_s,
      locked_o       => rx_locked_s
      );

  controller : entity work.selftest_controller
    port map(
      ctl_clock_i       => ctl_clock_i,
      ctl_reset_n_i     => ctl_rst_n_s,
      tx_clock_i        => tx_clock_i,
      tx_reset_n_i      => tx_rst_n_s,
      tx_time_i         => tx_time_s,
      tx_pps_i          => tx_pps_s,
      rx_clock_i        => rx_clock_i,
      rx_reset_n_i      => rx_rst_n_s,
      rx_time_i         => rx_time_s,
      rx_pps_i          => rx_pps_s,
      rx_tick_i         => rx_tick_s,
      rx_timed_i        => rx_timed_s,
      rx_frame_error_i  => rx_frame_error_s,
      rx_step_i         => rx_step_s,
      rx_seq_gap_i      => rx_seq_gap_s,
      rx_sample_i       => rx_sample_s,
      rx_sample_valid_i => rx_sample_valid_s,
      rx_offset_i       => rx_offset_s,
      rx_offset_valid_i => rx_offset_valid_s,
      rx_ppb_i          => rx_ppb_s,
      rx_synced_i       => rx_synced_s,
      rx_locked_i       => rx_locked_s,
      reset_tx_i        => reset_tx_i,
      reset_rx_i        => reset_rx_i,
      tx_reset_req_n_o  => tx_req_n_s,
      rx_reset_req_n_o  => rx_req_n_s,
      status_o          => status_o
      );

  tx_time_o <= tx_time_s;
  tx_pps_o <= tx_pps_s;
  rx_time_o <= rx_time_s;
  rx_pps_o <= rx_pps_s;
  rx_locked_o <= rx_locked_s;
  line_o <= rx_line_s;

end architecture;
