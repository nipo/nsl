library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity tb is
end tb;

library nsl_jtag, nsl_amba, nsl_simulation, nsl_data, nsl_event, nsl_math;
use nsl_data.bytestream.all;

-- Shifts a long TDI-only byte string with the fastest tick (one every
-- other clock cycle, TCK at a quarter of the clock) and reports the
-- TCK cycles against the TCK periods the shift took. The transactor
-- spends some ticks per byte of the shift between bytes: the shift
-- fails below 80% of TCK periods with a cycle.
architecture arch of tb is

  constant cfg_c: nsl_amba.axi4_stream.config_t := nsl_amba.axi4_stream.config(1, last => true);
  constant byte_count_c : natural := 4095;
  constant tick_period_m1_c : natural := 1;

  signal s_cmd, s_rsp : nsl_amba.axi4_stream.bus_t;
  signal ate_o : nsl_jtag.jtag.jtag_ate_o;
  signal ate_i : nsl_jtag.jtag.jtag_ate_i;
  signal s_clk, s_resetn : std_ulogic;
  signal s_done : std_ulogic_vector(0 to 0);
  signal tick_s, tick_ms_s : std_ulogic;
  signal tck_rises : natural := 0;
  signal first_rise, last_rise : time := 0 ns;
  signal cmd_bytes, rsp_bytes : natural := 0;

begin

  ate_i.tdo <= '1';
  ate_i.rtck <= '0';

  dut: nsl_jtag.cbor_transactor.axi4stream_cbor_ate
    generic map(
      stream_config_c => cfg_c
      )
    port map(
      clock_i => s_clk,
      reset_n_i => s_resetn,
      tick_i => tick_s,
      tick_ms_i => tick_ms_s,
      cmd_i => s_cmd.m,
      cmd_o => s_cmd.s,
      rsp_o => s_rsp.m,
      rsp_i => s_rsp.s,
      jtag_o => ate_o,
      jtag_i => ate_i
      );

  s_rsp.s <= nsl_amba.axi4_stream.accept(cfg_c, true);

  driver : nsl_simulation.driver.simulation_driver
    generic map(
      clock_count => 1,
      reset_count => 1,
      done_count => 1
      )
    port map(
      clock_period(0) => 10 ns,
      reset_duration(0) => 30 ns,
      reset_n_o(0) => s_resetn,
      clock_o(0) => s_clk,
      done_i => s_done
      );

  tick_gen : nsl_event.tick.tick_generator_integer
    port map(
      clock_i => s_clk,
      reset_n_i => s_resetn,
      period_m1_i => to_unsigned(tick_period_m1_c, 8),
      tick_o => tick_s
      );

  tick_ms_s <= '0';

  stream_count: process(s_clk)
  begin
    if rising_edge(s_clk) then
      if nsl_amba.axi4_stream.is_valid(cfg_c, s_cmd.m) and nsl_amba.axi4_stream.is_ready(cfg_c, s_cmd.s) then
        cmd_bytes <= cmd_bytes + 1;
      end if;
      if nsl_amba.axi4_stream.is_valid(cfg_c, s_rsp.m) and nsl_amba.axi4_stream.is_ready(cfg_c, s_rsp.s) then
        rsp_bytes <= rsp_bytes + 1;
      end if;
    end if;
  end process;

  tck_count: process(ate_o.tck)
  begin
    if rising_edge(ate_o.tck) then
      if tck_rises = 16 then
        first_rise <= now;
      end if;
      last_rise <= now;
      tck_rises <= tck_rises + 1;
    end if;
  end process;

  stim: process
    variable data : byte_string(0 to byte_count_c - 1);
    variable frm : nsl_amba.axi4_stream.frame_t;
    variable t0 : time;
    variable span_cycles, tck_cycles : natural;
  begin
    s_done <= "0";
    s_cmd.m <= nsl_amba.axi4_stream.transfer_defaults(cfg_c);
    for i in data'range loop
      data(i) := to_byte(i mod 256);
    end loop;
    wait for 100 ns;
    wait until rising_edge(s_clk);

    -- [reset(5), run(1), DR capture, tag9(bstr)]: shift without TDO
    frm := nsl_amba.axi4_stream.frame(
      from_hex("84ca0501e1c959") & from_suv(std_ulogic_vector(to_unsigned(byte_count_c, 16))) & data);
    t0 := now;
    nsl_amba.axi4_stream.frame_put(cfg_c, s_clk, s_cmd.s, s_cmd.m, frm);
    wait for 5 ms;
    nsl_simulation.logging.log_info("TCK rises " & integer'image(tck_rises) & " cmd " & integer'image(cmd_bytes) & " rsp " & integer'image(rsp_bytes));

    tck_cycles := tck_rises - 16;
    span_cycles := (last_rise - first_rise) / (20 ns * (tick_period_m1_c + 1));
    nsl_simulation.logging.log_info("TCK cycles " & integer'image(tck_cycles)
                                    & " over " & integer'image(span_cycles)
                                    & " TCK periods, efficiency "
                                    & integer'image(tck_cycles * 100 / span_cycles) & "%");
    assert tck_cycles >= byte_count_c * 8 - 16 report "missing TCK cycles" severity failure;
    assert tck_cycles * 100 >= span_cycles * 80 report "TCK idle for more than 20% of the shift" severity failure;

    s_done <= "1";
    wait;
  end process;

end architecture;
