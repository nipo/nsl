library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_time, work;
use nsl_time.timestamp.all;
use nsl_time.discipline.all;
use work.ntdp.all;

-- NTDP receiver steering a local time base.
package timebase is

  -- Local time base disciplined from an NTDP line.
  --
  -- The receiver, the generic nsl_time discipline chain and the
  -- clock, assembled:
  --
  --   ntdp_rx -> discipline_tick_source -> discipline_pi_servo
  --     -> discipline_clock_driver -> clock_adjustable
  --   discipline_tick_source -> discipline_step_applier -^
  --
  -- timestamp_o follows the time of the sender. It is stepped once
  -- on acquisition (the first timed tick, or a tick farther than
  -- step_threshold_ns_c from local time), and only slewed in
  -- frequency afterwards, so it is monotonic while locked. Without
  -- line, it keeps running at the last frequency correction.
  --
  -- The tick latency of ntdp_rx at clock_hz_c is compensated;
  -- link_delay_ns_c adds the propagation delay from the sender
  -- output to data_i, board and buffers included.
  --
  -- average_l2_c, kp_l2_c and ki_l2_c are the parameters of
  -- discipline_tick_source and discipline_pi_servo: ticks averaged
  -- per servo measurement, log2, and servo gains.  The defaults suit
  -- a tick every 40 to 50 us and a local oscillator within a few
  -- hundred ppm of the sender's.
  --
  -- All ports are in the clock_i domain. data_i may be asynchronous,
  -- ntdp_rx synchronizes it.
  component ntdp_timebase is
    generic(
      clock_hz_c : natural;
      bit_rate_c : natural;
      link_delay_ns_c : natural := 0;
      average_l2_c : natural := 14;
      kp_l2_c : natural := 1;
      ki_l2_c : natural := 4;
      step_threshold_ns_c : natural := 100_000;
      -- locked_o while the per-tick offset stays within this.
      lock_threshold_ns_c : natural := 1_000
      );
    port(
      clock_i : in std_ulogic;
      reset_n_i : in std_ulogic;

      data_i : in std_ulogic;

      timestamp_o : out timestamp_t;

      -- Received ticks are timed (see ntdp_rx).
      synced_o : out std_ulogic;
      -- Synced, no step since the last sample, and the last per-tick
      -- offset within lock_threshold_ns_c.
      locked_o : out std_ulogic;

      -- Events, one cycle each.
      -- Tick, timed or not.
      tick_o : out std_ulogic;
      -- Timed tick; frame_o holds its frame.
      timed_o : out std_ulogic;
      frame_o : out frame_t;
      frame_error_o : out std_ulogic;
      -- Time base stepped.
      step_o : out std_ulogic;
      -- Timed tick whose frame sequence does not follow the previous
      -- timed one: frames, hence sideband bytes, were lost.
      sequence_gap_o : out std_ulogic;

      -- Per-tick offset (local minus sender, nanoseconds), averaged
      -- offset fed to the servo, and the servo frequency correction.
      sample_o : out timestamp_nanosecond_offset_t;
      sample_valid_o : out std_ulogic;
      offset_o : out timestamp_nanosecond_offset_t;
      offset_valid_o : out std_ulogic;
      frequency_ppb_o : out frequency_ppb_t
      );
  end component;

end package;
