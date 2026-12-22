library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity tb is
end tb;

library nsl_coresight, nsl_amba, nsl_simulation, nsl_data, nsl_event;

use nsl_data.bytestream.all;

architecture arch of tb is
  constant clock_period : time := 10 ns;
  constant cfg_c: nsl_amba.axi4_stream.config_t
    := nsl_amba.axi4_stream.config(1, last => true);
  constant tick_divisor: unsigned(7 downto 0) := x"0f";

  signal s_clk, s_resetn : std_ulogic;
  
  signal s_cmd        : nsl_amba.axi4_stream.bus_t;
  signal s_rsp        : nsl_amba.axi4_stream.bus_t;
  signal s_rsp_pre    : nsl_amba.axi4_stream.bus_t;

  signal s_master_swd : nsl_coresight.swd.swd_master_bus;
  signal s_slave_swd  : nsl_coresight.swd.swd_slave_bus;

  signal s_swdio      : std_logic;
  -- Disconnects the target: nothing acknowledges.
  signal s_connected  : boolean := true;
  -- Inverts what the master reads.
  signal s_corrupt    : std_ulogic := '0';
  -- Inverts a data bit the master reads.
  signal s_corrupt_data : boolean := false;
  signal s_released_count : natural := 0;
  signal s_driven       : std_ulogic_vector(63 downto 0) := (others => '0');
  signal s_driven_count : natural := 0;

  signal s_done          : std_ulogic_vector(0 to 0);

  signal tick_i_hz_s : natural := 1;
  signal tick_s : std_ulogic;
 
  shared variable cmd_q, rsp_q: nsl_amba.axi4_stream.frame_queue_root_t;
  
