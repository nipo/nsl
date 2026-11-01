library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_memory, nsl_pcapng;
use nsl_pcapng.ring_writer_priv.all;

-- Frontend processes fragments and feeds a beat fifo and a descriptor
-- fifo, the engine turns them into AXI bursts and reports commits to
-- the register file once write responses are received.
entity ring_writer is
  generic(
    in_config_c : nsl_amba.axi4_stream.config_t;
    axi_config_c : nsl_amba.axi4_mm.config_t;
    apb_config_c : nsl_amba.apb.config_t;
    track_count_c : positive;
    alignment_l2_c : natural := 12;
    pen_c : natural := nsl_pcapng.pcapng.pcapng_pen_default_c
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;

    in_i : in nsl_amba.axi4_stream.master_t;
    in_o : out nsl_amba.axi4_stream.slave_t;

    axi_o : out nsl_amba.axi4_mm.master_t;
    axi_i : in nsl_amba.axi4_mm.slave_t;

    apb_i : in nsl_amba.apb.master_t;
    apb_o : out nsl_amba.apb.slave_t;

    irq_o : out std_ulogic
    );
end entity;

architecture beh of ring_writer is

  constant bus_bytes_c : natural := 2**axi_config_c.data_bus_width_l2;
  constant beat_w_c : natural := beat_width(bus_bytes_c);
  constant desc_w_c : natural := desc_width(axi_config_c.address_width);
  constant beat_depth_c : natural := 2 * 2**burst_beats_l2(axi_config_c) + 2;
  constant desc_depth_c : natural := 4;

  signal enable_s, start_s, frontend_idle_s, bus_error_s : std_ulogic;
  signal config_s : track_config_vector(0 to track_count_c-1);
  signal status_s : track_status_vector(0 to track_count_c-1);
  signal event_s : event_t;
  signal commit_s : commit_t;
  signal pushed_s, retired_s : unsigned(7 downto 0);

  signal fe_beat_s, en_beat_s : std_ulogic_vector(beat_w_c-1 downto 0);
  signal fe_beat_valid_s, fe_beat_ready_s, en_beat_valid_s, en_beat_ready_s : std_ulogic;
  signal fe_desc_s, en_desc_s : std_ulogic_vector(desc_w_c-1 downto 0);
  signal fe_desc_valid_s, fe_desc_ready_s, en_desc_valid_s, en_desc_ready_s : std_ulogic;

begin

  registers: nsl_pcapng.ring_writer_priv.ring_writer_registers
    generic map(
      apb_config_c => apb_config_c,
      axi_config_c => axi_config_c,
      track_count_c => track_count_c,
      alignment_l2_c => alignment_l2_c
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_i,

      apb_i => apb_i,
      apb_o => apb_o,
      irq_o => irq_o,

      enable_o => enable_s,
      start_o => start_s,
      config_o => config_s,

      status_i => status_s,
      event_i => event_s,
      frontend_idle_i => frontend_idle_s,
      pushed_i => pushed_s,
      commit_i => commit_s,
      retired_i => retired_s,
      bus_error_i => bus_error_s
      );

  frontend: nsl_pcapng.ring_writer_priv.ring_writer_frontend
    generic map(
      in_config_c => in_config_c,
      axi_config_c => axi_config_c,
      track_count_c => track_count_c,
      alignment_l2_c => alignment_l2_c,
      pen_c => pen_c
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_i,

      in_i => in_i,
      in_o => in_o,

      enable_i => enable_s,
      start_i => start_s,
      config_i => config_s,
      status_o => status_s,
      event_o => event_s,
      idle_o => frontend_idle_s,
      pushed_o => pushed_s,

      beat_o => fe_beat_s,
      beat_valid_o => fe_beat_valid_s,
      beat_ready_i => fe_beat_ready_s,

      desc_o => fe_desc_s,
      desc_valid_o => fe_desc_valid_s,
      desc_ready_i => fe_desc_ready_s
      );

  beat_fifo: nsl_memory.fifo.fifo_auto
    generic map(
      config_c => nsl_memory.fifo.fifo_config(
        data_width => beat_w_c,
        word_count => beat_depth_c)
      )
    port map(
      reset_n_i => reset_n_i,
      clock_i(0) => clock_i,

      out_data_o => en_beat_s,
      out_ready_i => en_beat_ready_s,
      out_valid_o => en_beat_valid_s,

      in_data_i => fe_beat_s,
      in_valid_i => fe_beat_valid_s,
      in_ready_o => fe_beat_ready_s
      );

  desc_fifo: nsl_memory.fifo.fifo_auto
    generic map(
      config_c => nsl_memory.fifo.fifo_config(
        data_width => desc_w_c,
        word_count => desc_depth_c)
      )
    port map(
      reset_n_i => reset_n_i,
      clock_i(0) => clock_i,

      out_data_o => en_desc_s,
      out_ready_i => en_desc_ready_s,
      out_valid_o => en_desc_valid_s,

      in_data_i => fe_desc_s,
      in_valid_i => fe_desc_valid_s,
      in_ready_o => fe_desc_ready_s
      );

  engine: nsl_pcapng.ring_writer_priv.ring_writer_engine
    generic map(
      axi_config_c => axi_config_c
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_i,

      axi_o => axi_o,
      axi_i => axi_i,

      beat_i => en_beat_s,
      beat_valid_i => en_beat_valid_s,
      beat_ready_o => en_beat_ready_s,

      desc_i => en_desc_s,
      desc_valid_i => en_desc_valid_s,
      desc_ready_o => en_desc_ready_s,

      commit_o => commit_s,
      retired_o => retired_s,
      bus_error_o => bus_error_s
      );

end architecture;
