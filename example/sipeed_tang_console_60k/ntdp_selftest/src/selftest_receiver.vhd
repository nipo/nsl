library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

library nsl_math, nsl_ntdp, nsl_time;
use nsl_math.fixed.all;
use nsl_ntdp.ntdp.all;
use nsl_time.timestamp.all;
use nsl_time.discipline.all;

-- Receiver domain: a local time base disciplined from NTDP ticks.
--
-- NTDP only tells when each tick happened; the generic nsl_time
-- discipline chain does the steering:
--
--   ntdp_rx -> discipline_tick_source -> discipline_pi_servo
--     -> discipline_clock_driver -> clock_adjustable -> pps_ticker
--   discipline_tick_source -> discipline_step_applier -^
entity selftest_receiver is
  generic(
    clock_hz_c : natural;
    bit_rate_c : natural;
    -- Propagation delay from sender output to receiver input.
    link_delay_ns_c : natural := 0;
    -- Ticks averaged per servo measurement, log2.  14 gives a
    -- measurement every 0.84 s at the NTDP tick rate.
    average_l2_c : natural := 14;
    kp_l2_c : natural := 1;
    ki_l2_c : natural := 4;
    step_threshold_ns_c : natural := 100_000;
    -- locked_o when the last per-tick offset is within this.
    lock_threshold_ns_c : natural := 1_000
    );
  port(
    clock_i   : in std_ulogic;
    reset_n_i : in std_ulogic;

    ntdp_i : in std_ulogic;

    timestamp_o : out timestamp_t;
    pps_o       : out std_ulogic;

    -- Events, one cycle each.
    tick_o        : out std_ulogic;
    timed_o       : out std_ulogic;
    frame_error_o : out std_ulogic;
    step_o        : out std_ulogic;
    -- Timed tick whose frame sequence does not follow the previous
    -- timed one: frames were lost in between.
    seq_gap_o     : out std_ulogic;

    sample_o       : out timestamp_nanosecond_offset_t;
    sample_valid_o : out std_ulogic;
    offset_o       : out timestamp_nanosecond_offset_t;
    offset_valid_o : out std_ulogic;
    ppb_o          : out frequency_ppb_t;

    synced_o : out std_ulogic;
    locked_o : out std_ulogic
    );
end entity;

