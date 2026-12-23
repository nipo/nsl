library ieee;
use ieee.std_logic_1164.all;

library nsl_transceiver, nsl_fixed_point, nsl_jesd204, nsl_memory,
  nsl_clocking, nsl_data, nsl_logic;
use nsl_data.bytestream.all;
use nsl_logic.bool.all;
use nsl_jesd204.jesd204.all;
use nsl_jesd204.link.all;
use nsl_jesd204.adapter.all;

entity adapter_receiver is
  generic(
    config_c : nsl_jesd204.jesd204.config_t
    );
  port(
    reset_n_i : in std_ulogic;
    clock_i : in std_ulogic;

    lane_clock_i : in std_ulogic_vector(0 to config_c.lane_count-1);
    lane_i : in nsl_transceiver.lane.rx_master_vector(0 to config_c.lane_count-1);
    lane_o : out nsl_transceiver.lane.rx_slave_vector(0 to config_c.lane_count-1);

    sync_n_o : out std_ulogic;

    stream_o : out nsl_fixed_point.stream.master_vector(0 to config_c.stream_count-1);

    status_o : out nsl_jesd204.adapter.rx_status_t
    );
end entity;

-- Lanes write to one buffer each. The reader skips words until all
-- buffers have an alignment mark in front, then takes from all at
-- once.
--
-- With 64b/66b, marks come back every extended multiblock and lanes
-- could get aligned on different ones. The buffer of the lane ahead
-- cannot hold the difference then. It overflows, and all starts
-- again.
architecture beh of adapter_receiver is

  constant lane_count_c : positive := config_c.lane_count;
  constant width_c : positive := config_c.lane_octet_count;
  constant beat_c : positive := beat_octet_count(config_c);
  constant is_8b10b_c : boolean := config_c.encoding = JESD204_8B10B;

  -- About 13 words of this are spent on telling the writer about
  -- words read. What is left has to hold the difference between
  -- lanes, but not a whole extended multiblock, 32 words at least,
  -- minus this difference.
  constant buffer_word_count_c : positive := 32;

  -- Error flag then octet, for each octet
  constant symbol_width_c : positive := 9;
  constant word_width_c : positive := width_c * symbol_width_c;

  subtype lanes_t is std_ulogic_vector(0 to lane_count_c-1);
  constant all_c : lanes_t := (others => '1');
  constant none_c : lanes_t := (others => '0');

  type state_t is (
    ST_RESET,
    ST_LOCK,
    ST_ALIGN,
    ST_RUN
    );

  type regs_t is
  record
    state : state_t;
    hold : natural range 0 to 255;
    enable : std_ulogic;
    sync_n : std_ulogic;
    clear : std_ulogic;
    restart : std_ulogic;
    lane_error : lanes_t;
    stream : nsl_fixed_point.stream.master_vector(0 to config_c.stream_count-1);
  end record;

  signal r, rin : regs_t;

  -- On clock_i, by logical lane
  signal locked_s, overflow_s, mismatch_s, corrected_s : lanes_t;
  signal valid_s, start_s, bad_s, ready_s : lanes_t;
  signal words_s : std_ulogic_vector(0 to lane_count_c*word_width_c-1);
  signal words_valid_s : std_ulogic;

  signal beat_s : std_ulogic_vector(0 to lane_count_c*beat_c*symbol_width_c-1);
  signal beat_valid_s : std_ulogic;

