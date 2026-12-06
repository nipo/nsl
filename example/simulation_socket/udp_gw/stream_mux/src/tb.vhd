library ieee;
use ieee.std_logic_1164.all;

library nsl_amba, nsl_simulation;
use nsl_amba.stream_mux.all;

-- A stream mux device behind a UDP socket, every channel looped back:
-- what the host sends on channel c comes back on channel c, through a
-- FIFO, user bits and all. One UDP datagram is one link frame. The UDP
-- gateway has no flow control of its own, so everything rests on the
-- mux's credit.
--
-- Listens on UDP port 4260. The host end is acrobe's
-- acrobe.component.nsl.stream_mux, at udp/127.0.0.1:4260/stream_mux.
--
-- The simulation never ends; kill the simulator when done.
entity tb is
end tb;

architecture arch of tb is

  constant channels_c : natural := 4;

  signal clock_s, reset_n_s : std_ulogic;
  signal done_s : std_ulogic_vector(0 to 0) := (others => '0');

  signal rx_s, tx_s : nsl_amba.axi4_stream.bus_t;
  signal h2d_m_s, d2h_m_s : nsl_amba.axi4_stream.master_vector(0 to channels_c-1);
  signal h2d_s_s, d2h_s_s : nsl_amba.axi4_stream.slave_vector(0 to channels_c-1);

begin

  net: nsl_amba.stream_to_udp.axi4_stream_udp_gateway
    generic map(
      config_c => link_config_c,
      bind_port_c => 4260
      )
    port map(
      clock_i => clock_s,
      reset_n_i => reset_n_s,

      tx_i => tx_s.m,
      tx_o => tx_s.s,

      rx_o => rx_s.m,
      rx_i => rx_s.s
      );

  mux: nsl_amba.stream_mux.axi4_stream_mux_device
    generic map(
      h2d_channel_count_c => channels_c,
      d2h_channel_count_c => channels_c,
      max_payload_c => 64,
      h2d_depth_c => 256,
      d2h_depth_c => 256,
      refresh_cycles_c => 2000
      )
    port map(
      clock_i => clock_s,
      reset_n_i => reset_n_s,

      rx_i => rx_s.m,
      rx_o => rx_s.s,
      tx_o => tx_s.m,
      tx_i => tx_s.s,

      h2d_o => h2d_m_s,
      h2d_i => h2d_s_s,
      d2h_i => d2h_m_s,
      d2h_o => d2h_s_s
      );

  loopback: for i in 0 to channels_c-1
  generate
    fifo: nsl_amba.stream_fifo.axi4_stream_fifo
      generic map(
        config_c => channel_config_c,
        depth_c => 64,
        clock_count_c => 1
        )
      port map(
        clock_i(0) => clock_s,
        reset_n_i => reset_n_s,

        in_i => h2d_m_s(i),
        in_o => h2d_s_s(i),
        in_free_o => open,

        out_o => d2h_m_s(i),
        out_i => d2h_s_s(i),
        out_available_o => open
        );
  end generate;

  driver: nsl_simulation.driver.simulation_driver
    generic map(
      clock_count => 1,
      reset_count => 1,
      done_count => done_s'length
      )
    port map(
      clock_period(0) => 10 ns,
      reset_duration(0) => 42 ns,
      reset_n_o(0) => reset_n_s,
      clock_o(0) => clock_s,
      done_i => done_s
      );

end;
