library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_bnoc, nsl_ti, nsl_spi, nsl_io, nsl_simulation, nsl_data;
use nsl_ti.ina229.all;
use nsl_data.bytestream.all;
use nsl_simulation.logging.all;

-- INA229 poller sharing a framed transactor with a second master
-- through a framed arbiter. The second master writes to another
-- slave while the poller runs. Register values read by the poller
-- and responses of the second master are checked, and polling must
-- stop while enable is low.
entity tb is
end tb;

architecture arch of tb is

  constant registers_c : register_mask_t := (
    REG_VBUS => true, REG_DIETEMP => true, REG_CURRENT => true, others => false);

  signal clock_s, reset_n_s : std_ulogic;
  signal done_s : std_ulogic_vector(0 to 0);

  signal poller_cmd_s, poller_rsp_s : nsl_bnoc.framed.framed_bus;
  signal host_cmd_s, host_rsp_s : nsl_bnoc.framed.framed_bus;
  signal cmd_s, rsp_s : nsl_bnoc.framed.framed_bus;
  signal sck_s, mosi_s, miso_s : std_logic;
  signal cs_n_o_s : nsl_io.io.opendrain_vector(0 to 1);
  signal mosi_o_s : nsl_io.io.tristated;

  signal enable_s : std_ulogic := '1';
  signal result_s : result_vector;

  -- Bits seen by the second slave
  signal other_bits_s : natural := 0;

  function model_value(address : natural) return std_ulogic_vector
  is
  begin
    case address is
      when 16#05# => return x"6400a0";
      when 16#06# => return x"000c80";
      when 16#07# => return x"fff9a0";
      when others => return x"ffffff";
    end case;
  end function;

  function expected(reg : register_t) return value_t
  is
  begin
    return model_value(register_address(reg));
  end function;

