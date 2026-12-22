library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_coresight, nsl_simulation;
use nsl_coresight.apb_transactor.all;
use nsl_simulation.logging.all;
use nsl_simulation.assertions.all;

-- APB accesses run SWD transfers on a DP with a memory AP: DP and AP
-- registers, memory, status of failed transfers.
entity tb is
end entity;

architecture arch of tb is

  constant dp_idr_c : unsigned(31 downto 0) := x"04567e11";
  constant ap_idr_c : unsigned(31 downto 0) := x"01234e11";
  constant config_c : nsl_amba.apb.config_t := nsl_amba.apb.apb3_config(
    address_width => 12,
    data_bus_width => 32,
    ready => true,
    err => false
    );

  constant DP_CTRL_STAT : integer := SWD_APB_REG_DP0 + 1;
  constant DP_SELECT : integer := SWD_APB_REG_DP0 + 2;
  constant DP_RDBUFF : integer := SWD_APB_REG_DP0 + 3;
  constant AP_CSW : integer := SWD_APB_REG_AP0 + 0;
  constant AP_TAR : integer := SWD_APB_REG_AP0 + 1;
  constant AP_DRW : integer := SWD_APB_REG_AP0 + 3;

  signal clock_s, reset_n_s : std_ulogic;
  signal done_s : std_ulogic_vector(0 to 0);
  signal apb_s : nsl_amba.apb.bus_t;

  signal master_s : nsl_coresight.swd.swd_master_bus;
  signal slave_s : nsl_coresight.swd.swd_slave_bus;
  -- Inverts what the master reads.
  signal corrupt_s : std_ulogic := '0';

