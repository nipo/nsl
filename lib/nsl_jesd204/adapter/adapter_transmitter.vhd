library ieee;
use ieee.std_logic_1164.all;

library nsl_transceiver, nsl_fixed_point, nsl_jesd204, nsl_clocking,
  nsl_data, nsl_logic;
use nsl_data.bytestream.all;
use nsl_logic.bool.all;
use nsl_jesd204.jesd204.all;
use nsl_jesd204.adapter.all;

entity adapter_transmitter is
  generic(
    config_c : nsl_jesd204.jesd204.config_t
    );
  port(
    reset_n_i : in std_ulogic;
    clock_i : in std_ulogic;

    lane_o : out nsl_transceiver.lane.tx_master_vector(0 to config_c.lane_count-1);
    lane_i : in nsl_transceiver.lane.tx_slave_vector(0 to config_c.lane_count-1);

    sync_n_i : in std_ulogic := '1';

    stream_i : in nsl_fixed_point.stream.master_vector(0 to config_c.stream_count-1);
    stream_o : out nsl_fixed_point.stream.slave_vector(0 to config_c.stream_count-1);

    underrun_o : out std_ulogic
    );
end entity;

architecture beh of adapter_transmitter is

  constant lane_count_c : positive := config_c.lane_count;
  constant width_c : positive := config_c.lane_octet_count;
  constant beat_c : positive := beat_octet_count(config_c);

  type regs_t is
  record
    -- Lanes only start with samples to send, all in the same cycle
    start_n : std_ulogic;
    underrun : std_ulogic;
  end record;

  signal r, rin : regs_t;

  signal beat_s : std_ulogic_vector(0 to lane_count_c*beat_c*8-1);
  signal words_s : std_ulogic_vector(0 to lane_count_c*width_c*8-1);
  signal beat_valid_s, beat_ready_s, words_valid_s, low_s : std_ulogic;
  signal samples_valid_s, lanes_ready_s : std_ulogic;
  signal sync_n_s : std_ulogic;
  signal take_s : std_ulogic_vector(0 to lane_count_c-1);

begin

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;
    if reset_n_i = '0' then
      r.start_n <= '0';
      r.underrun <= '0';
    end if;
  end process;

  transition: process(r, words_valid_s, take_s, low_s,
                      samples_valid_s, beat_ready_s) is
  begin
    rin <= r;
    rin.underrun <= '0';

    if words_valid_s = '1' then
      rin.start_n <= '1';
    end if;
    if take_s(0) = '1' and low_s = '1'
      and samples_valid_s = '0' and beat_ready_s = '1' then
      rin.underrun <= '1';
    end if;
  end process;

  underrun_o <= r.underrun;

  handshake: process(stream_i, lane_i, beat_ready_s) is
    variable valid, ready : std_ulogic;
  begin
    valid := '1';
    for i in stream_i'range loop
      valid := valid and stream_i(i).valid;
    end loop;
    samples_valid_s <= valid;

    for i in stream_o'range loop
      stream_o(i) <= nsl_fixed_point.stream.accept(
        tx_stream_config(config_c), valid = '1' and beat_ready_s = '1');
    end loop;

    ready := '1';
    for i in lane_i'range loop
      ready := ready and lane_i(i).ready;
    end loop;
    lanes_ready_s <= ready;
  end process;

  -- Zeros stand for samples that did not come in time
  beat_valid_s <= samples_valid_s or (low_s and take_s(0));

  pack: process(stream_i, samples_valid_s) is
    variable octets : byte_string(0 to lane_count_c*beat_c-1);
  begin
    octets := from_streams(config_c, stream_i);
    for i in octets'range loop
      if samples_valid_s = '1' then
        beat_s(i*8 to i*8+7) <= octets(i);
      else
        beat_s(i*8 to i*8+7) <= x"00";
      end if;
    end loop;
  end process;

  gearbox: nsl_jesd204.adapter.adapter_gearbox
    generic map(
      lane_count_c => lane_count_c,
      symbol_width_c => 8,
      in_count_c => beat_c,
      out_count_c => width_c
      )
    port map(
      reset_n_i => reset_n_i,
      clock_i => clock_i,

      in_data_i => beat_s,
      in_valid_i => beat_valid_s,
      in_ready_o => beat_ready_s,

      out_data_o => words_s,
      out_valid_o => words_valid_s,
      out_ready_i => take_s(0),
      low_o => low_s
      );

  sync: nsl_clocking.async.async_sampler
    generic map(data_width_c => 1)
    port map(
      clock_i => clock_i,
      data_i(0) => sync_n_i,
      data_o(0) => sync_n_s
      );

  lanes: for l in 0 to lane_count_c-1 generate
    signal data_s : byte_string(0 to width_c-1);
    signal lane_s : nsl_transceiver.lane.tx_slave_t;
  begin
    unpack: process(words_s) is
    begin
      for i in 0 to width_c-1 loop
        data_s(i) <= words_s((l*width_c+i)*8 to (l*width_c+i)*8+7);
      end loop;
    end process;

    paced: process(lane_i, lanes_ready_s) is
    begin
      lane_s <= lane_i(config_c.lane_map(l));
      lane_s.ready <= lanes_ready_s;
    end process;

    link_8b10b: if config_c.encoding = JESD204_8B10B generate
      transmitter: nsl_jesd204.link.lane_transmitter_8b10b
        generic map(config_c => config_c, lane_c => l)
        port map(
          clock_i => clock_i,
          reset_n_i => r.start_n,
          sync_n_i => sync_n_s,
          data_i => data_s,
          take_o => take_s(l),
          lane_o => lane_o(config_c.lane_map(l)),
          lane_i => lane_s
          );
    end generate;

    link_64b66b: if config_c.encoding = JESD204_64B66B generate
      transmitter: nsl_jesd204.link.lane_transmitter_64b66b
        generic map(config_c => config_c, lane_c => l)
        port map(
          clock_i => clock_i,
          reset_n_i => r.start_n,
          data_i => data_s,
          take_o => take_s(l),
          lane_o => lane_o(config_c.lane_map(l)),
          lane_i => lane_s
          );
    end generate;
  end generate;

end architecture;