begin

  poller: nsl_ti.ina229.ina229_framed_poller
    generic map(
      registers_c => registers_c,
      slave_no_c => 0,
      -- 100 MHz clock, 25 MHz SCK
      divisor_c => sck_divisor(100.0e6, 25.0e6),
      frame_gap_c => 20
      )
    port map(
      reset_n_i => reset_n_s,
      clock_i => clock_s,
      enable_i => enable_s,
      cmd_o => poller_cmd_s.req,
      cmd_i => poller_cmd_s.ack,
      rsp_i => poller_rsp_s.req,
      rsp_o => poller_rsp_s.ack,
      result_o => result_s
      );

  arbiter: nsl_bnoc.framed.framed_arbitrer
    generic map(
      source_count => 2
      )
    port map(
      p_resetn => reset_n_s,
      p_clk => clock_s,
      p_cmd_val(0) => poller_cmd_s.req,
      p_cmd_val(1) => host_cmd_s.req,
      p_cmd_ack(0) => poller_cmd_s.ack,
      p_cmd_ack(1) => host_cmd_s.ack,
      p_rsp_val(0) => poller_rsp_s.req,
      p_rsp_val(1) => host_rsp_s.req,
      p_rsp_ack(0) => poller_rsp_s.ack,
      p_rsp_ack(1) => host_rsp_s.ack,
      p_target_cmd_val => cmd_s.req,
      p_target_cmd_ack => cmd_s.ack,
      p_target_rsp_val => rsp_s.req,
      p_target_rsp_ack => rsp_s.ack
      );

  transactor: nsl_spi.transactor.spi_framed_transactor
    generic map(
      slave_count_c => 2
      )
    port map(
      clock_i => clock_s,
      reset_n_i => reset_n_s,
      sck_o => sck_s,
      cs_n_o => cs_n_o_s,
      mosi_o => mosi_o_s,
      miso_i => miso_s,
      cmd_i => cmd_s.req,
      cmd_o => cmd_s.ack,
      rsp_o => rsp_s.req,
      rsp_i => rsp_s.ack
      );

  mosi_s <= mosi_o_s.v when mosi_o_s.en = '1' else 'Z';

  -- INA229 model, SPI mode 1: command byte (address, 0, read), then
  -- the register, MSB first. Data changes on SCK rising edges and is
  -- sampled on falling edges.
  ina229_model: process
    variable cmd : std_ulogic_vector(7 downto 0);
    variable data : std_ulogic_vector(23 downto 0);
    variable bytes, bits : natural;
    variable started : boolean := false;
  begin
    miso_s <= 'Z';
    if not started then
      wait until reset_n_s = '1' and cs_n_o_s(0).drain_n = '1';
      started := true;
    end if;
    wait until cs_n_o_s(0).drain_n = '0';
    assert sck_s = '0'
      report "SCK not idle low at select" severity failure;
    bits := 0;
    loop
      wait until rising_edge(sck_s) or cs_n_o_s(0).drain_n = '1';
      exit when cs_n_o_s(0).drain_n = '1';
      if bits < 8 then
        miso_s <= '1';
      elsif bits - 8 < bytes * 8 then
        miso_s <= data(bytes * 8 - 1 - (bits - 8));
      else
        miso_s <= '1';
      end if;
      wait until falling_edge(sck_s) or cs_n_o_s(0).drain_n = '1';
      exit when cs_n_o_s(0).drain_n = '1';
      cmd := cmd(6 downto 0) & mosi_s;
      bits := bits + 1;
      if bits = 8 then
        assert cmd(1 downto 0) = "01"
          report "Not a register read: " & nsl_data.text.to_hex_string(cmd) severity failure;
        data := model_value(to_integer(unsigned(cmd(7 downto 2))));
        if cmd(7 downto 2) = "000110" then
          bytes := 2;
          data := x"00" & data(15 downto 0);
        else
          bytes := 3;
        end if;
      end if;
    end loop;
    assert bits = 8 + bytes * 8
      report "INA229 frame of " & integer'image(bits) & " bits"
      severity failure;
  end process;

  other_model: process
  begin
    wait until falling_edge(sck_s) and cs_n_o_s(1).drain_n = '0';
    other_bits_s <= other_bits_s + 1;
  end process;

  stimulus: process
    variable strobes : natural;
    variable rsp : byte_string(0 to 15);
    variable rsp_len : natural;

    procedure wait_rounds(count : natural) is
    begin
      strobes := 0;
      while strobes < count
      loop
        wait until rising_edge(clock_s);
        if result_s(REG_CURRENT).strobe = '1' then
          strobes := strobes + 1;
        end if;
      end loop;
    end procedure;

    procedure check_values(what : string) is
    begin
      for reg in register_t
      loop
        if registers_c(reg) then
          assert result_s(reg).valid = '1'
            report what & ": " & register_t'image(reg) & " not read"
            severity failure;
          assert result_s(reg).value = expected(reg)
            report what & ": " & register_t'image(reg) & " reads "
            & nsl_data.text.to_hex_string(result_s(reg).value)
            severity failure;
        else
          assert result_s(reg).valid = '0'
            report what & ": " & register_t'image(reg) & " read"
            severity failure;
        end if;
      end loop;
    end procedure;

    -- Host frame: write two bytes to slave 1
    procedure host_frame is
      constant frame_c : byte_string := nsl_spi.transactor.spi_div(4)
                                        & nsl_spi.transactor.spi_select(1, mode => 0)
                                        & nsl_spi.transactor.spi_shift(from_hex("a55a"), false)
                                        & from_hex("07");
      variable sent : natural := 0;
      variable done : boolean := false;
    begin
      -- Responses come while the command goes, take both at once
      rsp_len := 0;
      host_rsp_s.ack.ready <= '1';
      while not done
      loop
        if sent <= frame_c'right then
          host_cmd_s.req.valid <= '1';
          host_cmd_s.req.data <= frame_c(sent);
          if sent = frame_c'right then
            host_cmd_s.req.last <= '1';
          else
            host_cmd_s.req.last <= '0';
          end if;
        else
          host_cmd_s.req.valid <= '0';
        end if;
        wait until rising_edge(clock_s);
        if host_cmd_s.req.valid = '1' and host_cmd_s.ack.ready = '1' then
          sent := sent + 1;
        end if;
        if host_rsp_s.req.valid = '1' then
          rsp(rsp_len) := host_rsp_s.req.data;
          rsp_len := rsp_len + 1;
          done := host_rsp_s.req.last = '1';
        end if;
      end loop;
      host_cmd_s.req.valid <= '0';
      host_rsp_s.ack.ready <= '0';

      assert rsp_len = 5
        report "Host response of " & integer'image(rsp_len) & " bytes"
        severity failure;
    end procedure;

  begin
    done_s <= "0";
    host_cmd_s.req.valid <= '0';
    host_rsp_s.ack.ready <= '0';
    wait until reset_n_s = '1';

    wait_rounds(2);
    check_values("First rounds");
    log_info("Poller reads enabled registers");

    assert sck_divisor(100.0e6) = 5 and sck_divisor(60.0e6) = 3
      and sck_divisor(50.0e6, 25.0e6) = 1 and sck_divisor(256.0e6, 1.0e6) = 128
      report "Bad SCK divisor" severity failure;

    for i in 1 to 4
    loop
      host_frame;
    end loop;
    assert other_bits_s = 4 * 16
      report "Second slave saw " & integer'image(other_bits_s) & " bits"
      severity failure;
    wait_rounds(2);
    check_values("With host traffic");
    log_info("Host frames interleave with polling");

    enable_s <= '0';
    wait for 10 us;
    strobes := 0;
    for i in 1 to 5000
    loop
      wait until rising_edge(clock_s);
      for reg in register_t
      loop
        if result_s(reg).strobe = '1' then
          strobes := strobes + 1;
        end if;
      end loop;
    end loop;
    assert strobes = 0
      report "Polling while disabled" severity failure;
    enable_s <= '1';
    wait_rounds(1);
    log_info("Polling holds while disabled");

    done_s <= "1";
    wait;
  end process;

  watchdog: process
  begin
    wait for 2 ms;
    assert false report "Timeout" severity failure;
    wait;
  end process;

  driver: nsl_simulation.driver.simulation_driver
    generic map(
      clock_count => 1,
      reset_count => 1,
      done_count => 1
      )
    port map(
      clock_period(0) => 10 ns,
      reset_duration(0) => 32 ns,
      reset_n_o(0) => reset_n_s,
      clock_o(0) => clock_s,
      done_i => done_s
      );

end architecture;
