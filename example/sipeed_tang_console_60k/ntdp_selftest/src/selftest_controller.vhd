library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_clocking, nsl_time, work;
use nsl_time.timestamp.all;
use nsl_time.discipline.all;
use work.selftest.all;

-- Controller: observes the sender and the receiver from its own clock
-- domain, assuming nothing about their clocks.
--
-- Probes live in the observed domains and only their results cross:
-- - each PPS is stretched in its own domain, then timestamped by the
--   other domain's time base (selftest_pps_probe),
-- - the controller also timestamps both stretched PPS edges with its
--   own cycle counter, for a coarse skew that relies on neither time
--   base,
-- - events cross as ticks and are counted here, values cross through
--   two-word FIFOs on their update strobe, slow values (seconds,
--   frequency, flags) through settled registers.
--
-- reset_tx_i / reset_rx_i hold the matching reset request low for
-- reset_cycles_c cycles.
entity selftest_controller is
  generic(
    pps_stretch_cycles_c : positive := 16;
    reset_cycles_c : positive := 32
    );
  port(
    ctl_clock_i   : in std_ulogic;
    ctl_reset_n_i : in std_ulogic;

    -- Sender domain.
    tx_clock_i   : in std_ulogic;
    tx_reset_n_i : in std_ulogic;
    tx_time_i    : in timestamp_t;
    tx_pps_i     : in std_ulogic;

    -- Receiver domain.
    rx_clock_i       : in std_ulogic;
    rx_reset_n_i     : in std_ulogic;
    rx_time_i        : in timestamp_t;
    rx_pps_i         : in std_ulogic;
    rx_tick_i        : in std_ulogic;
    rx_timed_i       : in std_ulogic;
    rx_frame_error_i : in std_ulogic;
    rx_step_i        : in std_ulogic;
    rx_seq_gap_i     : in std_ulogic;
    rx_sample_i      : in timestamp_nanosecond_offset_t;
    rx_sample_valid_i : in std_ulogic;
    rx_offset_i      : in timestamp_nanosecond_offset_t;
    rx_offset_valid_i : in std_ulogic;
    rx_ppb_i         : in frequency_ppb_t;
    rx_synced_i      : in std_ulogic;
    rx_locked_i      : in std_ulogic;

    -- Commands, controller domain, strobes.
    reset_tx_i : in std_ulogic;
    reset_rx_i : in std_ulogic;

    -- Reset requests, controller domain, active low.
    tx_reset_req_n_o : out std_ulogic;
    rx_reset_req_n_o : out std_ulogic;

    status_o : out status_t
    );
end entity;

