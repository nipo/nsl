library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- rgmii_axi4_stream_driver in loopback: frames put on RGMII RX by the PHY model
-- of nsl_mii.testing come back on RGMII TX through an atomic fifo.
--
-- Checked, at 1000, 100 and 10 Mb/s in turn: frames of 1 to 300
-- bytes come back intact, in order.
entity tb is
end tb;

library nsl_simulation, nsl_amba, nsl_mii, nsl_data;
use nsl_mii.rgmii.all;
use nsl_mii.link.all;
use nsl_mii.testing.all;
use nsl_simulation.logging.all;
use nsl_data.bytestream.all;
use nsl_data.text.all;
use nsl_amba.axi4_stream.all;
use nsl_mii.flit.axi4_flit_cfg;

architecture arch of tb is

  type speed_vector is array (natural range <>) of link_speed_t;
  constant speeds_c : speed_vector := (LINK_SPEED_1000, LINK_SPEED_100, LINK_SPEED_10);

  type length_vector is array (natural range <>) of positive;
  constant lengths_c : length_vector := (1, 2, 4, 64, 300);

  constant watchdog_c : time := 5 ms;

  signal clock_s, reset_n_s : std_ulogic;
  signal done_s : std_ulogic_vector(0 to 1);
  signal mode_s : link_speed_t := LINK_SPEED_1000;
  -- Index in speeds_c the checker has finished with.
  signal checked_s : integer := -1;
  signal rx_s, tx_s : bus_t;
  signal rgmii_s : rgmii_io;

  function frame_data(seed, len : natural) return byte_string is
    variable ret : byte_string(0 to len - 1);
  begin
    for i in ret'range loop
      ret(i) := std_ulogic_vector(to_unsigned((seed * 37 + i * 13 + 5) mod 256, 8));
    end loop;
    return ret;
  end function;

begin

  phy_gen: process
  begin
    done_s(0) <= '0';
    rgmii_put_init(rgmii_s.p2m);

    for s in speeds_c'range loop
      mode_s <= speeds_c(s);
      log_info("Speed " & to_string(speeds_c(s)));
      rgmii_interframe_put(rgmii_s.p2m, 1024, speeds_c(s));

      for i in lengths_c'range loop
        rgmii_frame_put(rgmii_s.p2m, frame_data(s * 16 + i, lengths_c(i)),
                        speed => speeds_c(s));
        rgmii_interframe_put(rgmii_s.p2m, 96, speeds_c(s));
      end loop;
      rgmii_interframe_put(rgmii_s.p2m, 1024, speeds_c(s));

      -- Do not change the mode while frames are in flight.
      if checked_s /= s then
        wait until checked_s = s;
      end if;
    end loop;

    done_s(0) <= '1';
    wait;
  end process;

  phy_check: process
  begin
    done_s(1) <= '0';

    for s in speeds_c'range loop
      for i in lengths_c'range loop
        rgmii_frame_check(to_string(speeds_c(s)) & " frame " & to_string(lengths_c(i)) & " bytes",
                          rgmii_s.m2p, frame_data(s * 16 + i, lengths_c(i)), true,
                          speeds_c(s), LOG_LEVEL_FATAL);
      end loop;

      checked_s <= s;
    end loop;

    done_s(1) <= '1';
    wait;
  end process;

  watchdog: process is
  begin
    wait for watchdog_c;
    assert false
      report "timeout, done = " & to_string(done_s)
      severity failure;
    wait;
  end process;

  loopback: nsl_amba.stream_fifo.axi4_stream_fifo_atomic
    generic map(
      config_c => axi4_flit_cfg,
      depth_c => 1024,
      txn_depth_c => 4,
      clk_count_c => 1
      )
    port map(
      reset_n_i => reset_n_s,
      clock_i(0) => clock_s,

      in_i => rx_s.m,
      in_o => rx_s.s,

      out_o => tx_s.m,
      out_i => tx_s.s
      );

  dut: nsl_mii.rgmii.rgmii_axi4_stream_driver
    port map(
      reset_n_i => reset_n_s,
      clock_i => clock_s,

      rgmii_o => rgmii_s.m2p,
      rgmii_i => rgmii_s.p2m,

      mode_i => mode_s,

      rx_o => rx_s.m,
      rx_i => rx_s.s,

      tx_i => tx_s.m,
      tx_o => tx_s.s
      );

  driver: nsl_simulation.driver.simulation_driver
    generic map(
      clock_count => 1,
      reset_count => 1,
      done_count => done_s'length
      )
    port map(
      clock_period(0) => 8 ns,
      reset_duration(0) => 14 ns,
      reset_n_o(0) => reset_n_s,
      clock_o(0) => clock_s,
      done_i => done_s
      );

end;
