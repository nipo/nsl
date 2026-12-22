library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_wishbone, nsl_simulation;
use nsl_wishbone.wishbone.all;
use nsl_wishbone.testing.all;
use nsl_simulation.logging.all;

-- Registers behind bridges, one for each Wishbone classic mode, with a
-- growing number of APB wait states.  Reads from register 8 on fail.
entity tb is
end entity;

architecture arch of tb is

  constant apb_config_c : nsl_amba.apb.config_t := nsl_amba.apb.apb3_config(
    address_width => 12,
    data_bus_width => 32,
    ready => true,
    err => true
    );

  type bus_type_vector is array(natural range <>) of wb_bus_type_t;
  constant bus_types_c : bus_type_vector(0 to 1) := (WB_CLASSIC_STANDARD, WB_CLASSIC_PIPELINED);

  signal clock_s, reset_n_s : std_ulogic;
  signal done_s : std_ulogic_vector(bus_types_c'range);

begin

  buses: for b in bus_types_c'range
  generate
    constant wb_config_c : wb_config_t := (
      version => WB_B4,
      bus_type => bus_types_c(b),
      adr_width => 32,
      port_size_l2 => 5,
      port_granularity_l2 => 3,
      max_op_size_l2 => 5,
      endian => WB_ENDIAN_LITTLE,
      error_supported => true,
      retry_supported => false,
      tga_width => 0,
      req_tgd_width => 0,
      ack_tgd_width => 0,
      tgc_width => 0,
      timeout => 1024,
      burst_supported => false,
      wrap_supported => false
      );

    shared variable queue : wb_test_queue_root;
    signal wb_s : wb_bus_t;
    signal apb_s : nsl_amba.apb.bus_t;
    signal reg_no_s : integer range 0 to 15;
    signal w_value_s, r_value_s : unsigned(31 downto 0);
    signal w_strobe_s, r_strobe_s, ready_s, error_s : std_ulogic;
    type reg_vector is array(0 to 7) of unsigned(31 downto 0);
    signal regs_s : reg_vector := (others => (others => '0'));
    signal write_count_s : natural := 0;
    signal waited_s : natural := 0;
    signal wait_states_s : natural := 0;
  begin

    bus_master: process is
    begin
      wb_test_queue_init(queue);
      wb_test_queue_worker(wb_config_c, wb_s.req, wb_s.ack, clock_s, queue);
    end process;

    host: process is
      variable term : wb_term_t;
      variable data : std_ulogic_vector(31 downto 0);
      variable writes : natural;

      function pattern(w, i : natural) return std_ulogic_vector is
      begin
        return std_ulogic_vector(unsigned'(x"c0de0000") + w * 256 + i * 17);
      end function;
    begin
      done_s(b) <= '0';
      wait for 5 ns;
      wait until reset_n_s = '1';
      wait until rising_edge(clock_s);

      for w in 0 to 5
      loop
        wait_states_s <= w;

        for i in reg_vector'range
        loop
          wb_test_write(queue, wb_config_c, to_unsigned(16#40000000# + i * 4, 32),
                        pattern(w, i), x"f", term);
          assert term = WB_TERM_ACK report "write not acknowledged" severity failure;
        end loop;

        for i in reg_vector'range
        loop
          assert std_ulogic_vector(regs_s(i)) = pattern(w, i)
            report "register not written" severity failure;
          wb_test_read(queue, wb_config_c, to_unsigned(16#40000000# + i * 4, 32), data, term);
          assert term = WB_TERM_ACK report "read not acknowledged" severity failure;
          assert data = pattern(w, i) report "bad data read" severity failure;
        end loop;

        wb_test_read(queue, wb_config_c, x"40000020", data, term);
        assert term = WB_TERM_ERROR report "read error lost" severity failure;

        writes := write_count_s;
        wb_test_write(queue, wb_config_c, x"40000004", x"ffffffff", x"3", term);
        assert term = WB_TERM_ERROR report "partial write not refused" severity failure;
        wb_test_read(queue, wb_config_c, x"40000004", data, term);
        assert data = pattern(w, 1) and write_count_s = writes
          report "partial write reached the register" severity failure;
      end loop;

      assert write_count_s = 6 * 8 report "bad write count" severity failure;

      log_info("bus " & integer'image(b) & " OK");
      done_s(b) <= '1';
      wait;
    end process;

    dut: nsl_wishbone.apb_bridge.wishbone_apb_bridge
      generic map(
        wb_config_c => wb_config_c,
        apb_config_c => apb_config_c
        )
      port map(
        clock_i => clock_s,
        reset_n_i => reset_n_s,

        wb_i => wb_s.req,
        wb_o => wb_s.ack,

        apb_o => apb_s.m,
        apb_i => apb_s.s
        );

    regmap: nsl_amba.apb.apb_regmap
      generic map(
        config_c => apb_config_c,
        reg_count_l2_c => 4
        )
      port map(
        clock_i => clock_s,
        reset_n_i => reset_n_s,

        apb_i => apb_s.m,
        apb_o => apb_s.s,

        reg_no_o => reg_no_s,
        w_value_o => w_value_s,
        w_strobe_o => w_strobe_s,
        w_ready_i => ready_s,
        r_value_i => r_value_s,
        r_strobe_o => r_strobe_s,
        r_valid_i => ready_s,
        r_error_i => error_s
        );

    ready_s <= '1' when waited_s = wait_states_s else '0';
    error_s <= '1' when reg_no_s >= 8 else '0';
    r_value_s <= regs_s(reg_no_s mod 8);

    slave: process(clock_s) is
    begin
      if rising_edge(clock_s) then
        waited_s <= 0;
        if (w_strobe_s = '1' or r_strobe_s = '1') and ready_s = '0' then
          waited_s <= waited_s + 1;
        end if;
        if w_strobe_s = '1' and ready_s = '1' then
          regs_s(reg_no_s mod 8) <= w_value_s;
          write_count_s <= write_count_s + 1;
        end if;
      end if;
    end process;

  end generate;

  watchdog: process is
  begin
    wait for 1 ms;
    assert done_s = "11" report "timeout" severity failure;
    wait;
  end process;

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

end architecture;