begin
  
  -- SWDIO is a shared line with a pull-up.
  s_swdio <= 'H';
  s_swdio <= s_master_swd.o.dio.v when s_master_swd.o.dio.output = '1' else 'Z';
  s_swdio <= s_slave_swd.o.dio.v
             when s_slave_swd.o.dio.output = '1' and s_connected else 'Z';
  -- Bit 10 released by the master is in the data of a read.
  s_master_swd.i.dio <= not to_x01(s_swdio)
                        when s_corrupt = '1' or (s_corrupt_data and s_released_count = 10)
                        else to_x01(s_swdio);
  s_slave_swd.i.dio <= to_x01(s_swdio) when s_connected else '1';
  s_slave_swd.i.clk <= s_master_swd.o.clk;

  -- Bits the master drives, the last one received last.
  wire_monitor: process(s_master_swd.o.clk) is
  begin
    if rising_edge(s_master_swd.o.clk) and s_master_swd.o.dio.output = '1' then
      s_driven <= s_driven(s_driven'left-1 downto 0) & s_master_swd.o.dio.v;
      s_driven_count <= s_driven_count + 1;
      s_released_count <= 0;
    elsif rising_edge(s_master_swd.o.clk) then
      s_released_count <= s_released_count + 1;
    end if;
  end process;
  
  target: block is
    constant clock_period_c : time := 20 ns;
    signal clock_s : std_ulogic;
    signal reset_n_s : std_ulogic;

    constant dp_idr_c : unsigned := x"04567e11";

    signal dapbus_gen, dapbus_memap : nsl_coresight.dapbus.dapbus_bus;
    constant axi_cfg_c : nsl_amba.axi4_mm.config_t := nsl_amba.axi4_mm.config(address_width => 32, data_bus_width => 32);
    signal axi_s : nsl_amba.axi4_mm.bus_t;
    signal ctrl, ctrl_w, stat :std_ulogic_vector(31 downto 0);
  begin
    dp: nsl_coresight.dp.swdp_sync
      generic map(
        idr => dp_idr_c
        )
      port map(
        ref_clock_i => clock_s,
        ref_reset_n_i => reset_n_s,

        swd_i => s_slave_swd.i,
        swd_o => s_slave_swd.o,

        dap_o => dapbus_gen.ms,
        dap_i => dapbus_gen.sm,

        ctrl_o => ctrl,
        stat_i => stat,
        abort_o => open
        );

    stat_update: process(ctrl)
    begin
      stat <= ctrl;
      stat(27) <= ctrl(26);
      stat(29) <= ctrl(28);
      stat(31) <= ctrl(30);
    end process;
    
    interconnect: nsl_coresight.dapbus.dapbus_interconnect
      generic map(
        access_port_count => 1
        )
      port map(
        s_i => dapbus_gen.ms,
        s_o => dapbus_gen.sm,

        m_i(0) => dapbus_memap.sm,
        m_o(0) => dapbus_memap.ms
        );

    mem_ap: nsl_coresight.ap.ap_axi4_lite
      generic map(
        rom_base => x"00000000",
        config_c => axi_cfg_c,
        idr => x"01234e11"
        )
      port map(
        clk_i => clock_s,
        reset_n_i => reset_n_s,

        dbgen_i => ctrl(28),
        spiden_i => '1',

        dap_i => dapbus_memap.ms,
        dap_o => dapbus_memap.sm,

        axi_o => axi_s.m,
        axi_i => axi_s.s
        );

    mem: nsl_amba.ram.axi4_mm_lite_ram
      generic map (
        byte_size_l2_c => 12,
        config_c => axi_cfg_c
        )
      port map (
        clock_i => clock_s,
        reset_n_i => reset_n_s,

        axi_i => axi_s.m,
        axi_o => axi_s.s
        );

    driver_target: nsl_simulation.driver.simulation_driver
      generic map(
        clock_count => 1,
        reset_count => 1,
        done_count => s_done'length
        )
      port map(
        clock_period(0) => clock_period_c,
        reset_duration(0) => 42 ns,
        reset_n_o(0) => reset_n_s,
        clock_o(0) => clock_s,
        done_i => s_done
        );
  end block;

  tick_i_hz_s <= 10e7/to_integer(tick_divisor);
  
  dut: nsl_coresight.cbor_transactor.axi4stream_cbor_dp_transactor
    generic map(
      clock_i_hz_c   => 10e7,
     stream_config_c => cfg_c
      )
    port map(
      clock_i   =>  s_clk,
      reset_n_i => s_resetn,

      tick_i    => tick_s,
      
      cmd_i  => s_cmd.m,
      cmd_o  => s_cmd.s,

      -- rsp_o  => s_rsp_pre.m,
      -- rsp_i  => s_rsp_pre.s,

      rsp_o  => s_rsp.m,
      rsp_i  => s_rsp.s,
      
      swd_i  => s_master_swd.i,
      swd_o  => s_master_swd.o
      );

  -- rsp_pacer : nsl_amba.stream_traffic.axi4_stream_pacer
  --   generic map(
  --     config_c => cfg_c,
  --     probability_c => 0.99
  --     )
  --   port map(
  --     clock_i => s_clk,
  --     reset_n_i => s_resetn,

  --     in_i => s_rsp_pre.m,
  --     in_o => s_rsp_pre.s,

  --     out_o => s_rsp.m,
  --     out_i => s_rsp.s
  --     ); 
  
  driver: nsl_simulation.driver.simulation_driver
    generic map(
      clock_count => 1,
      reset_count => 1,
      done_count => s_done'length
      )
    port map(
      clock_period(0) => clock_period,
      reset_duration(0) => 42 ns,
      reset_n_o(0) => s_resetn,
      clock_o(0) => s_clk,
      done_i => s_done
      );

  tick_gen: nsl_event.tick.tick_generator_integer
    port map(
      clock_i => s_clk,
      reset_n_i => s_resetn,
      period_m1_i => tick_divisor,
      tick_o => tick_s
      );
  
  stim: process
    variable check_status : boolean := false;
    variable pass_count, fail_count : integer := 0;
    variable rx_frm : nsl_amba.axi4_stream.frame_t;  -- For receiving/discarding responses
    variable driven_before : natural;

    procedure check(what : string;
                    cmd : nsl_data.bytestream.byte_string;
                    rsp : nsl_data.bytestream.byte_string) is
    begin
      nsl_amba.axi4_stream.frame_queue_check_io(root_master => cmd_q,
                                                root_slave  => rsp_q,
                                                data1       => cmd,
                                                data2       => rsp,
                                                check_status => check_status,
                                                dt          => clock_period,
                                                timeout     => clock_period*5000000,
                                                sev         => warning);
      nsl_simulation.logging.log_test_result(what, check_status, pass_count, fail_count);
      wait for 50 ns;
    end procedure;

    procedure check(what : string; ok : boolean) is
    begin
      check_status := ok;
      nsl_simulation.logging.log_test_result(what, check_status, pass_count, fail_count);
    end procedure;

    -- count words, each its index, little endian
    function words(count : natural) return nsl_data.bytestream.byte_string is
      variable ret : nsl_data.bytestream.byte_string(0 to 4*count-1) := (others => x"00");
    begin
      for i in 0 to count-1
      loop
        ret(4*i) := std_ulogic_vector(to_unsigned(i mod 256, 8));
        ret(4*i+1) := std_ulogic_vector(to_unsigned(i / 256, 8));
      end loop;
      return ret;
    end function;

    -- The same as read, most significant byte first
    function words_be(count : natural) return nsl_data.bytestream.byte_string is
      variable ret : nsl_data.bytestream.byte_string(0 to 4*count-1) := (others => x"00");
    begin
      for i in 0 to count-1
      loop
        ret(4*i+3) := std_ulogic_vector(to_unsigned(i mod 256, 8));
        ret(4*i+2) := std_ulogic_vector(to_unsigned(i / 256, 8));
      end loop;
      return ret;
    end function;
  begin
    -- Let FSM reach IDLE
    wait for 50 ns;

    nsl_amba.axi4_stream.frame_queue_init(cmd_q);
    nsl_amba.axi4_stream.frame_queue_init(rsp_q);

    nsl_simulation.logging.log(
      level => nsl_simulation.logging.LOG_LEVEL_INFO,
      message => "======================================",
      color => nsl_simulation.logging.LOG_COLOR_CYAN
    );
    nsl_simulation.logging.log(
      level => nsl_simulation.logging.LOG_LEVEL_INFO,
      message => "SWD CBOR TRANSACTOR TEST SUITE",
      color => nsl_simulation.logging.LOG_COLOR_CYAN
    );
    nsl_simulation.logging.log(
      level => nsl_simulation.logging.LOG_LEVEL_INFO,
      message => "======================================",
      color => nsl_simulation.logging.LOG_COLOR_CYAN
    );

    -- Test 1: JTAG-to-SWD sequence (true = f5)
    -- Command: [true] = 81 f5
    -- Response: empty indefinite array (no response for protocol switch)
    nsl_amba.axi4_stream.frame_queue_check_io(root_master => cmd_q,
                                              root_slave  => rsp_q,
                                              data1       => nsl_data.bytestream.from_suv(x"81f5"),
                                              data2       => nsl_data.bytestream.from_suv(x"9fff"),
                                              check_status => check_status,
                                              dt          => clock_period,
                                              timeout     => clock_period*2000000,
                                              sev         => warning);
    nsl_simulation.logging.log_test_result("JTAG-to-SWD sequence", check_status, pass_count, fail_count);

    wait for 50 ns;
    
    -- Test 2: Run command (50 cycles) for line reset
    -- Command: [50] = 81 18 32
    -- Response: empty (no response for run)
    nsl_amba.axi4_stream.frame_queue_check_io(root_master => cmd_q,
                                              root_slave  => rsp_q,
                                              data1       => nsl_data.bytestream.from_suv(x"811832"),
                                              data2       => nsl_data.bytestream.from_suv(x"9fff"),
                                              check_status => check_status,
                                              dt          => clock_period,
                                              timeout     => clock_period*2000000,
                                              sev         => warning);
    nsl_simulation.logging.log_test_result("Run 50 cycles", check_status, pass_count, fail_count);

    wait for 50 ns;
    
    -- Test 3: Read DP IDR (reg0, 1 word)
    -- Command: [#6.0(1)] = 81 c0 01
    -- Response: [array(3): [bstr(IDR), read_words=1, status=1(OK)]]
    -- DP IDR = 0x04567e11
    nsl_amba.axi4_stream.frame_queue_check_io(root_master => cmd_q,
                                              root_slave  => rsp_q,
                                              data1       => nsl_data.bytestream.from_suv(x"81c001"),
                                              data2       => nsl_data.bytestream.from_suv(x"9f83580404567e11180101ff"),
                                              check_status => check_status,
                                              dt          => clock_period,
                                              timeout     => clock_period*2000000,
                                              sev         => warning);
    nsl_simulation.logging.log_test_result("Read DP IDR (reg0)", check_status, pass_count, fail_count);

    wait for 50 ns;
    
    -- Test 4: Full SWD initialization sequence
    -- Combined: turnaround(1), run(10), write CTRL/STAT, run(8), write SELECT, run(8)
    -- 86 = array(6)
    -- c8 01 = turnaround(1)
    -- 0a = run(10)
    -- c1 44 00 00 00 50 = DP reg1 write (CTRL/STAT = 0x50000000 - enable debug power)
    -- 08 = run(8)
    -- c2 44 f0 00 00 00 = DP reg2 write (SELECT = 0x000000F0 - AP0 bank F)
    -- 08 = run(8)
    -- Responses: write response x2 = 82 18 01 01 each (written_words=1, status=OK)
    nsl_amba.axi4_stream.frame_queue_check_io(root_master => cmd_q,
                                              root_slave  => rsp_q,
                                              data1       => nsl_data.bytestream.from_suv(x"86c8010ac1440000005008c244f000000008"),
                                              data2       => nsl_data.bytestream.from_suv(x"9f8218010182180101ff"),
                                              check_status => check_status,
                                              dt          => clock_period,
                                              timeout     => clock_period*5000000,
                                              sev         => warning);
    nsl_simulation.logging.log_test_result("SWD init (CTRL/STAT + SELECT)", check_status, pass_count, fail_count);

    wait for 50 ns;
    
    -- Test 5: Trigger AP read to load AP IDR into RDBUFF
    -- AP reads are posted - first read returns stale data, result goes to RDBUFF
    -- Command: [run(8), #6.7(1)] = 82 08 c7 01
    -- Response contains stale/undefined data - consume but don't verify
    nsl_amba.axi4_stream.frame_queue_put(root => cmd_q,
                                         data => nsl_data.bytestream.from_suv(x"8208c701"));
    -- Consume the response (stale data) without checking it
    nsl_amba.axi4_stream.frame_queue_get(root => rsp_q,
                                         frm => rx_frm,
                                         dt => clock_period,
                                         timeout => clock_period*5000000,
                                         sev => warning);
    check_status := true;  -- Consider pass since we just need to trigger the AP read
    nsl_simulation.logging.log_test_result("AP read trigger (stale response consumed)", check_status, pass_count, fail_count);

    wait for 50 ns;
    
    -- Test 6: Read DP CTRL/STAT (reg1) - verify debug power enabled
    -- Command: [#6.1(1)] = 81 c1 01
    -- Response: [array(3): [bstr(4 bytes), read_words=1, status=1(OK)]]
    -- Note: Returns 0xF0000000 (ctrl bits with ack bits set) as 00 00 00 f0 (LE)
    nsl_amba.axi4_stream.frame_queue_check_io(root_master => cmd_q,
                                              root_slave  => rsp_q,
                                              data1       => nsl_data.bytestream.from_suv(x"81c101"),
                                              data2       => nsl_data.bytestream.from_suv(x"9f835804f0000000180101ff"),
                                              check_status => check_status,
                                              dt          => clock_period,
                                              timeout     => clock_period*5000000,
                                              sev         => warning);
    nsl_simulation.logging.log_test_result("Read DP CTRL/STAT (reg1)", check_status, pass_count, fail_count);
    
    wait for 50 ns;
    
    -- Test 7: Read DP RDBUFF (reg3) - returns last AP read result (AP IDR)
    -- Command: [#6.3(1)] = 81 c3 01
    -- Response: [array(3): [bstr(4 bytes), read_words=1, status=1(OK)]]
    -- AP IDR = 0x01234e11 returned as: 01 23 4e 11
    nsl_amba.axi4_stream.frame_queue_check_io(root_master => cmd_q,
                                              root_slave  => rsp_q,
                                              data1       => nsl_data.bytestream.from_suv(x"81c301"),
                                              data2       => nsl_data.bytestream.from_suv(x"9f83580401234e11180101ff"),
                                              check_status => check_status,
                                              dt          => clock_period,
                                              timeout     => clock_period*5000000,
                                              sev         => warning);
    nsl_simulation.logging.log_test_result("Read DP RDBUFF (reg3)", check_status, pass_count, fail_count);
    
    wait for 50 ns;
    
    -- Test 8: Bitbang custom sequence (8 bytes of 0xFF = 64 high clocks for line reset)
    -- Command: [#6.9(bstr(8 bytes))] = 81 c9 48 ff ff ff ff ff ff ff ff
    -- Response: empty (no response for bitbang)
    nsl_amba.axi4_stream.frame_queue_check_io(root_master => cmd_q,
                                              root_slave  => rsp_q,
                                              data1       => nsl_data.bytestream.from_suv(x"81c948ffffffffffffffff"),
                                              data2       => nsl_data.bytestream.from_suv(x"9fff"),
                                              check_status => check_status,
                                              dt          => clock_period,
                                              timeout     => clock_period*2000000,
                                              sev         => warning);
    nsl_simulation.logging.log_test_result("Bitbang line reset", check_status, pass_count, fail_count);

    wait for 50 ns;
    
    -- Test 9: Set turnaround to 2 cycles (default)
    -- Command: [#6.8(2)] = 81 c8 02
    -- Response: empty (sticky setting)
    nsl_amba.axi4_stream.frame_queue_check_io(root_master => cmd_q,
                                              root_slave  => rsp_q,
                                              data1       => nsl_data.bytestream.from_suv(x"81c802"),
                                              data2       => nsl_data.bytestream.from_suv(x"9fff"),
                                              check_status => check_status,
                                              dt          => clock_period,
                                              timeout     => clock_period*2000000,
                                              sev         => warning);
    nsl_simulation.logging.log_test_result("Set turnaround (2 cycles)", check_status, pass_count, fail_count);

    wait for 50 ns;

    -- The bitbang tests can be checked in the waveform, here I only check that the response follows the spec
    
    -- Test 10: Set turnaround to 3 cycles
    -- Command: [#6.8(3)] = 81 c8 03
    -- Response: empty (sticky setting)
    nsl_amba.axi4_stream.frame_queue_check_io(root_master => cmd_q,
                                              root_slave  => rsp_q,
                                              data1       => nsl_data.bytestream.from_suv(x"81c803"),
                                              data2       => nsl_data.bytestream.from_suv(x"9fff"),
                                              check_status => check_status,
                                              dt          => clock_period,
                                              timeout     => clock_period*2000000,
                                              sev         => warning);
    nsl_simulation.logging.log_test_result("Set turnaround (3 cycles)", check_status, pass_count, fail_count);

    wait for 50 ns;
    
    -- Test 11: Short bitbang (1 byte = 8 bits with alternating pattern)
    -- Command: [#6.9(bstr(1 byte))] = 81 c9 41 aa
    -- Response: empty (no response for bitbang)
    nsl_amba.axi4_stream.frame_queue_check_io(root_master => cmd_q,
                                              root_slave  => rsp_q,
                                              data1       => nsl_data.bytestream.from_suv(x"81c941aa"),
                                              data2       => nsl_data.bytestream.from_suv(x"9fff"),
                                              check_status => check_status,
                                              dt          => clock_period,
                                              timeout     => clock_period*2000000,
                                              sev         => warning);
    nsl_simulation.logging.log_test_result("Bitbang short (1 byte)", check_status, pass_count, fail_count);

    wait for 50 ns;
    
    -- Test 12: Bitbang with alternating pattern (4 bytes: AA 55 AA 55)
    -- Command: [#6.9(bstr(4 bytes))] = 81 c9 44 aa 55 aa 55
    -- Response: empty (no response for bitbang)
    nsl_amba.axi4_stream.frame_queue_check_io(root_master => cmd_q,
                                              root_slave  => rsp_q,
                                              data1       => nsl_data.bytestream.from_suv(x"81c944aa55aa55"),
                                              data2       => nsl_data.bytestream.from_suv(x"9fff"),
                                              check_status => check_status,
                                              dt          => clock_period,
                                              timeout     => clock_period*2000000,
                                              sev         => warning);
    nsl_simulation.logging.log_test_result("Bitbang alternating pattern (4 bytes)", check_status, pass_count, fail_count);

    wait for 50 ns;
    
    -- Test 13: Bitbang combined with run in same array
    -- Command: [run(8), #6.9(bstr(2 bytes)), run(8)] = 83 08 c9 42 12 34 08
    -- Response: empty (no response for run or bitbang)
    nsl_amba.axi4_stream.frame_queue_check_io(root_master => cmd_q,
                                              root_slave  => rsp_q,
                                              data1       => nsl_data.bytestream.from_suv(x"8308c942123408"),
                                              data2       => nsl_data.bytestream.from_suv(x"9fff"),
                                              check_status => check_status,
                                              dt          => clock_period,
                                              timeout     => clock_period*2000000,
                                              sev         => warning);
    nsl_simulation.logging.log_test_result("Bitbang combined with run commands", check_status, pass_count, fail_count);

    wait for 50 ns;
    
    -- Test 14: Longer bitbang sequence (16 bytes for a complete JTAG-to-SWD + line reset)
    -- This sends: 0xFF x 7 (56 high bits) + 0x9E (JTAG-to-SWD) + 0xFF x 7 (56 high bits) + 0x00 (idle)
    -- Command: [#6.9(bstr(16 bytes))] = 81 c9 50 + 16 bytes
    nsl_amba.axi4_stream.frame_queue_check_io(root_master => cmd_q,
                                              root_slave  => rsp_q,
                                              data1       => nsl_data.bytestream.from_suv(x"81c950ffffffffffffff9effffffffffffff00"),
                                              data2       => nsl_data.bytestream.from_suv(x"9fff"),
                                              check_status => check_status,
                                              dt          => clock_period,
                                              timeout     => clock_period*5000000,
                                              sev         => warning);
    nsl_simulation.logging.log_test_result("Bitbang long sequence (16 bytes)", check_status, pass_count, fail_count);

    wait for 50 ns;
    
    -- Test 15: Multi-word write (8 bytes = 2 words)
    -- Command: [turnaround(1), run(8), #6.1(bstr(8 bytes))]
    -- Response: [2, 1] = 2 words written, status OK
    nsl_amba.axi4_stream.frame_queue_check_io(root_master => cmd_q,
                                              root_slave  => rsp_q,
                                              data1       => nsl_data.bytestream.from_suv(x"83c80108c1480000005000000050"),
                                              data2       => nsl_data.bytestream.from_suv(x"9f82180201ff"),
                                              check_status => check_status,
                                              dt          => clock_period,
                                              timeout     => clock_period*5000000,
                                              sev         => warning);
    nsl_simulation.logging.log_test_result("Multi-word write (2 words)", check_status, pass_count, fail_count);
   
    wait for 50 ns;
    
    -- Test 16: Multi-word read (8 bytes = 2 words)
    -- Command: [turnaround(1), run(8), #6.1(2)] = read DP reg1 (CTRL/STAT) 2 words
    -- Response: array(3)[bstr(data1 data2), word_count=2, status=OK]
    -- SWD stub returns f0 00 00 00 for CTRL/STAT
    nsl_amba.axi4_stream.frame_queue_check_io(root_master => cmd_q,
                                              root_slave  => rsp_q,
                                              data1       => nsl_data.bytestream.from_suv(x"83c80108c102"),
                                              data2       => nsl_data.bytestream.from_suv(x"9f835808f0000000f0000000180201ff"),
                                              check_status => check_status,
                                              dt          => clock_period,
                                              timeout     => clock_period*5000000,
                                              sev         => warning);
    nsl_simulation.logging.log_test_result("Multi-word read (2 words)", check_status, pass_count, fail_count);
        
    wait for 50 ns;

    -- The line reset, JTAG to SWD, line reset and idle clocks are one
    -- string of 42 bytes.
    driven_before := s_driven_count;
    check("Bitbang of 42 bytes",
          from_hex("81c9582a" & "ffffffffffffff" & "9ee7" & "ffffffffffffff"
                   & "ffffffffffffffffffffffffffffffff" & "ffffffffffffffff" & "0000"),
          from_hex("9fff"));
    check("All bits sent", s_driven_count - driven_before = 42 * 8);
    check("DP answers after the sequence", from_hex("82c801c001"),
          from_hex("9f83580404567e11180101ff"));

    -- Nothing acknowledges TARGETSEL: it succeeds, and its data is sent.
    s_connected <= false;
    check("TARGETSEL without acknowledge", from_hex("81c34427090400"),
          from_hex("9f82180101ff"));
    -- Data LSB first, its parity, an idle clock.
    check("TARGETSEL data sent",
          s_driven(33 downto 0) = "11100100100100000010000000000000" & "1" & "0");

    -- An access without acknowledge ends the frame, whatever follows it.
    check("Read without acknowledge", from_hex("83c002c0010a"),
          from_hex("9f8358080000000000000000180007ff"));
    check("Write without acknowledge, followed by a write",
          from_hex("83c14400000050c144000000500a"), from_hex("9f82180007ff"));
    check("Write of 2 words without acknowledge, followed by a string",
          from_hex("83c1480000005000000050c94301020308"), from_hex("9f82180007ff"));
    s_connected <= true;

    check("DP answers after failures", from_hex("83c947ffffffffffffff08c001"),
          from_hex("9f83580404567e11180101ff"));

    -- Words read zero from a parity error on, and the target takes the
    -- next request.
    s_corrupt_data <= true;
    check("Read of 2 words with a parity error", from_hex("81c002"),
          from_hex("9f8358080000000000000000180009ff"));
    s_corrupt_data <= false;
    check("DP answers after a parity error", from_hex("81c001"),
          from_hex("9f83580404567e11180101ff"));

    -- Acknowledge inverted: it is reported, the target is left sending
    -- its data.
    s_corrupt <= '1';
    check("Read with a bad acknowledge", from_hex("81c001"),
          from_hex("9f83580400000000180006ff"));
    s_corrupt <= '0';
    check("Line reset", from_hex("83c947ffffffffffffff08c001"),
          from_hex("9f83580404567e11180101ff"));

    -- Memory, with single commands of 256 words. CSW: words, increment.
    check("Memory access setup", from_hex("83c24400000000c44452000023c54400000000"),
          from_hex("9f821801018218010182180101ff"));
    check("Write of 256 words", from_hex("81c7590400") & words(256),
          from_hex("9f8219010001ff"));
    check("TAR", from_hex("8208c544fc030000"), from_hex("9f82180101ff"));
    nsl_amba.axi4_stream.frame_queue_put(root => cmd_q, data => from_hex("81c701"));
    nsl_amba.axi4_stream.frame_queue_get(root => rsp_q, frm => rx_frm, dt => clock_period,
                                         timeout => clock_period*5000000, sev => warning);
    check("Last word written", from_hex("8208c301"), from_hex("9f835804000000ff180101ff"));
    check("TAR", from_hex("8208c54400000000"), from_hex("9f82180101ff"));
    nsl_amba.axi4_stream.frame_queue_put(root => cmd_q, data => from_hex("81c701"));
    nsl_amba.axi4_stream.frame_queue_get(root => rsp_q, frm => rx_frm, dt => clock_period,
                                         timeout => clock_period*5000000, sev => warning);
    check("TAR", from_hex("8208c54400000000"), from_hex("9f82180101ff"));
    nsl_amba.axi4_stream.frame_queue_put(root => cmd_q, data => from_hex("81c701"));
    nsl_amba.axi4_stream.frame_queue_get(root => rsp_q, frm => rx_frm, dt => clock_period,
                                         timeout => clock_period*5000000, sev => warning);
    check("Read of 80 words", from_hex("81c71850"),
          from_hex("9f83590140") & words_be(80) & from_hex("185001ff"));
    check("TAR", from_hex("8208c54400000000"), from_hex("9f82180101ff"));
    nsl_amba.axi4_stream.frame_queue_put(root => cmd_q, data => from_hex("81c701"));
    nsl_amba.axi4_stream.frame_queue_get(root => rsp_q, frm => rx_frm, dt => clock_period,
                                         timeout => clock_period*5000000, sev => warning);
    check("Read of 40 words", from_hex("81c71828"),
          from_hex("9f8358a0") & words_be(40) & from_hex("182801ff"));

    wait for 1 ms;

    nsl_simulation.logging.log_test_suite_summary("SWD CBOR TRANSACTOR TESTS", pass_count, fail_count);

    if fail_count > 0 then
      nsl_simulation.control.terminate(1);
    else
      nsl_simulation.control.terminate(0);
    end if;
  end process;

  cmd_queue: process
  begin
    -- Let FSM reach IDLE and queues be initialized
    wait for 70 ns;
    nsl_simulation.logging.log(level => nsl_simulation.logging.LOG_LEVEL_INFO,
                               message => "Going to run frame_queue_master", 
                               color => nsl_simulation.logging.LOG_COLOR_MAGENTA);
    nsl_amba.axi4_stream.frame_queue_master(cfg => cfg_c, root => cmd_q, clock => s_clk,
                                            stream_i => s_cmd.s, stream_o => s_cmd.m, dt => clock_period); --, timeout => 200000 ms);    
  end process;
  
  rsp_queue: process
  begin
    -- Let FSM reach IDLE and queues be initialized
    wait for 70 ns;
    nsl_simulation.logging.log(level => nsl_simulation.logging.LOG_LEVEL_INFO,
                               message => "Going to run frame_queue_slave", 
                               color => nsl_simulation.logging.LOG_COLOR_YELLOW);
    nsl_amba.axi4_stream.frame_queue_slave(cfg => cfg_c, root => rsp_q, clock => s_clk,
                                           stream_i => s_rsp.m, stream_o => s_rsp.s, dt => clock_period);   
  end process;
end architecture;
