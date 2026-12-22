library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_jtag, nsl_simulation;
use nsl_jtag.apb_transactor.all;
use nsl_jtag.jtag.all;
use nsl_simulation.logging.all;
use nsl_simulation.assertions.all;

-- APB accesses run JTAG operations on a simulation TAP: identification
-- code at several shift sizes, data shifted through, instruction and
-- bypass registers.
entity tb is
end entity;

architecture arch of tb is

  constant idcode_c : std_ulogic_vector(31 downto 0) := x"87654321";
  constant config_c : nsl_amba.apb.config_t := nsl_amba.apb.apb3_config(
    address_width => 12,
    data_bus_width => 32,
    ready => true,
    err => false
    );

  signal clock_s, reset_n_s : std_ulogic;
  signal done_s : std_ulogic_vector(0 to 0);
  signal apb_s : nsl_amba.apb.bus_t;

  signal ate_o_s : jtag_ate_o;
  signal ate_i_s : jtag_ate_i;
  signal tap_o_s : jtag_tap_o;
  signal tap_i_s : jtag_tap_i;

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

    procedure shift_check(what : string;
                          tdi, tdo : unsigned) is
      variable value : unsigned(31 downto 0);
    begin
      reg_write(JTAG_APB_REG_SHIFT1 + tdi'length - 1, resize(tdi, 32));
      reg_read(JTAG_APB_REG_SHIFT1, value);
      assert_equal(what,
                   std_ulogic_vector(value(tdo'length-1 downto 0)),
                   std_ulogic_vector(tdo), failure);
    end procedure;

    procedure run(divisor : natural) is
      variable value : unsigned(31 downto 0);
    begin
      log_info("divisor " & integer'image(divisor));
      reg_write(JTAG_APB_REG_DIVISOR, to_unsigned(divisor, 32));
      reg_read(JTAG_APB_REG_DIVISOR, value);
      assert_equal("divisor", to_integer(value), divisor, failure);

      reg_write(JTAG_APB_REG_RESET, to_unsigned(4, 32));
      reg_write(JTAG_APB_REG_RTI, to_unsigned(0, 32));

      reg_write(JTAG_APB_REG_DR_CAPTURE, x"00000000");
      shift_check("idcode", unsigned'(x"deadbeef"), unsigned(idcode_c));
      shift_check("data shifted through", unsigned'(x"00000000"), unsigned'(x"deadbeef"));

      reg_write(JTAG_APB_REG_DR_CAPTURE, x"00000000");
      shift_check("idcode, first bit", unsigned'("0"), unsigned(idcode_c(0 downto 0)));
      shift_check("idcode, 7 bits", unsigned'("0000000"), unsigned(idcode_c(7 downto 1)));
      shift_check("idcode, 24 bits", unsigned'(x"000000"), unsigned(idcode_c(31 downto 8)));

      -- Bypass, from Shift-DR.
      reg_write(JTAG_APB_REG_IR_CAPTURE, x"00000000");
      shift_check("instruction capture", unsigned'(x"f"), unsigned'(x"1"));
      reg_write(JTAG_APB_REG_RTI, to_unsigned(31, 32));
      reg_write(JTAG_APB_REG_DR_CAPTURE, x"00000000");
      shift_check("bypass", unsigned'(x"a5c3"), unsigned'(x"4b86"));
    end procedure;

    variable value : unsigned(31 downto 0);
  begin
    done_s(0) <= '0';
    apb_s.m <= nsl_amba.apb.transfer_idle(config_c);
    wait until reset_n_s = '1';
    wait until falling_edge(clock_s);

    -- No capture, no TAP state either: nothing meaningful is read, but
    -- the bus is not held.
    reg_write(JTAG_APB_REG_DIVISOR, x"00000000");
    reg_write(JTAG_APB_REG_DR_CAPTURE, x"00000000");
    reg_write(JTAG_APB_REG_SHIFT32, x"ffffffff");
    reg_read(JTAG_APB_REG_SHIFT1, value);

    run(1);
    run(0);
    run(20);

    log_info("jtag_apb_transactor OK");
    done_s(0) <= '1';
    wait;
  end process;

  watchdog: process is
  begin
    wait for 1 ms;
    assert done_s(0) = '1' report "timeout" severity failure;
    wait;
  end process;

  dut: nsl_jtag.apb_transactor.apb_jtag_transactor
    generic map(
      config_c => config_c
      )
    port map(
      clock_i => clock_s,
      reset_n_i => reset_n_s,

      apb_i => apb_s.m,
      apb_o => apb_s.s,

      jtag_o => ate_o_s,
      jtag_i => ate_i_s
      );

  ate_i_s <= to_ate(tap_o_s);
  tap_i_s <= to_tap(ate_o_s);
  tap_o_s.tdo.en <= '1';

  tap: nsl_simulation.jtag.jtag_sim_tap
    generic map(
      idcode_c => idcode_c,
      idcode_instruction_c => x"2",
      user0_instruction_c => x"8"
      )
    port map(
      tck_i => tap_i_s.tck,
      tms_i => tap_i_s.tms,
      tdi_i => tap_i_s.tdi,
      tdo_o => tap_o_s.tdo.v
      );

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