begin

  host: process is
    procedure reg_write(reg : integer; value : unsigned(31 downto 0)) is
    begin
      nsl_amba.apb.apb_write(config_c, clock_s, apb_s.s, apb_s.m,
                             reg => reg, reg_lsb => 2, val => value);
    end procedure;

    procedure reg_read(reg : integer; value : out unsigned(31 downto 0)) is
      variable err : boolean;
    begin
      nsl_amba.apb.apb_read(config_c, clock_s, apb_s.s, apb_s.m,
                            reg => reg, reg_lsb => 2, val => value, err => err);
      assert not err report "read error" severity failure;
    end procedure;

    procedure swd_write(what : string; reg : integer; value : unsigned(31 downto 0)) is
      variable status : unsigned(31 downto 0);
    begin
      for try in 0 to 20
      loop
        reg_write(reg, value);
        reg_read(SWD_APB_REG_STATUS, status);
        exit when status /= 2;
      end loop;
      assert_equal(what & " status", to_integer(status), 1, failure);
    end procedure;

    procedure swd_read(what : string; reg : integer; value : out unsigned(31 downto 0)) is
      variable status : unsigned(31 downto 0);
    begin
      for try in 0 to 20
      loop
        reg_read(reg, value);
        reg_read(SWD_APB_REG_STATUS, status);
        exit when status /= 2;
      end loop;
      assert_equal(what & " status", to_integer(status), 1, failure);
    end procedure;

    procedure swd_check(what : string; reg : integer; expected : unsigned(31 downto 0)) is
      variable value : unsigned(31 downto 0);
    begin
      swd_read(what, reg, value);
      assert_equal(what, std_ulogic_vector(value), std_ulogic_vector(expected), failure);
    end procedure;

    procedure run(divisor : natural) is
      variable value : unsigned(31 downto 0);
    begin
      log_info("divisor " & integer'image(divisor));
      reg_write(SWD_APB_REG_DIVISOR, to_unsigned(divisor, 32));
      reg_read(SWD_APB_REG_DIVISOR, value);
      assert_equal("divisor", to_integer(value), divisor, failure);

      -- Line reset, JTAG to SWD, line reset, idle.
      reg_write(SWD_APB_REG_RUN_HIGH, to_unsigned(55, 32));
      reg_write(SWD_APB_REG_BITS1 + 15, x"0000e79e");
      reg_write(SWD_APB_REG_RUN_HIGH, to_unsigned(55, 32));
      reg_write(SWD_APB_REG_RUN_LOW, to_unsigned(7, 32));

      swd_check("DP IDR", SWD_APB_REG_DP0, dp_idr_c);
      swd_write("power up", DP_CTRL_STAT, x"50000000");
      swd_check("powered", DP_CTRL_STAT, x"f0000000");

      swd_write("select AP bank f", DP_SELECT, x"000000f0");
      -- The DP has nothing to return yet: data and its parity are
      -- undefined, only the acknowledge is meaningful.
      reg_read(AP_DRW, value);
      reg_read(SWD_APB_REG_STATUS, value);
      assert_equal("first AP read acknowledge", std_ulogic_vector(value(2 downto 0)), "001", failure);
      swd_check("AP IDR result", DP_RDBUFF, ap_idr_c);

      swd_write("select AP bank 0", DP_SELECT, x"00000000");
      swd_write("CSW", AP_CSW, x"23000052");
      swd_write("TAR", AP_TAR, x"00000100");
      swd_write("memory write", AP_DRW, x"12345678" + divisor);
      swd_write("memory write", AP_DRW, x"cafef00d" + divisor);
      swd_write("TAR", AP_TAR, x"00000100");
      swd_read("memory read", AP_DRW, value);
      swd_check("first word", AP_DRW, x"12345678" + divisor);
      swd_check("second word", DP_RDBUFF, x"cafef00d" + divisor);

      -- Operations may start on any cycle of the SWCLK period.
      for phase in 0 to divisor
      loop
        for i in 1 to phase
        loop
          wait until falling_edge(clock_s);
        end loop;
        swd_check("DP IDR, phase " & integer'image(phase), SWD_APB_REG_DP0, dp_idr_c);

        for i in 1 to phase
        loop
          wait until falling_edge(clock_s);
        end loop;
        reg_write(SWD_APB_REG_TURNAROUND, x"00000000");
        swd_check("DP IDR after turnaround, phase " & integer'image(phase), SWD_APB_REG_DP0, dp_idr_c);
      end loop;

      -- All inverted: acknowledge 1 reads 6, and parity is wrong, data
      -- having an even size.
      corrupt_s <= '1';
      reg_read(SWD_APB_REG_DP0, value);
      corrupt_s <= '0';
      reg_read(SWD_APB_REG_STATUS, value);
      assert_equal("corrupted status", to_integer(value), 14, failure);
      swd_check("DP IDR after an error", SWD_APB_REG_DP0, dp_idr_c);
    end procedure;
  begin
    done_s(0) <= '0';
    apb_s.m <= nsl_amba.apb.transfer_idle(config_c);
    wait until reset_n_s = '1';
    wait until falling_edge(clock_s);

    run(9);
    run(30);

    log_info("swd_apb_transactor OK");
    done_s(0) <= '1';
    wait;
  end process;

  watchdog: process is
  begin
    wait for 10 ms;
    assert done_s(0) = '1' report "timeout" severity failure;
    wait;
  end process;

  dut: nsl_coresight.apb_transactor.apb_dp_transactor
    generic map(
      config_c => config_c
      )
    port map(
      clock_i => clock_s,
      reset_n_i => reset_n_s,

      apb_i => apb_s.m,
      apb_o => apb_s.s,

      swd_o => master_s.o,
      swd_i => master_s.i
      );

  slave_s.i <= nsl_coresight.swd.to_slave(master_s.o);
  master_s.i.dio <= nsl_coresight.swd.to_master(slave_s.o).dio xor corrupt_s;

  target: block is
    constant axi_config_c : nsl_amba.axi4_mm.config_t
      := nsl_amba.axi4_mm.config(address_width => 32, data_bus_width => 32);
    signal gen_s, memap_s : nsl_coresight.dapbus.dapbus_bus;
    signal axi_s : nsl_amba.axi4_mm.bus_t;
    signal ctrl_s, stat_s : std_ulogic_vector(31 downto 0);
  begin
    dp: nsl_coresight.dp.swdp_sync
      generic map(
        idr => dp_idr_c
        )
      port map(
        ref_clock_i => clock_s,
        ref_reset_n_i => reset_n_s,

        swd_i => slave_s.i,
        swd_o => slave_s.o,

        dap_o => gen_s.ms,
        dap_i => gen_s.sm,

        ctrl_o => ctrl_s,
        stat_i => stat_s,
        abort_o => open
        );

    stat: process(ctrl_s) is
    begin
      stat_s <= ctrl_s;
      stat_s(27) <= ctrl_s(26);
      stat_s(29) <= ctrl_s(28);
      stat_s(31) <= ctrl_s(30);
    end process;

    interconnect: nsl_coresight.dapbus.dapbus_interconnect
      generic map(
        access_port_count => 1
        )
      port map(
        s_i => gen_s.ms,
        s_o => gen_s.sm,

        m_i(0) => memap_s.sm,
        m_o(0) => memap_s.ms
        );

    mem_ap: nsl_coresight.ap.ap_axi4_lite
      generic map(
        rom_base => x"00000000",
        config_c => axi_config_c,
        idr => ap_idr_c
        )
      port map(
        clk_i => clock_s,
        reset_n_i => reset_n_s,

        dbgen_i => ctrl_s(28),
        spiden_i => '1',

        dap_i => memap_s.ms,
        dap_o => memap_s.sm,

        axi_o => axi_s.m,
        axi_i => axi_s.s
        );

    mem: nsl_amba.ram.axi4_mm_lite_ram
      generic map(
        byte_size_l2_c => 12,
        config_c => axi_config_c
        )
      port map(
        clock_i => clock_s,
        reset_n_i => reset_n_s,

        axi_i => axi_s.m,
        axi_o => axi_s.s
        );
  end block;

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
