library ieee;
use ieee.std_logic_1164.all;

library nsl_jesd204, nsl_transceiver, nsl_fixed_point, nsl_io, nsl_amba, nsl_math, nsl_clocking;
use nsl_math.int_ext.all;
use nsl_jesd204.jesd204.all;

-- A link over a transceiver cluster looped back at its pads, with a
-- distinct delay on every lane. The cable gets cut for a while.
entity cluster_checker is
  generic(
    name_c : string;
    config_c : nsl_jesd204.jesd204.config_t;
    beat_count_c : positive;
    cut_time_c : time
    );
  port(
    ref_clock_i : in std_ulogic;
    sample_clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;
    done_o : out std_ulogic
    );
end entity;

architecture beh of cluster_checker is

  constant lane_count_c : positive := config_c.lane_count;
  constant raw_c : boolean := config_c.encoding = JESD204_64B66B;

  constant cluster_config_c : nsl_transceiver.cluster.config_t
    := nsl_transceiver.cluster.config(
      plls => (0 => (enabled => true,
                     ref_clock_index => 0,
                     ref_clock_mhz => 125,
                     target_vco_mhz => 2500)),
      refclks => (0 => (ref_clock_index => 0, ref_clock_mhz => 125),
                  1 => (ref_clock_index => 1, ref_clock_mhz => 125)),
      lanes => lane_configs(config_c, raw_64b66b => true),
      user_clock_group_count => 1);

  constant ref_clock_c : integer_vector(0 to 1)
    := (nsl_transceiver.target.clock_id("ref0"),
        nsl_transceiver.target.clock_id("stableclk"));

  signal tx_pad_s, rx_pad_s : nsl_io.diff.diff_pair_vector(0 to lane_count_c-1);
  signal line_s : std_ulogic_vector(0 to lane_count_c-1);
  signal tx_clock_s, rx_clock_s : std_ulogic_vector(0 to lane_count_c-1);
  signal line_tx_m, tx_m : nsl_transceiver.lane.tx_master_vector(0 to lane_count_c-1);
  signal line_tx_s, tx_s : nsl_transceiver.lane.tx_slave_vector(0 to lane_count_c-1);
  signal line_rx_m, rx_m : nsl_transceiver.lane.rx_master_vector(0 to lane_count_c-1);
  signal line_rx_s, rx_s : nsl_transceiver.lane.rx_slave_vector(0 to lane_count_c-1);
  signal source_m, sink_m : nsl_fixed_point.stream.master_vector(0 to config_c.stream_count-1);
  signal source_s : nsl_fixed_point.stream.slave_vector(0 to config_c.stream_count-1);
  signal sync_n, underrun : std_ulogic;
  signal tx_reset_n_s : std_ulogic_vector(0 to lane_count_c-1);
  signal status : nsl_jesd204.adapter.rx_status_t;
  signal cut : boolean := false;

begin

  cut <= true after cut_time_c, false after cut_time_c + 2 us;

  cable: for l in 0 to lane_count_c-1 generate
    line_s(l) <= '0' when cut else nsl_io.diff.to_se(tx_pad_s(l));
    rx_pad_s(l) <= transport nsl_io.diff.to_diff(line_s(l)) after 2600 ps + l * 7300 ps;

    reset_sync: nsl_clocking.async.async_edge
      port map(clock_i => tx_clock_s(l), data_i => reset_n_i, data_o => tx_reset_n_s(l));

    coder: if raw_c generate
      blocks: nsl_transceiver.block_66b.block_66b_lane
        port map(
          tx_clock_i => tx_clock_s(l), tx_reset_n_i => tx_reset_n_s(l),
          rx_clock_i => rx_clock_s(l), rx_reset_n_i => tx_reset_n_s(l),
          line_tx_o => line_tx_m(l), line_tx_i => line_tx_s(l),
          line_rx_i => line_rx_m(l), line_rx_o => line_rx_s(l),
          block_tx_i => tx_m(l), block_tx_o => tx_s(l),
          block_rx_o => rx_m(l), block_rx_i => rx_s(l));
    end generate;
  end generate;

  no_coder: if not raw_c generate
    quad: nsl_transceiver.cluster.transceiver_cluster
      generic map(config_c => cluster_config_c, ref_clock_c => ref_clock_c)
      port map(
        reset_n_i => reset_n_i,
        ref_clock_i(0) => ref_clock_i, ref_clock_i(1) => ref_clock_i,
        lane_tx_o => tx_pad_s, lane_rx_i => rx_pad_s,
        lane_tx_clock_o => tx_clock_s, lane_rx_clock_o => rx_clock_s,
        tx_m_i => tx_m, tx_s_o => tx_s, rx_m_o => rx_m, rx_s_i => rx_s,
        pma_reset_n_i => (0 to lane_count_c-1 => '1'),
        apb_clock_o => open, apb_reset_n_i => reset_n_i,
        apb_m_i => nsl_amba.apb.transfer_idle(nsl_transceiver.cluster.csr_config_c),
        apb_s_o => open);
  end generate;

  with_coder: if raw_c generate
    quad: nsl_transceiver.cluster.transceiver_cluster
      generic map(config_c => cluster_config_c, ref_clock_c => ref_clock_c)
      port map(
        reset_n_i => reset_n_i,
        ref_clock_i(0) => ref_clock_i, ref_clock_i(1) => ref_clock_i,
        lane_tx_o => tx_pad_s, lane_rx_i => rx_pad_s,
        lane_tx_clock_o => tx_clock_s, lane_rx_clock_o => rx_clock_s,
        tx_m_i => line_tx_m, tx_s_o => line_tx_s, rx_m_o => line_rx_m, rx_s_i => line_rx_s,
        pma_reset_n_i => (0 to lane_count_c-1 => '1'),
        apb_clock_o => open, apb_reset_n_i => reset_n_i,
        apb_m_i => nsl_amba.apb.transfer_idle(nsl_transceiver.cluster.csr_config_c),
        apb_s_o => open);
  end generate;

  source: entity work.sample_source
    generic map(config_c => config_c)
    port map(clock_i => tx_clock_s(0), reset_n_i => tx_reset_n_s(0),
             stream_o => source_m, stream_i => source_s);

  tx: nsl_jesd204.adapter.adapter_transmitter
    generic map(config_c => config_c)
    port map(
      reset_n_i => tx_reset_n_s(0), clock_i => tx_clock_s(0),
      lane_o => tx_m, lane_i => tx_s, sync_n_i => sync_n,
      stream_i => source_m, stream_o => source_s, underrun_o => underrun);

  rx: nsl_jesd204.adapter.adapter_receiver
    generic map(config_c => config_c)
    port map(
      reset_n_i => reset_n_i, clock_i => sample_clock_i,
      lane_clock_i => rx_clock_s, lane_i => rx_m, lane_o => rx_s,
      sync_n_o => sync_n, stream_o => sink_m, status_o => status);

  checker: entity work.sample_checker
    generic map(
      name_c => name_c, config_c => config_c,
      beat_count_c => beat_count_c, restart_count_c => 2,
      flag_max_c => 5000, timeout_c => 60000)
    port map(clock_i => sample_clock_i, reset_n_i => reset_n_i,
             stream_i => sink_m, done_o => done_o);

end architecture;
