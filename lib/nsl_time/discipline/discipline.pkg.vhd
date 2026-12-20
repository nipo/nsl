library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_math, work;
use work.timestamp.all;
use nsl_math.fixed.all;

-- Clock discipline, split from the synchronization protocols: a
-- source measures how far the local clock is from a reference and
-- streams offset measurements; the servo turns them into a frequency
-- correction; a driver applies the correction to whatever steers the
-- local frequency.
--
-- Sources speak the currency of nsl_time.skew.skew_measurer: a
-- strobe qualifying a timestamp_nanosecond_offset_t, local time
-- minus reference, positive when the local clock is ahead.  A PTP
-- client, a PPS comparator or any custom protocol produce the same
-- stream.
--
-- Sinks take the servo's frequency offset, in signed parts per
-- billion, positive to speed the local clock up:
-- discipline_clock_driver computes the per-cycle increment of
-- nsl_time.clock.clock_adjustable, discipline_dac_driver computes
-- the code of a DAC pulling a VCTCXO.
--
-- Absolute time steps do not go through the servo:
-- discipline_step_applier carries them to the clock, and the servo's
-- integrator, which estimates frequency error, stays valid across a
-- phase step.
--
-- The clock may live in its own domain: the servo and the protocol
-- engines run on the command clock, and the two drivers and the
-- step applier carry coherent values across, so a single-domain
-- system simply ties both clocks together.
package discipline is

  subtype frequency_ppb_t is signed(23 downto 0);

  -- Proportional-integral servo.  Each qualified offset adds
  -- contributions scaled by right shifts: proportional
  -- -(offset / 2**kp_l2_c) and integral accumulation of
  -- -(offset / 2**ki_l2_c), both in parts per billion per nanosecond
  -- of offset.  The gains fold the measurement period in: they are
  -- tuned for a given source rate.  The output is clamped to
  -- +/- freq_clamp_ppb_c; the integrator saturates at the clamp so
  -- it does not wind up.  clear_i empties the integrator and zeroes
  -- the output.
  component discipline_pi_servo is
    generic(
      kp_l2_c : natural := 2;
      ki_l2_c : natural := 6;
      freq_clamp_ppb_c : natural := 100000
      );
    port(
      clock_i : in std_ulogic;
      reset_n_i : in std_ulogic;

      clear_i : in std_ulogic := '0';

      offset_i : in timestamp_nanosecond_offset_t;
      offset_valid_i : in std_ulogic;

      freq_offset_ppb_o : out frequency_ppb_t
      );
  end component;

  -- Computes the sub-nanosecond increment of
  -- nsl_time.clock.clock_adjustable running at clock_hz_c:
  -- (1e9 / clock_hz_c) * (1 + freq_offset_ppb_i * 1e-9) nanoseconds
  -- per cycle.  The correction enters on the command clock; the
  -- output is registered in the clock domain of the time base and
  -- always coherent, so it can drive sub_nanosecond_inc_i directly.
  -- The output range is taken from the actual signal, which must
  -- hold the nominal increment with headroom for the clamp of the
  -- servo in front.
  component discipline_clock_driver is
    generic(
      clock_hz_c : natural
      );
    port(
      reset_n_i : in std_ulogic;

      clock_i : in std_ulogic;
      freq_offset_ppb_i : in frequency_ppb_t;

      rtc_clock_i : in std_ulogic;
      sub_nanosecond_inc_o : out ufixed
      );
  end component;

  -- Turns an asynchronous PPS into discipline material, in the time
  -- base clock domain: the pulse is resynchronized, the local time
  -- sampled at its edge, and the signed distance from the nearest
  -- second boundary becomes either a measurement on
  -- offset_o/offset_valid_o (local minus reference, servo currency)
  -- or, beyond align_threshold_ns_c, a one-shot phase adjustment on
  -- adj_o/adj_valid_o for clock_adjustable's nanosecond_adj port,
  -- aligning the nanosecond field to the pulse without touching the
  -- second count -- naming the second is the job of a time-of-day
  -- source.  tick_o repeats the resynchronized pulse.  The
  -- synchronizer adds a constant few-cycle latency the loop cannot
  -- observe; calibrating it out is the consumer's business.
  -- Deasserting enable_i silences every output, for gating on the
  -- receiver's fix status.
  component discipline_pps_source is
    generic(
      align_threshold_ns_c : natural := 10000;
      -- Latency from the pulse edge on the pin to its detection, taken
      -- off the sampled time.
      input_delay_ns_c : natural := 0
      );
    port(
      clock_i : in std_ulogic;
      reset_n_i : in std_ulogic;

      enable_i : in std_ulogic := '1';
      pps_i : in std_ulogic;

      timestamp_i : in timestamp_t;

      offset_o : out timestamp_nanosecond_offset_t;
      offset_valid_o : out std_ulogic;

      adj_o : out timestamp_nanosecond_offset_t;
      adj_valid_o : out std_ulogic;

      tick_o : out std_ulogic
      );
  end component;

  -- Turns timed ticks into discipline material, in the time base
  -- clock domain.  A timed tick is a strobe on tick_i, synchronous to
  -- clock_i, along with reference_i, the reference time of the event
  -- the strobe marks (e.g. a time distribution protocol tick paired
  -- with the time it carries).  Qualifying ticks is the caller's
  -- business: only pulse tick_i when reference_i is meaningful.
  --
  -- On each tick, the local time is sampled and compared to the
  -- reference plus input_delay_ns_c, the latency from the event to the
  -- strobe:
  --
  --   offset = local - (reference + input_delay_ns_c)
  --
  -- local minus reference, servo currency.  An offset within
  -- step_threshold_ns_c is shown on sample_o/sample_valid_o and
  -- accumulated; every 2**average_l2_c such samples, their rounded
  -- mean goes out on offset_o/offset_valid_o.  The servo gains fold
  -- the measurement period in, so average_l2_c sets the measurement
  -- rate: ticks every 51.2 us averaged by 2**14 give a measurement
  -- every 0.84 s, the regime the servo defaults are tuned for.
  -- Averaging also takes the strobe quantization out.
  --
  -- An offset beyond the threshold (including a tick seconds away
  -- from local time) instead issues a step for
  -- discipline_step_applier: step_reference_o is the reference time
  -- at the strobe, step_sync_o the local time sampled with it.  The
  -- running average is dropped.
  --
  -- Deasserting enable_i ignores ticks and drops the running average.
  -- Ticks must be at least five clock_i cycles apart.
  component discipline_tick_source is
    generic(
      average_l2_c : natural := 14;
      step_threshold_ns_c : natural := 10000;
      input_delay_ns_c : natural := 0
      );
    port(
      clock_i : in std_ulogic;
      reset_n_i : in std_ulogic;

      enable_i : in std_ulogic := '1';

      tick_i : in std_ulogic;
      reference_i : in timestamp_t;

      timestamp_i : in timestamp_t;

      offset_o : out timestamp_nanosecond_offset_t;
      offset_valid_o : out std_ulogic;

      sample_o : out timestamp_nanosecond_offset_t;
      sample_valid_o : out std_ulogic;

      step_reference_o : out timestamp_t;
      step_sync_o : out timestamp_t;
      step_valid_o : out std_ulogic
      );
  end component;

  -- Names the seconds of a clock whose boundary alignment the PPS
  -- source already owns.  A time-of-day source describing the epoch
  -- that began at the PREVIOUS tick arms the setter with
  -- second_i/second_valid_i; at the next tick, when armed since the
  -- last one, the local second must read second_i + 1: when it does
  -- not, the second field is set to it, the nanosecond field kept,
  -- so the phase alignment is not disturbed.  The correction only
  -- fires while the nanosecond field is in the first quarter second
  -- -- before alignment, naming the second would race the boundary.
  -- The arming is consumed either way: a stale label never fires.
  component discipline_second_setter is
    port(
      clock_i : in std_ulogic;
      reset_n_i : in std_ulogic;

      enable_i : in std_ulogic := '1';

      second_i : in unsigned(31 downto 0);
      second_valid_i : in std_ulogic;

      tick_i : in std_ulogic;

      timestamp_i : in timestamp_t;
      timestamp_o : out timestamp_t;
      timestamp_set_o : out std_ulogic
      );
  end component;

  -- Carries an absolute time step to the clock.  The source hands,
  -- on the command clock, the master time reference_i of an event it
  -- captured at local time sync_i; the applier sets the clock, in
  -- the time base domain, to reference_i plus the local time elapsed
  -- since sync_i, so the step lands as master time at application
  -- whatever crossing and processing happened in between.
  -- timestamp_i and the set pair connect to the clock_adjustable of
  -- the time base.
  component discipline_step_applier is
    port(
      reset_n_i : in std_ulogic;

      clock_i : in std_ulogic;
      reference_i : in timestamp_t;
      sync_i : in timestamp_t;
      valid_i : in std_ulogic;

      rtc_clock_i : in std_ulogic;
      timestamp_i : in timestamp_t;
      timestamp_o : out timestamp_t;
      timestamp_set_o : out std_ulogic
      );
  end component;

  -- Synchronizes a clock once, then checks it stays synchronized,
  -- for time bases whose frequency is exactly the reference's (e.g.
  -- clocks derived from a common oscillator): only the phase has to
  -- be recovered, no servo runs.
  --
  -- It takes the discipline material of a source on the command
  -- clock: steps go to step_o/step_sync_o/step_valid_o for
  -- discipline_step_applier, offsets are counted.  ready_i qualifies
  -- offsets as complete measurements, e.g. once a protocol knows the
  -- path delay; offsets while it is low are ignored.  After the last
  -- step, settle_count_c qualified offsets are skipped, then the next
  -- one is corrected: adj_o/adj_set_o, in the time base domain, pulse
  -- once with its opposite, for the nanosecond_adj port of
  -- nsl_time.clock.clock_adjustable.  This exact correction also
  -- takes out the constant lag of the step applier.
  --
  -- synced_o then rises and the time base is never touched again.
  -- Each later qualified offset shows on offset_o; one beyond
  -- tolerance_ns_c, or any step request, sets incoherent_o, sticky.
  -- restart_i clears it and synchronizes again.
  component discipline_sync_once is
    generic(
      settle_count_c : natural := 2;
      tolerance_ns_c : natural := 100
      );
    port(
      reset_n_i : in std_ulogic;

      clock_i : in std_ulogic;

      restart_i : in std_ulogic := '0';
      ready_i : in std_ulogic := '1';

      offset_i : in timestamp_nanosecond_offset_t;
      offset_valid_i : in std_ulogic;

      step_i : in timestamp_t;
      step_sync_i : in timestamp_t;
      step_valid_i : in std_ulogic;

      step_o : out timestamp_t;
      step_sync_o : out timestamp_t;
      step_valid_o : out std_ulogic;

      synced_o : out std_ulogic;
      incoherent_o : out std_ulogic;
      offset_o : out timestamp_nanosecond_offset_t;

      rtc_clock_i : in std_ulogic;
      adj_o : out timestamp_nanosecond_offset_t;
      adj_set_o : out std_ulogic
      );
  end component;

  -- Computes the code of a DAC pulling a VCTCXO whose frequency
  -- swings by full_scale_ppb_c across the code range, centered on
  -- midscale: mid + freq_offset_ppb_i * 2**dac_width_c /
  -- full_scale_ppb_c, clamped to the rails.  invert_c is for
  -- oscillators that slow down as the code grows.  changed_o pulses
  -- when dac_o takes a new value, for the transport to push it.
  component discipline_dac_driver is
    generic(
      dac_width_c : natural;
      full_scale_ppb_c : natural;
      invert_c : boolean := false
      );
    port(
      clock_i : in std_ulogic;
      reset_n_i : in std_ulogic;

      freq_offset_ppb_i : in frequency_ppb_t;

      dac_o : out unsigned(dac_width_c-1 downto 0);
      changed_o : out std_ulogic
      );
  end component;

end package;
