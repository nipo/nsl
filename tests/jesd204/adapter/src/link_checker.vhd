library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_jesd204, nsl_transceiver, nsl_fixed_point;
use nsl_jesd204.jesd204.all;

-- A transmitter and a receiver, back to back at the lane interface.
-- Every lane is late by its own count of cycles, one of them gets
-- errors, and gets lost for a while once.
entity link_checker is
  generic(
    name_c : string;
    config_c : nsl_jesd204.jesd204.config_t;
    beat_count_c : positive;
    -- Cycles between errors
    error_period_c : positive := 499;
    flag_min_c, flag_max_c : natural;
    cut_time_c : time;
    -- Lane l is late by (l * 5 + 2) mod this
    skew_range_c : positive := 13;
    gap_after_c : natural := 0;
    zero_beat_count_c : natural := 0
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;
    -- For the sample side of the receiver
    sample_clock_i : in std_ulogic;
    sample_reset_n_i : in std_ulogic;
    done_o : out std_ulogic
    );
end entity;

architecture beh of link_checker is

  constant lane_count_c : positive := config_c.lane_count;

  signal tx_m : nsl_transceiver.lane.tx_master_vector(0 to lane_count_c-1);
  signal tx_s : nsl_transceiver.lane.tx_slave_vector(0 to lane_count_c-1)
    := (others => nsl_transceiver.lane.null_tx_slave_c);
  signal rx_m : nsl_transceiver.lane.rx_master_vector(0 to lane_count_c-1)
    := (others => nsl_transceiver.lane.null_rx_master_c);
  signal rx_s : nsl_transceiver.lane.rx_slave_vector(0 to lane_count_c-1);
  signal sync_n : std_ulogic;
  signal lane_clocks : std_ulogic_vector(0 to lane_count_c-1);
  signal source_m, sink_m : nsl_fixed_point.stream.master_vector(0 to config_c.stream_count-1);
  signal source_s : nsl_fixed_point.stream.slave_vector(0 to config_c.stream_count-1);
  signal underrun, underrun_seen : std_ulogic := '0';
  signal status : nsl_jesd204.adapter.rx_status_t;
  signal cut : boolean := false;

begin

  cut <= true after cut_time_c, false after cut_time_c + 1 us;

  -- Transmitter lanes are ready once in a while without
  ready: process
  begin
    for n in 0 to 32 loop
      wait until falling_edge(clock_i);
      for l in tx_s'range loop
        tx_s(l).ready <= '1';
        if n = 32 then
          tx_s(l).ready <= '0';
        end if;
      end loop;
    end loop;
  end process;

  source: entity work.sample_source
    generic map(config_c => config_c, gap_after_c => gap_after_c)
    port map(clock_i => clock_i, reset_n_i => reset_n_i,
             stream_o => source_m, stream_i => source_s);

  tx: nsl_jesd204.adapter.adapter_transmitter
    generic map(config_c => config_c)
    port map(
      reset_n_i => reset_n_i,
      clock_i => clock_i,
      lane_o => tx_m,
      lane_i => tx_s,
      sync_n_i => sync_n,
      stream_i => source_m,
      stream_o => source_s,
      underrun_o => underrun
      );

  channels: for l in 0 to lane_count_c-1 generate
    constant delay_c : natural := (l * 5 + 2) mod skew_range_c;
  begin
    lane_clocks(l) <= transport clock_i after (l * 700 ps);

    channel: process
      type line_vector is array (natural range <>) of nsl_transceiver.lane.tx_master_t;
      variable line : line_vector(0 to delay_c)
        := (others => nsl_transceiver.lane.null_tx_master_c);
      variable taken : boolean;
      variable cycle : natural := 0;
    begin
      wait until rising_edge(clock_i);
      taken := tx_s(l).ready = '1' and tx_m(l).valid = '1' and reset_n_i = '1';
      if delay_c /= 0 then
        line(1 to delay_c) := line(0 to delay_c-1);
      end if;
      line(0) := tx_m(l);
      if not taken then
        line(0).valid := '0';
      end if;
      wait for l * 700 ps;
      wait until falling_edge(lane_clocks(l));
      cycle := cycle + 1;

      rx_m(l).pma_lock <= '1';
      rx_m(l).pcs_aligned <= '1';
      rx_m(l).valid <= line(delay_c).valid;
      rx_m(l).data <= line(delay_c).data;
      rx_m(l).aux <= (others => (others => '0'));
      for i in 0 to config_c.lane_octet_count-1 loop
        rx_m(l).aux(i)(0) <= line(delay_c).aux(i)(0);
        if config_c.encoding = JESD204_64B66B then
          rx_m(l).aux(i)(1) <= line(delay_c).aux(i)(1);
        end if;
      end loop;

      if l = lane_count_c / 2 then
        if cycle mod error_period_c = 0 then
          rx_m(l).data(0)(3) <= not line(delay_c).data(0)(3);
          if config_c.encoding = JESD204_8B10B then
            rx_m(l).aux(0)(1) <= '1';
          end if;
        end if;
        if cut then
          rx_m(l).pcs_aligned <= '0';
          rx_m(l).valid <= '0';
        end if;
      end if;
    end process;
  end generate;

  rx: nsl_jesd204.adapter.adapter_receiver
    generic map(config_c => config_c)
    port map(
      reset_n_i => sample_reset_n_i,
      clock_i => sample_clock_i,
      lane_clock_i => lane_clocks,
      lane_i => rx_m,
      lane_o => rx_s,
      sync_n_o => sync_n,
      stream_o => sink_m,
      status_o => status
      );

  checker: entity work.sample_checker
    generic map(
      name_c => name_c, config_c => config_c,
      beat_count_c => beat_count_c, restart_count_c => 2,
      flag_min_c => flag_min_c, flag_max_c => flag_max_c,
      zero_beat_count_c => zero_beat_count_c)
    port map(clock_i => sample_clock_i, reset_n_i => sample_reset_n_i,
             stream_i => sink_m, done_o => done_o);

  watch: process(clock_i)
  begin
    if rising_edge(clock_i) and reset_n_i = '1' then
      assert underrun = '0' or gap_after_c /= 0
        report name_c & ": underrun" severity failure;
      assert status.mismatch /= '1'
        report name_c & ": configuration mismatch" severity failure;
    end if;
  end process;

end architecture;