architecture beh of selftest_controller is

  subtype offset_t is timestamp_nanosecond_offset_t;
  constant offset_w_c : natural := offset_t'length;

  -- Stretches a one-cycle tick into a pulse another domain can see.
  signal tx_pps_pulse_s, rx_pps_pulse_s : std_ulogic;

  -- Probe results, in their own domains, then in the controller's.
  signal probe_rx_s, probe_tx_s : offset_t;
  signal probe_rx_valid_s, probe_tx_valid_s : std_ulogic;
  signal probe_rx_c, probe_tx_c : std_ulogic_vector(offset_w_c-1 downto 0);
  signal probe_rx_c_valid, probe_tx_c_valid : std_ulogic;

  signal sample_c, offset_c : std_ulogic_vector(offset_w_c-1 downto 0);
  signal sample_c_valid, offset_c_valid : std_ulogic;

  -- Events, in the controller domain.
  constant ev_count_c : natural := 8;
  constant EV_TX_PPS : natural := 0;
  constant EV_RX_PPS : natural := 1;
  constant EV_TICK : natural := 2;
  constant EV_TIMED : natural := 3;
  constant EV_FRAME_ERROR : natural := 4;
  constant EV_STEP : natural := 5;
  constant EV_MEASURE : natural := 6;
  constant EV_SEQ_GAP : natural := 7;
  signal ev_s : std_ulogic_vector(0 to ev_count_c-1);

  signal tx_second_c, rx_second_c : std_ulogic_vector(31 downto 0);
  signal ppb_c : std_ulogic_vector(frequency_ppb_t'length-1 downto 0);
  signal flags_c : std_ulogic_vector(1 downto 0);
  signal tx_pps_c, rx_pps_c : std_ulogic_vector(0 downto 0);
  signal flags_s, tx_pps_v, rx_pps_v : std_ulogic_vector(1 downto 0);

  type regs_t is
  record
    status : status_t;

    cycle : unsigned(31 downto 0);
    tx_pps_last, rx_pps_last : std_ulogic;
    tx_pps_at, rx_pps_at : unsigned(31 downto 0);
    synced_last : std_ulogic;

    tx_reset_left, rx_reset_left : natural range 0 to reset_cycles_c;
  end record;

  signal r, rin : regs_t;

begin

  -- Sender domain side.

  tx_stretch : process(tx_clock_i, tx_reset_n_i) is
    variable left : natural range 0 to pps_stretch_cycles_c;
  begin
    if rising_edge(tx_clock_i) then
      if tx_pps_i = '1' then
        left := pps_stretch_cycles_c;
      elsif left /= 0 then
        left := left - 1;
      end if;
      if left /= 0 then
        tx_pps_pulse_s <= '1';
      else
        tx_pps_pulse_s <= '0';
      end if;
    end if;
    if tx_reset_n_i = '0' then
      left := 0;
      tx_pps_pulse_s <= '0';
    end if;
  end process;

  -- Sender time at the receiver PPS edge.
  probe_tx : entity work.selftest_pps_probe
    port map(
      clock_i     => tx_clock_i,
      reset_n_i   => tx_reset_n_i,
      pulse_i     => rx_pps_pulse_s,
      timestamp_i => tx_time_i,
      offset_o    => probe_tx_s,
      valid_o     => probe_tx_valid_s
      );

  probe_tx_cross : nsl_clocking.interdomain.interdomain_fifo_slice
    generic map(
      data_width_c => offset_w_c
      )
    port map(
      reset_n_i   => ctl_reset_n_i,
      clock_i(0)  => tx_clock_i,
      clock_i(1)  => ctl_clock_i,
      in_data_i   => std_ulogic_vector(probe_tx_s),
      in_valid_i  => probe_tx_valid_s,
      in_ready_o  => open,
      out_data_o  => probe_tx_c,
      out_ready_i => '1',
      out_valid_o => probe_tx_c_valid
      );

  tx_pps_ev : nsl_clocking.interdomain.interdomain_tick
    port map(
      input_clock_i   => tx_clock_i,
      output_clock_i  => ctl_clock_i,
      input_reset_n_i => tx_reset_n_i,
      tick_i          => tx_pps_i,
      tick_o          => ev_s(EV_TX_PPS)
      );

  tx_second_cross : nsl_clocking.interdomain.interdomain_reg
    generic map(
      stable_count_c => 2,
      data_width_c   => 32
      )
    port map(
      clock_i => ctl_clock_i,
      data_i  => std_ulogic_vector(tx_time_i.second),
      data_o  => tx_second_c
      );

  -- Receiver domain side.

  rx_stretch : process(rx_clock_i, rx_reset_n_i) is
    variable left : natural range 0 to pps_stretch_cycles_c;
  begin
    if rising_edge(rx_clock_i) then
      if rx_pps_i = '1' then
        left := pps_stretch_cycles_c;
      elsif left /= 0 then
        left := left - 1;
      end if;
      if left /= 0 then
        rx_pps_pulse_s <= '1';
      else
        rx_pps_pulse_s <= '0';
      end if;
    end if;
    if rx_reset_n_i = '0' then
      left := 0;
      rx_pps_pulse_s <= '0';
    end if;
  end process;

  -- Receiver time at the sender PPS edge.
  probe_rx : entity work.selftest_pps_probe
    port map(
      clock_i     => rx_clock_i,
      reset_n_i   => rx_reset_n_i,
      pulse_i     => tx_pps_pulse_s,
      timestamp_i => rx_time_i,
      offset_o    => probe_rx_s,
      valid_o     => probe_rx_valid_s
      );

  probe_rx_cross : nsl_clocking.interdomain.interdomain_fifo_slice
    generic map(
      data_width_c => offset_w_c
      )
    port map(
      reset_n_i   => ctl_reset_n_i,
      clock_i(0)  => rx_clock_i,
      clock_i(1)  => ctl_clock_i,
      in_data_i   => std_ulogic_vector(probe_rx_s),
      in_valid_i  => probe_rx_valid_s,
      in_ready_o  => open,
      out_data_o  => probe_rx_c,
      out_ready_i => '1',
      out_valid_o => probe_rx_c_valid
      );

  sample_cross : nsl_clocking.interdomain.interdomain_fifo_slice
    generic map(
      data_width_c => offset_w_c
      )
    port map(
      reset_n_i   => ctl_reset_n_i,
      clock_i(0)  => rx_clock_i,
      clock_i(1)  => ctl_clock_i,
      in_data_i   => std_ulogic_vector(rx_sample_i),
      in_valid_i  => rx_sample_valid_i,
      in_ready_o  => open,
      out_data_o  => sample_c,
      out_ready_i => '1',
      out_valid_o => sample_c_valid
      );

  offset_cross : nsl_clocking.interdomain.interdomain_fifo_slice
    generic map(
      data_width_c => offset_w_c
      )
    port map(
      reset_n_i   => ctl_reset_n_i,
      clock_i(0)  => rx_clock_i,
      clock_i(1)  => ctl_clock_i,
      in_data_i   => std_ulogic_vector(rx_offset_i),
      in_valid_i  => rx_offset_valid_i,
      in_ready_o  => open,
      out_data_o  => offset_c,
      out_ready_i => '1',
      out_valid_o => offset_c_valid
      );

  rx_events : block is
    signal ticks_in : std_ulogic_vector(EV_RX_PPS to EV_SEQ_GAP);
  begin
    ticks_in(EV_RX_PPS) <= rx_pps_i;
    ticks_in(EV_TICK) <= rx_tick_i;
    ticks_in(EV_TIMED) <= rx_timed_i;
    ticks_in(EV_FRAME_ERROR) <= rx_frame_error_i;
    ticks_in(EV_STEP) <= rx_step_i;
    ticks_in(EV_MEASURE) <= rx_offset_valid_i;
    ticks_in(EV_SEQ_GAP) <= rx_seq_gap_i;

    ev : for i in ticks_in'range generate
      cross : nsl_clocking.interdomain.interdomain_tick
        port map(
          input_clock_i   => rx_clock_i,
          output_clock_i  => ctl_clock_i,
          input_reset_n_i => rx_reset_n_i,
          tick_i          => ticks_in(i),
          tick_o          => ev_s(i)
          );
    end generate;
  end block;

  rx_second_cross : nsl_clocking.interdomain.interdomain_reg
    generic map(
      stable_count_c => 2,
      data_width_c   => 32
      )
    port map(
      clock_i => ctl_clock_i,
      data_i  => std_ulogic_vector(rx_time_i.second),
      data_o  => rx_second_c
      );

  ppb_cross : nsl_clocking.interdomain.interdomain_reg
    generic map(
      stable_count_c => 2,
      data_width_c   => frequency_ppb_t'length
      )
    port map(
      clock_i => ctl_clock_i,
      data_i  => std_ulogic_vector(rx_ppb_i),
      data_o  => ppb_c
      );

  flags_cross : nsl_clocking.interdomain.interdomain_reg
    generic map(
      data_width_c => 2
      )
    port map(
      clock_i => ctl_clock_i,
      data_i  => flags_s,
      data_o  => flags_c
      );

  -- Stretched PPS edges, for the coarse skew.
  tx_pps_sync : nsl_clocking.interdomain.interdomain_reg
    generic map(
      data_width_c => 1
      )
    port map(
      clock_i => ctl_clock_i,
      data_i  => tx_pps_v(0 downto 0),
      data_o  => tx_pps_c
      );

  rx_pps_sync : nsl_clocking.interdomain.interdomain_reg
    generic map(
      data_width_c => 1
      )
    port map(
      clock_i => ctl_clock_i,
      data_i  => rx_pps_v(0 downto 0),
      data_o  => rx_pps_c
      );

  flags_s <= rx_locked_i & rx_synced_i;
  tx_pps_v <= '0' & tx_pps_pulse_s;
  rx_pps_v <= '0' & rx_pps_pulse_s;

  -- Controller domain.

  regs : process(ctl_clock_i, ctl_reset_n_i) is
  begin
    if rising_edge(ctl_clock_i) then
      r <= rin;
    end if;
    if ctl_reset_n_i = '0' then
      r.status.rx_sample <= (others => '0');
      r.status.rx_offset <= (others => '0');
      r.status.probe_rx <= (others => '0');
      r.status.probe_tx <= (others => '0');
      r.status.coarse_skew <= (others => '0');
      r.status.tx_pps <= (others => '0');
      r.status.rx_pps <= (others => '0');
      r.status.probe_rx_count <= (others => '0');
      r.status.probe_tx_count <= (others => '0');
      r.status.ticks <= (others => '0');
      r.status.timed_ticks <= (others => '0');
      r.status.frame_errors <= (others => '0');
      r.status.seq_gaps <= (others => '0');
      r.status.steps <= (others => '0');
      r.status.measurements <= (others => '0');
      r.status.sync_losses <= (others => '0');
      r.status.tx_resets <= (others => '0');
      r.status.rx_resets <= (others => '0');
      r.cycle <= (others => '0');
      r.tx_pps_last <= '0';
      r.rx_pps_last <= '0';
      r.tx_pps_at <= (others => '0');
      r.rx_pps_at <= (others => '0');
      r.synced_last <= '0';
      r.tx_reset_left <= 0;
      r.rx_reset_left <= 0;
    end if;
  end process;

  transition : process(r, ev_s, probe_rx_c, probe_rx_c_valid, probe_tx_c,
                       probe_tx_c_valid, sample_c, sample_c_valid, offset_c,
                       offset_c_valid, tx_second_c, rx_second_c, ppb_c,
                       flags_c, tx_pps_c, rx_pps_c, reset_tx_i, reset_rx_i) is
    variable tx_at, rx_at : unsigned(31 downto 0);
  begin
    rin <= r;

    rin.cycle <= r.cycle + 1;

    rin.status.tx_second <= unsigned(tx_second_c);
    rin.status.rx_second <= unsigned(rx_second_c);
    rin.status.rx_ppb <= signed(ppb_c);
    rin.status.rx_synced <= flags_c(0);
    rin.status.rx_locked <= flags_c(1);

    if probe_rx_c_valid = '1' then
      rin.status.probe_rx <= signed(probe_rx_c);
      rin.status.probe_rx_count <= r.status.probe_rx_count + 1;
    end if;
    if probe_tx_c_valid = '1' then
      rin.status.probe_tx <= signed(probe_tx_c);
      rin.status.probe_tx_count <= r.status.probe_tx_count + 1;
    end if;
    if sample_c_valid = '1' then
      rin.status.rx_sample <= signed(sample_c);
    end if;
    if offset_c_valid = '1' then
      rin.status.rx_offset <= signed(offset_c);
    end if;

    if ev_s(EV_TX_PPS) = '1' then rin.status.tx_pps <= r.status.tx_pps + 1; end if;
    if ev_s(EV_RX_PPS) = '1' then rin.status.rx_pps <= r.status.rx_pps + 1; end if;
    if ev_s(EV_TICK) = '1' then rin.status.ticks <= r.status.ticks + 1; end if;
    if ev_s(EV_TIMED) = '1' then rin.status.timed_ticks <= r.status.timed_ticks + 1; end if;
    if ev_s(EV_FRAME_ERROR) = '1' then rin.status.frame_errors <= r.status.frame_errors + 1; end if;
    if ev_s(EV_STEP) = '1' then rin.status.steps <= r.status.steps + 1; end if;
    if ev_s(EV_MEASURE) = '1' then rin.status.measurements <= r.status.measurements + 1; end if;
    if ev_s(EV_SEQ_GAP) = '1' then rin.status.seq_gaps <= r.status.seq_gaps + 1; end if;

    rin.synced_last <= flags_c(0);
    if r.synced_last = '1' and flags_c(0) = '0' then
      rin.status.sync_losses <= r.status.sync_losses + 1;
    end if;

    -- Coarse skew: each edge is stamped with the cycle counter, the
    -- difference is updated on every edge.  Both edges may land on the
    -- same cycle; the value settles once the second edge of a pair is
    -- in.
    rin.tx_pps_last <= tx_pps_c(0);
    rin.rx_pps_last <= rx_pps_c(0);
    tx_at := r.tx_pps_at;
    rx_at := r.rx_pps_at;
    if r.tx_pps_last = '0' and tx_pps_c(0) = '1' then
      tx_at := r.cycle;
    end if;
    if r.rx_pps_last = '0' and rx_pps_c(0) = '1' then
      rx_at := r.cycle;
    end if;
    rin.tx_pps_at <= tx_at;
    rin.rx_pps_at <= rx_at;
    if tx_at /= r.tx_pps_at or rx_at /= r.rx_pps_at then
      rin.status.coarse_skew <= signed(rx_at - tx_at);
    end if;

    if reset_tx_i = '1' then
      rin.tx_reset_left <= reset_cycles_c;
      rin.status.tx_resets <= r.status.tx_resets + 1;
    elsif r.tx_reset_left /= 0 then
      rin.tx_reset_left <= r.tx_reset_left - 1;
    end if;

    if reset_rx_i = '1' then
      rin.rx_reset_left <= reset_cycles_c;
      rin.status.rx_resets <= r.status.rx_resets + 1;
    elsif r.rx_reset_left /= 0 then
      rin.rx_reset_left <= r.rx_reset_left - 1;
    end if;
  end process;

  tx_reset_req_n_o <= '0' when r.tx_reset_left /= 0 else '1';
  rx_reset_req_n_o <= '0' when r.rx_reset_left /= 0 else '1';
  status_o <= r.status;

end architecture;