begin

  lanes: for l in 0 to lane_count_c-1 generate
    constant index_c : natural := config_c.lane_map(l);

    signal reset_n_s : std_ulogic;
    signal enable_s : std_ulogic;
    signal word_s : rx_word_t;
    signal status_s : nsl_jesd204.link.rx_status_t;
    signal in_data_s, out_data_s : std_ulogic_vector(word_width_c downto 0);
    signal in_ready_s : std_ulogic;
    -- Symbols from left to right
    signal symbols_s : std_ulogic_vector(0 to word_width_c-1);
    signal overflow_r : std_ulogic;
  begin
    reset_sync: nsl_clocking.async.async_edge
      port map(
        clock_i => lane_clock_i(index_c),
        data_i => reset_n_i,
        data_o => reset_n_s
        );

    enable_sync: nsl_clocking.async.async_sampler
      generic map(data_width_c => 1)
      port map(
        clock_i => lane_clock_i(index_c),
        data_i(0) => r.enable,
        data_o(0) => enable_s
        );

    link_8b10b: if is_8b10b_c generate
      receiver: nsl_jesd204.link.lane_receiver_8b10b
        generic map(config_c => config_c)
        port map(
          clock_i => lane_clock_i(index_c),
          reset_n_i => reset_n_s,
          enable_i => enable_s,
          lane_i => lane_i(index_c),
          lane_o => lane_o(index_c),
          word_o => word_s,
          status_o => status_s
          );
    end generate;

    link_64b66b: if not is_8b10b_c generate
      receiver: nsl_jesd204.link.lane_receiver_64b66b
        generic map(config_c => config_c)
        port map(
          clock_i => lane_clock_i(index_c),
          reset_n_i => reset_n_s,
          enable_i => enable_s,
          lane_i => lane_i(index_c),
          lane_o => lane_o(index_c),
          word_o => word_s,
          status_o => status_s
          );
    end generate;

    pack: process(word_s) is
    begin
      in_data_s(word_width_c) <= word_s.start;
      for i in 0 to width_c-1 loop
        in_data_s(i*symbol_width_c+8) <= word_s.error(i);
        in_data_s(i*symbol_width_c+7 downto i*symbol_width_c) <= word_s.data(i);
      end loop;
    end process;

    fifo: nsl_memory.fifo.fifo_homogeneous
      generic map(
        data_width_c => word_width_c + 1,
        word_count_c => buffer_word_count_c,
        clock_count_c => 2
        )
      port map(
        reset_n_i => reset_n_i,
        clock_i(0) => lane_clock_i(index_c),
        clock_i(1) => clock_i,

        in_data_i => in_data_s,
        in_valid_i => word_s.valid,
        in_ready_o => in_ready_s,

        out_data_o => out_data_s,
        out_ready_i => ready_s(l),
        out_valid_o => valid_s(l)
        );

    -- Stays until the lane is told to stop
    overflow: process(lane_clock_i(index_c), reset_n_s) is
    begin
      if rising_edge(lane_clock_i(index_c)) then
        if enable_s = '0' then
          overflow_r <= '0';
        elsif word_s.valid = '1' and in_ready_s = '0' then
          overflow_r <= '1';
        end if;
      end if;
      if reset_n_s = '0' then
        overflow_r <= '0';
      end if;
    end process;

    status_sync: nsl_clocking.async.async_sampler
      generic map(data_width_c => 3)
      port map(
        clock_i => clock_i,
        data_i(0) => status_s.locked,
        data_i(1) => status_s.mismatch,
        data_i(2) => overflow_r,
        data_o(0) => locked_s(l),
        data_o(1) => mismatch_s(l),
        data_o(2) => overflow_s(l)
        );

    corrected_sync: nsl_clocking.interdomain.interdomain_tick
      port map(
        input_clock_i => lane_clock_i(index_c),
        output_clock_i => clock_i,
        input_reset_n_i => reset_n_s,
        tick_i => status_s.corrected,
        tick_o => corrected_s(l)
        );

    unpack: process(out_data_s) is
      variable bad : std_ulogic;
    begin
      bad := '0';
      start_s(l) <= out_data_s(word_width_c);
      for i in 0 to width_c-1 loop
        bad := bad or out_data_s(i*symbol_width_c+8);
        for b in 0 to symbol_width_c-1 loop
          symbols_s(i*symbol_width_c+b)
            <= out_data_s(i*symbol_width_c+symbol_width_c-1-b);
        end loop;
      end loop;
      bad_s(l) <= bad;
    end process;

    words_s(l*word_width_c to (l+1)*word_width_c-1) <= symbols_s;
  end generate;

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;
    if reset_n_i = '0' then
      r.state <= ST_RESET;
      r.hold <= 255;
      r.enable <= '0';
      r.sync_n <= '0';
      r.clear <= '1';
      r.restart <= '1';
      r.lane_error <= (others => '0');
      for i in r.stream'range loop
        r.stream(i).valid <= '0';
      end loop;
    end if;
  end process;

  transition: process(r, locked_s, overflow_s, valid_s, start_s, bad_s,
                      beat_s, beat_valid_s) is
    variable octets : byte_string(0 to lane_count_c*beat_c-1);
    variable errors : std_ulogic_vector(0 to lane_count_c*beat_c-1);
  begin
    rin <= r;
    rin.lane_error <= (others => '0');

    case r.state is
      when ST_RESET =>
        rin.enable <= '0';
        rin.sync_n <= '0';
        rin.clear <= '1';
        rin.restart <= '1';
        if r.hold /= 0 then
          rin.hold <= r.hold - 1;
        elsif valid_s = none_c then
          rin.enable <= '1';
          rin.state <= ST_LOCK;
        end if;

      when ST_LOCK =>
        if locked_s = all_c then
          rin.sync_n <= '1';
          rin.state <= ST_ALIGN;
        end if;

      when ST_ALIGN =>
        if valid_s = all_c and start_s = all_c then
          rin.clear <= '0';
          rin.state <= ST_RUN;
        end if;

      when ST_RUN =>
        if valid_s = all_c then
          rin.lane_error <= bad_s;
          if start_s /= all_c and start_s /= none_c then
            rin.state <= ST_RESET;
          end if;
        end if;
    end case;

    if (r.state = ST_ALIGN or r.state = ST_RUN)
      and (locked_s /= all_c or overflow_s /= none_c) then
      rin.state <= ST_RESET;
    end if;

    if r.state /= ST_RESET then
      rin.hold <= 255;
    end if;

    -- Samples
    for l in octets'range loop
      errors(l) := beat_s(l*symbol_width_c);
      octets(l) := beat_s(l*symbol_width_c+1 to l*symbol_width_c+8);
    end loop;
    if beat_valid_s = '1' and r.state = ST_RUN then
      rin.restart <= '0';
    end if;
    for i in r.stream'range loop
      rin.stream(i) <= to_stream(config_c, i, octets, errors, r.restart,
                                 beat_valid_s and to_logic(r.state = ST_RUN));
    end loop;
  end process;

  reader: process(r, valid_s, start_s) is
  begin
    words_valid_s <= '0';
    case r.state is
      when ST_RESET | ST_LOCK =>
        ready_s <= (others => '1');
      when ST_ALIGN =>
        ready_s <= not start_s;
      when ST_RUN =>
        ready_s <= (others => '0');
        if valid_s = all_c then
          ready_s <= (others => '1');
          words_valid_s <= '1';
        end if;
    end case;
  end process;

  gearbox: nsl_jesd204.adapter.adapter_gearbox
    generic map(
      lane_count_c => lane_count_c,
      symbol_width_c => symbol_width_c,
      in_count_c => width_c,
      out_count_c => beat_c
      )
    port map(
      reset_n_i => reset_n_i,
      clock_i => clock_i,
      clear_i => r.clear,

      in_data_i => words_s,
      in_valid_i => words_valid_s,
      in_ready_o => open,

      out_data_o => beat_s,
      out_valid_o => beat_valid_s,
      out_ready_i => '1',
      low_o => open
      );

  sync_n_o <= r.sync_n;
  stream_o <= r.stream;

  status: process(r, locked_s, mismatch_s, corrected_s) is
  begin
    status_o.up <= to_logic(r.state = ST_RUN);
    status_o.mismatch <= to_logic(mismatch_s /= none_c);
    status_o.lane_locked <= (others => '0');
    status_o.lane_error <= (others => '0');
    status_o.lane_corrected <= (others => '0');
    status_o.lane_locked(lanes_t'range) <= locked_s;
    status_o.lane_error(lanes_t'range) <= r.lane_error;
    status_o.lane_corrected(lanes_t'range) <= corrected_s;
  end process;

end architecture;
