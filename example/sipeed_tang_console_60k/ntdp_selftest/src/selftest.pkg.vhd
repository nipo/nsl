library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_time;
use nsl_time.timestamp.all;
use nsl_time.discipline.all;

-- NTDP self-test: shared types.
package selftest is

  subtype counter_t is unsigned(15 downto 0);

  -- Everything the controller knows, in its own clock domain.
  type status_t is
  record
    -- Running seconds of both time bases.
    tx_second : timestamp_second_t;
    rx_second : timestamp_second_t;

    -- Receiver state.
    rx_synced : std_ulogic;
    rx_locked : std_ulogic;
    -- Last per-tick offset (local - reference), ns.
    rx_sample : timestamp_nanosecond_offset_t;
    -- Last averaged offset handed to the servo, ns.
    rx_offset : timestamp_nanosecond_offset_t;
    -- Servo frequency correction, ppb.
    rx_ppb : frequency_ppb_t;

    -- PPS cross probes, ns from the probing time base's nearest
    -- second boundary:
    -- probe_rx: receiver time at the sender PPS edge,
    -- probe_tx: sender time at the receiver PPS edge.
    -- (probe_rx - probe_tx) / 2 is the receiver lead over the sender,
    -- (probe_rx + probe_tx) / 2 the probing latency.
    probe_rx : timestamp_nanosecond_offset_t;
    probe_tx : timestamp_nanosecond_offset_t;

    -- Controller cycles from the sender PPS edge to the receiver PPS
    -- edge, negative if the receiver comes first.
    coarse_skew : signed(31 downto 0);

    -- Event counters, wrapping.
    tx_pps : counter_t;
    rx_pps : counter_t;
    probe_rx_count : counter_t;
    probe_tx_count : counter_t;
    ticks : counter_t;
    timed_ticks : counter_t;
    frame_errors : counter_t;
    -- Timed ticks following lost frames (NTDP sequence gaps).
    seq_gaps : counter_t;
    steps : counter_t;
    measurements : counter_t;
    sync_losses : counter_t;
    tx_resets : counter_t;
    rx_resets : counter_t;
  end record;

end package;
