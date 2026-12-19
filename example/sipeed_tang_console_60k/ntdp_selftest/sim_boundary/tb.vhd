library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library work, nsl_simulation, nsl_digilent;
use nsl_simulation.logging.all;
use nsl_simulation.control.all;

-- Smoke test of the board top: clocks in, the controller programs the
-- SI5351 over I2C (nothing answers here, so every byte is NACKed) and
-- the receiver locks on the sender through the internal NTDP line.
-- The PLL and internal oscillator models never stop, hence the explicit
-- termination.
entity tb is
end tb;

architecture arch of tb is

  signal clk_s : std_ulogic := '0';
  signal clk2_s : std_ulogic := '0';
  signal done_s : boolean := false;

  signal sda_s, scl_s : std_logic;
  signal j6_s, j7_s : nsl_digilent.pmod.pmod_double_t;
  signal usb_dp_s, usb_dn_s, usb_pu_s : std_logic;
  signal usb_unused_s : std_logic_vector(0 to 5);
  signal pps_s, done_led_s, ready_led_s : std_ulogic;

begin

  -- SoM crystal, 50 MHz.
  clk_s <= not clk_s after 10 ns when not done_s;
  -- SI5351 CLK2, 25 MHz, 20 ppm slow.
  clk2_s <= not clk2_s after 20.0004 ns when not done_s;

  -- Pull-ups on the I2C pair, pull-downs on the USB pair (no host).
  sda_s <= 'H';
  scl_s <= 'H';
  usb_dp_s <= 'L';
  usb_dn_s <= 'L';

  dut : entity work.boundary
    port map(
      clk_i => clk_s,
      pll_clk2_i => clk2_s,
      pll_sda_io => sda_s,
      pll_scl_io => scl_s,
      j6_io => j6_s,
      j7_io => j7_s,
      pps_o => pps_s,
      usb_dp_io => usb_dp_s,
      usb_dn_io => usb_dn_s,
      usb_dp_pullup_io => usb_pu_s,
      usb_unused_io => usb_unused_s,
      s_n_i => "11",
      done_led_o => done_led_s,
      ready_led_o => ready_led_s
      );

  check : process
    variable scl_edges : natural := 0;
  begin
    wait until done_led_s = '1' for 2 ms;
    assert done_led_s = '1' report "receiver did not lock" severity failure;
    log_info("tb", "receiver locked at " & time'image(now));

    -- The SI5351 initialization is on the bus.
    for i in 0 to 99 loop
      wait until scl_s'event for 1 ms;
      exit when not scl_s'event;
      scl_edges := scl_edges + 1;
    end loop;
    assert scl_edges = 100 report "no I2C activity" severity failure;
    log_info("tb", "I2C active, " & integer'image(scl_edges) & " SCL edges seen");

    log_info("tb", "done");
    done_s <= true;
    terminate(0);
    wait;
  end process;

end;
