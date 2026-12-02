library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

library nsl_math, nsl_ntdp, nsl_time;
use nsl_math.fixed.all;
use nsl_ntdp.ntdp.all;
use nsl_time.timestamp.all;

-- NTDP demo receiver: a local time base steered by NTDP ticks.
--
-- At each timed tick, the local time sampled at the tick strobe is
-- compared to the frame time plus the known tick latency:
--
--   e = local - (frame time + latency)
--
-- * Phase: -e is applied through clock_adjustable's nanosecond
--   adjustment. This is relative, so the measurement pipeline delay
--   does not matter.
-- * Frequency: the per-cycle increment is decreased by
--   e / 2**freq_shift_l2_c. With a tick every 51.2 us at 5 Mbit/s,
--   that is about 5000 cycles of a 100 MHz clock, so a shift of 16
--   corrects ~8% of the measured drift per tick, averaging out the
--   one-cycle tick jitter.
--
-- The first timed tick, or one farther than a second away, sets the
-- clock outright. This handles an oscillator off by several percent
-- (e.g. an FPGA internal oscillator); the increment is clamped to
-- +/-10% of nominal.
entity ntdp_demo_receiver is
  generic(
    -- Nominal frequency of clock_i.
    clock_i_hz_c    : natural;
    bit_rate_c      : natural;
    -- Propagation delay from sender pin to receiver pin.
    link_delay_ns_c : natural := 0;
    freq_shift_l2_c : natural := 16
    );
  port(
    clock_i   : in std_ulogic;
    reset_n_i : in std_ulogic;

    ntdp_i : in std_ulogic;

    timestamp_o : out timestamp_t;
    -- Pulses once per second boundary of timestamp_o.
    pps_o       : out std_ulogic;
    -- Received tick strobe.
    tick_o      : out std_ulogic;
    -- Ticks are timed.
    synced_o    : out std_ulogic;
    -- Last measured |e| is below 100 ns.
    locked_o    : out std_ulogic;
    -- Frame errors, one pulse each.
    frame_error_o : out std_ulogic
    );
end entity;