architecture beh of selftest_receiver is

  -- Tick edge on the sender output to ntdp_rx tick_o: link delay,
  -- 7 UI, then ceil(UI in cycles) + 5 cycles, plus up to one cycle of
  -- quantization, half on average (see transport_bmc.ntdp_bmc_rx).
  constant ui_cycles_c : natural
    := integer(ceil(real(clock_hz_c) / real(2 * bit_rate_c)));
  constant tick_delay_ns_c : natural := link_delay_ns_c + integer(round(
    7.0e9 / real(2 * bit_rate_c)
    + (real(ui_cycles_c) + 5.5) * 1.0e9 / real(clock_hz_c)));

  constant lock_threshold_c : timestamp_nanosecond_offset_t
    := to_signed(lock_threshold_ns_c, timestamp_nanosecond_offset_t'length);

  signal s_time, s_rx_ts, s_step_time, s_step_ref, s_step_sync : timestamp_t;
  signal s_step_set, s_step : std_ulogic;
  signal s_tick, s_frame_valid, s_synced, s_timed : std_ulogic;
  signal s_frame : frame_t;
  signal s_offset, s_sample : timestamp_nanosecond_offset_t;
  signal s_offset_valid, s_sample_valid : std_ulogic;
  signal s_ppb : frequency_ppb_t;
  signal s_inc : ufixed(4 downto -26);
  signal s_locked : std_ulogic;
  signal s_last_seq : frame_sequence_t;
  signal s_have_seq : boolean;
  signal s_seq_gap : std_ulogic;

begin

  rx : nsl_ntdp.transceiver.ntdp_rx
    generic map(
      clock_i_hz_c => clock_hz_c,
      bit_rate_c   => bit_rate_c
      )
    port map(
      clock_i       => clock_i,
      reset_n_i     => reset_n_i,
      data_i        => ntdp_i,
      tick_o        => s_tick,
      frame_valid_o => s_frame_valid,
      frame_o       => s_frame,
      timestamp_o   => s_rx_ts,
      synced_o      => s_synced,
      frame_error_o => frame_error_o
      );

  s_timed <= s_tick and s_frame_valid and s_frame.time_valid;

  source : nsl_time.discipline.discipline_tick_source
    generic map(
      average_l2_c        => average_l2_c,
      step_threshold_ns_c => step_threshold_ns_c,
      input_delay_ns_c    => tick_delay_ns_c
      )
    port map(
      clock_i          => clock_i,
      reset_n_i        => reset_n_i,
      tick_i           => s_timed,
      reference_i      => s_rx_ts,
      timestamp_i      => s_time,
      offset_o         => s_offset,
      offset_valid_o   => s_offset_valid,
      sample_o         => s_sample,
      sample_valid_o   => s_sample_valid,
      step_reference_o => s_step_ref,
      step_sync_o      => s_step_sync,
      step_valid_o     => s_step
      );

  servo : nsl_time.discipline.discipline_pi_servo
    generic map(
      kp_l2_c => kp_l2_c,
      ki_l2_c => ki_l2_c
      )
    port map(
      clock_i           => clock_i,
      reset_n_i         => reset_n_i,
      offset_i          => s_offset,
      offset_valid_i    => s_offset_valid,
      freq_offset_ppb_o => s_ppb
      );

  driver : nsl_time.discipline.discipline_clock_driver
    generic map(
      clock_hz_c => clock_hz_c
      )
    port map(
      reset_n_i            => reset_n_i,
      clock_i              => clock_i,
      freq_offset_ppb_i    => s_ppb,
      rtc_clock_i          => clock_i,
      sub_nanosecond_inc_o => s_inc
      );

  stepper : nsl_time.discipline.discipline_step_applier
    port map(
      reset_n_i       => reset_n_i,
      clock_i         => clock_i,
      reference_i     => s_step_ref,
      sync_i          => s_step_sync,
      valid_i         => s_step,
      rtc_clock_i     => clock_i,
      timestamp_i     => s_time,
      timestamp_o     => s_step_time,
      timestamp_set_o => s_step_set
      );

  time_base : nsl_time.clock.clock_adjustable
    port map(
      clock_i              => clock_i,
      reset_n_i            => reset_n_i,
      sub_nanosecond_inc_i => s_inc,
      timestamp_i          => s_step_time,
      timestamp_set_i      => s_step_set,
      timestamp_o          => s_time
      );

  pps : nsl_time.pps.pps_ticker
    port map(
      clock_i     => clock_i,
      reset_n_i   => reset_n_i,
      reference_i => s_time,
      tick_o      => pps_o
      );

  lock : process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      if s_synced = '0' or s_step = '1' then
        s_locked <= '0';
      elsif s_sample_valid = '1' then
        if s_sample <= lock_threshold_c and s_sample >= -lock_threshold_c then
          s_locked <= '1';
        else
          s_locked <= '0';
        end if;
      end if;
    end if;
    if reset_n_i = '0' then
      s_locked <= '0';
    end if;
  end process;

  seq : process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      s_seq_gap <= '0';
      if s_timed = '1' then
        if s_have_seq and s_frame.sequence /= s_last_seq + 1 then
          s_seq_gap <= '1';
        end if;
        s_last_seq <= s_frame.sequence;
        s_have_seq <= true;
      end if;
    end if;
    if reset_n_i = '0' then
      s_have_seq <= false;
      s_seq_gap <= '0';
    end if;
  end process;

  seq_gap_o <= s_seq_gap;
  timestamp_o <= s_time;
  tick_o <= s_tick;
  timed_o <= s_timed;
  step_o <= s_step;
  sample_o <= s_sample;
  sample_valid_o <= s_sample_valid;
  offset_o <= s_offset;
  offset_valid_o <= s_offset_valid;
  ppb_o <= s_ppb;
  synced_o <= s_synced;
  locked_o <= s_locked;

end architecture;