architecture beh of ntdp_demo_receiver is

  constant frac_bits_c : natural := 26;
  subtype inc_t is ufixed(4 downto -frac_bits_c);
  subtype inc_u_t is unsigned(4 + frac_bits_c downto 0);

  constant nominal_inc_c : real := 1.0e9 / real(clock_i_hz_c);
  constant inc_nominal_c : inc_u_t := to_unsigned(inc_t'(to_ufixed(nominal_inc_c, 4, -frac_bits_c)));
  constant inc_min_c : inc_u_t := to_unsigned(inc_t'(to_ufixed(nominal_inc_c * 0.9, 4, -frac_bits_c)));
  constant inc_max_c : inc_u_t := to_unsigned(inc_t'(to_ufixed(nominal_inc_c * 1.1, 4, -frac_bits_c)));

  -- Tick edge at the sender pin to tick_o of ntdp_rx: link delay, 7
  -- UI, then ceil(UI in cycles) + 5 cycles, plus up to one cycle of
  -- quantization (half a cycle on average). See ntdp_bmc_rx.
  constant ui_cycles_c : natural
    := integer(ceil(real(clock_i_hz_c) / real(2 * bit_rate_c)));
  constant latency_ns_c : integer := link_delay_ns_c + integer(round(
    7.0e9 / real(2 * bit_rate_c)
    + (real(ui_cycles_c) + 5.5) * nominal_inc_c));

  -- Errors beyond this are not used for frequency estimation.
  constant freq_window_ns_c : integer := 10_000;
  constant lock_window_ns_c : integer := 100;
  constant saturated_c : integer := 999_999_999;

  type regs_t is
  record
    -- Measurement inputs, stable between ticks.
    local, reference : timestamp_t;
    measure : std_ulogic;

    have_time : boolean;
    just_set : boolean;
    inc : inc_u_t;

    set : std_ulogic;
    adj : timestamp_nanosecond_offset_t;
    adj_set : std_ulogic;
    locked : std_ulogic;
  end record;

  signal r, rin : regs_t;

  signal s_inc : inc_t;
  signal s_time : timestamp_t;
  signal s_tick, s_frame_valid, s_synced : std_ulogic;
  signal s_frame : frame_t;
  signal s_rx_ts : timestamp_t;
  signal s_offset : timestamp_nanosecond_offset_t;
  signal s_offset_valid : std_ulogic;

begin

  rx : nsl_ntdp.transceiver.ntdp_rx
    generic map(
      clock_i_hz_c => clock_i_hz_c,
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

  -- offset = local - reference, saturated to +/- (1e9 - 1).
  measurer : nsl_time.skew.skew_measurer
    port map(
      clock_i     => clock_i,
      reset_n_i   => reset_n_i,
      strobe_i    => r.measure,
      reference_i => r.reference,
      skewed_i    => r.local,
      strobe_o    => s_offset_valid,
      offset_o    => s_offset
      );

  regs : process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;

    if reset_n_i = '0' then
      r.measure <= '0';
      r.have_time <= false;
      r.just_set <= false;
      r.inc <= inc_nominal_c;
      r.set <= '0';
      r.adj_set <= '0';
      r.locked <= '0';
    end if;
  end process;

  transition : process(r, s_tick, s_frame_valid, s_frame, s_rx_ts, s_time,
                       s_offset, s_offset_valid) is
    variable e : integer;
    variable inc : signed(inc_u_t'length + 1 downto 0);
  begin
    rin <= r;

    rin.measure <= '0';
    rin.set <= '0';
    rin.adj_set <= '0';

    if s_tick = '1' then
      if s_frame_valid = '1' and s_frame.time_valid = '1' then
        rin.local <= s_time;
        rin.reference <= s_rx_ts;
        rin.measure <= '1';
      else
        rin.locked <= '0';
      end if;
    end if;

    if s_offset_valid = '1' then
      if not r.have_time
        or abs(to_integer(s_offset)) >= saturated_c then
        -- Coarse set, the next tick fine tunes the phase.
        rin.set <= '1';
        rin.have_time <= true;
        rin.just_set <= true;
        rin.locked <= '0';
      else
        e := to_integer(s_offset) - latency_ns_c;

        rin.adj <= to_signed(-e, rin.adj'length);
        rin.adj_set <= '1';
        rin.just_set <= false;

        if not r.just_set and abs(e) <= freq_window_ns_c then
          inc := signed(resize(r.inc, inc'length))
                 - shift_left(to_signed(e, inc'length), frac_bits_c - freq_shift_l2_c);
          if inc < signed(resize(inc_min_c, inc'length)) then
            rin.inc <= inc_min_c;
          elsif inc > signed(resize(inc_max_c, inc'length)) then
            rin.inc <= inc_max_c;
          else
            rin.inc <= unsigned(inc(inc_u_t'range));
          end if;
        end if;

        if abs(e) < lock_window_ns_c then
          rin.locked <= '1';
        else
          rin.locked <= '0';
        end if;
      end if;
    end if;
  end process;

  s_inc <= inc_t(std_ulogic_vector(r.inc));

  time_base : nsl_time.clock.clock_adjustable
    port map(
      clock_i              => clock_i,
      reset_n_i            => reset_n_i,
      sub_nanosecond_inc_i => s_inc,
      nanosecond_adj_i     => r.adj,
      nanosecond_adj_set_i => r.adj_set,
      timestamp_i          => r.reference,
      timestamp_set_i      => r.set,
      timestamp_o          => s_time
      );

  timestamp_o <= s_time;
  tick_o <= s_tick;
  synced_o <= s_synced;
  locked_o <= r.locked;

  pps : nsl_time.pps.pps_ticker
    port map(
      clock_i     => clock_i,
      reset_n_i   => reset_n_i,
      reference_i => s_time,
      tick_o      => pps_o
      );

end architecture;
