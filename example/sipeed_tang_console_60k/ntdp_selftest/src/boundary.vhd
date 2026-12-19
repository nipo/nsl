library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_clocking, nsl_bnoc, nsl_i2c, nsl_silabs, nsl_event, nsl_math,
  nsl_time, nsl_video, nsl_color, nsl_indication, nsl_icesugar, nsl_digilent,
  nsl_usb, nsl_data, gatecap_generated, work;
use nsl_data.bytestream.all;
use nsl_time.timestamp.all;
use nsl_silabs.si5351.all;
use nsl_color.rgb.all;
use nsl_video.terminal.all;
use work.selftest.all;
use work.screen.all;

-- NTDP self-test on the Tang Console 60k.
--
-- Three unrelated clock domains:
--
-- * sender: the SoM 50 MHz crystal through a PLL, 80 MHz,
-- * receiver: SI5351 CLK2 (carrier 25 MHz crystal), 25 MHz, through a
--   PLL, 80 MHz,
-- * controller: the FPGA internal oscillator, about 52.5 MHz.
--
-- The controller programs the SI5351 at startup (and on request),
-- observes both sides, injects line faults and resets either side.
-- Its status shows on an LCD on J7 and on a gatecap rack, a Full
-- Speed USB device on the board's USB2 connector.
--
-- Scope points on J6: sender PPS, receiver PPS (10 ms pulses), the
-- NTDP line as the receiver sees it, receiver lock.  The sender PPS
-- also goes to A21.  Done LED: receiver locked; ready LED: SI5351
-- initialized and receiver PLL locked.
entity boundary is
  port (
    clk_i : in std_ulogic;
    pll_clk2_i : in std_ulogic;

    pll_sda_io : inout std_logic;
    pll_scl_io : inout std_logic;

    j6_io : inout nsl_digilent.pmod.pmod_double_t;
    j7_io : inout nsl_digilent.pmod.pmod_double_t;

    pps_o : out std_ulogic;

    usb_dp_io : inout std_logic;
    usb_dn_io : inout std_logic;
    usb_dp_pullup_io : inout std_logic;
    usb_unused_io : inout std_logic_vector(0 to 5);

    -- Board buttons, active low: either one cuts the NTDP line.
    s_n_i : in std_ulogic_vector(1 to 2);

    done_led_o : out std_ulogic;
    ready_led_o : out std_ulogic
    );
end boundary;

architecture arch of boundary is

  constant board_hz_c : natural := 50_000_000;
  constant tx_hz_c : natural := 80_000_000;
  constant usb_hz_c : natural := 60_000_000;
  constant rx_ref_hz_c : natural := 25_000_000;
  constant rx_hz_c : natural := 80_000_000;
  -- Internal oscillator, nominal.  Only timing-insensitive logic runs
  -- on it: the LCD and I2C rates follow its actual rate.
  constant ctl_hz_c : natural := 52_500_000;
  constant bit_rate_c : natural := 5_000_000;

  constant pps_pulse_sec_c : real := 0.010;

  constant tx_pll_c : nsl_clocking.pll.pll_config_t
    := nsl_clocking.pll.pll_config(
      input_hz => board_hz_c,
      o0 => nsl_clocking.pll.pll_output(tx_hz_c),
      o1 => nsl_clocking.pll.pll_output(usb_hz_c));

  constant rx_pll_c : nsl_clocking.pll.pll_config_t
    := nsl_clocking.pll.pll_config(
      input_hz => rx_ref_hz_c,
      o0 => nsl_clocking.pll.pll_output(rx_hz_c));

  -- SI5351 (or clone) at 0x60, 25 MHz crystal: PLLA at 800 MHz, CLK2
  -- at 25 MHz from multisynth 2, the other outputs off.
  constant si5351_addr_c : unsigned(6 downto 0) := "1100000";
  constant si5351_init_c : byte_string
    := nsl_bnoc.framed_transactor.framed_transaction(
      null_byte_string
      -- About 80 kHz SCL from the internal oscillator.
      & nsl_bnoc.framed_transactor.i2c_div(10)
      & si5351_output_enable_set(si5351_addr_c,
                                 false, false, false, false,
                                 false, false, false, false)
      & si5351_clock_ctrl_set(si5351_addr_c, 2, enabled => false)
      & si5351_source_set(si5351_addr_c, 0, PLL_SRC_XTAL, PLL_SRC_XTAL)
      & si5351_ss_none_set(si5351_addr_c)
      & si5351_msn_set(si5351_addr_c, MS_SRC_PLLA, 32.0)
      & si5351_ms05_set(si5351_addr_c, 2, 32.0)
      & si5351_clock_ctrl_set(si5351_addr_c, 2,
                              enabled => true,
                              integer_only => true,
                              pll => MS_SRC_PLLA,
                              source => DRV_SRC_MS,
                              strength => DRV_4MA)
      & si5351_reset(si5351_addr_c, plla => true, pllb => false)
      & si5351_output_enable_set(si5351_addr_c,
                                 false, false, true, false,
                                 false, false, false, false)
      );

  signal board_clock_s, por_n_s : std_ulogic;
  signal tx_clock_s, usb_clock_s, tx_pll_locked_s, usb_reset_n_s : std_ulogic;
  signal rx_ref_clock_s, rx_clock_s, rx_pll_locked_s : std_ulogic;
  signal ctl_osc_s, ctl_clock_s, ctl_por_n_s, ctl_reset_n_s : std_ulogic;

  -- Controller domain
  signal status_s : status_t;
  signal reset_tx_s, reset_rx_s, line_cut_s, line_invert_s, line_glitch_s : std_ulogic;
  signal buttons_n_s : std_ulogic_vector(1 to 2);
  signal cut_s : std_ulogic;
  signal si5351_init_s, si5351_done_s : std_ulogic;
  signal flags_s : std_ulogic_vector(1 downto 0);
  signal tx_pll_locked_ctl_s, rx_pll_locked_ctl_s : std_ulogic;
  signal i2c_s : nsl_i2c.i2c.i2c_io;

  -- Observation
  signal tx_pps_s, rx_pps_s, rx_locked_s, line_s : std_ulogic;
  signal tx_pps_pulse_s, rx_pps_pulse_s : std_ulogic;

begin

  ------------------------------------------------------------------
  -- Clocks and resets

  board_buf : nsl_clocking.distribution.clock_buffer
    port map(
      clock_i => clk_i,
      clock_o => board_clock_s
      );

  por : nsl_clocking.reset.reset_at_startup
    port map(
      clock_i => board_clock_s,
      reset_n_o => por_n_s
      );

  -- Outputs are bound to scalar signals one by one: synthesis keeps
  -- their names on the nets the timing constraints point at.
  tx_pll : nsl_clocking.pll.pll_multi
    generic map(
      config_c => tx_pll_c
      )
    port map(
      clock_i => board_clock_s,
      reset_n_i => por_n_s,
      clock_o(0) => tx_clock_s,
      clock_o(1) => usb_clock_s,
      locked_o => tx_pll_locked_s
      );

  usb_reset_sync : nsl_clocking.async.async_edge
    port map(
      clock_i => usb_clock_s,
      data_i => tx_pll_locked_s,
      data_o => usb_reset_n_s
      );

  -- Until the controller has programmed the SI5351, CLK2 may be
  -- absent: the receiver PLL then stays unlocked and holds the
  -- receiver in reset.
  rx_ref_buf : nsl_clocking.distribution.clock_buffer
    port map(
      clock_i => pll_clk2_i,
      clock_o => rx_ref_clock_s
      );

  rx_pll : nsl_clocking.pll.pll_multi
    generic map(
      config_c => rx_pll_c
      )
    port map(
      clock_i => rx_ref_clock_s,
      reset_n_i => por_n_s,
      clock_o(0) => rx_clock_s,
      locked_o => rx_pll_locked_s
      );

  ctl_osc : nsl_clocking.oscillator.clock_internal
    port map(
      clock_o => ctl_osc_s
      );

  ctl_buf : nsl_clocking.distribution.clock_buffer
    port map(
      clock_i => ctl_osc_s,
      clock_o => ctl_clock_s
      );

  ctl_por : nsl_clocking.reset.reset_at_startup
    port map(
      clock_i => ctl_clock_s,
      reset_n_o => ctl_por_n_s
      );

  ctl_reset_sync : nsl_clocking.async.async_edge
    port map(
      clock_i => ctl_clock_s,
      data_i => ctl_por_n_s,
      data_o => ctl_reset_n_s
      );

  ------------------------------------------------------------------
  -- Self-test core

  core : entity work.selftest_core
    generic map(
      tx_clock_hz_c => tx_hz_c,
      rx_clock_hz_c => rx_hz_c,
      ctl_clock_hz_c => ctl_hz_c,
      bit_rate_c    => bit_rate_c
      )
    port map(
      tx_clock_i    => tx_clock_s,
      tx_reset_n_i  => tx_pll_locked_s,
      rx_clock_i    => rx_clock_s,
      rx_reset_n_i  => rx_pll_locked_s,
      ctl_clock_i   => ctl_clock_s,
      ctl_reset_n_i => ctl_reset_n_s,
      reset_tx_i    => reset_tx_s,
      reset_rx_i    => reset_rx_s,
      line_cut_i    => cut_s,
      line_invert_i => line_invert_s,
      line_glitch_i => line_glitch_s,
      status_o      => status_s,
      tx_time_o     => open,
      tx_pps_o      => tx_pps_s,
      rx_time_o     => open,
      rx_pps_o      => rx_pps_s,
      rx_locked_o   => rx_locked_s,
      line_o        => line_s
      );

  ------------------------------------------------------------------
  -- SI5351 setup, controller domain.  framed_transactor_once restarts
  -- on a rising enable after done: si5351_init holds enable low for a
  -- cycle.

  si5351 : block is
    signal cmd_req_s, rsp_req_s : nsl_bnoc.framed.framed_req;
    signal cmd_ack_s, rsp_ack_s : nsl_bnoc.framed.framed_ack;
    signal enable_s : std_ulogic;
  begin
    enable_s <= not si5351_init_s;

    initer : nsl_bnoc.framed_transactor.framed_transactor_once
      generic map(
        config_c => si5351_init_c
        )
      port map(
        reset_n_i => ctl_reset_n_s,
        clock_i => ctl_clock_s,
        done_o => si5351_done_s,
        enable_i => enable_s,
        cmd_o => cmd_req_s,
        cmd_i => cmd_ack_s,
        rsp_i => rsp_req_s,
        rsp_o => rsp_ack_s
        );

    transactor : nsl_i2c.transactor.transactor_framed_controller
      generic map(
        clock_i_hz_c => ctl_hz_c
        )
      port map(
        clock_i => ctl_clock_s,
        reset_n_i => ctl_reset_n_s,
        cmd_i => cmd_req_s,
        cmd_o => cmd_ack_s,
        rsp_o => rsp_req_s,
        rsp_i => rsp_ack_s,
        i2c_o => i2c_s.o,
        i2c_i => i2c_s.i
        );

    driver : nsl_i2c.i2c.i2c_line_driver
      port map(
        bus_io.sda => pll_sda_io,
        bus_io.scl => pll_scl_io,
        bus_o => i2c_s.i,
        bus_i => i2c_s.o
        );
  end block;

  -- PLL locks, for the panel and the screen.
  flags_s <= rx_pll_locked_s & tx_pll_locked_s;
  flags_sync : block is
    signal synced_s : std_ulogic_vector(1 downto 0);
  begin
    sync : nsl_clocking.interdomain.interdomain_reg
      generic map(
        data_width_c => 2
        )
      port map(
        clock_i => ctl_clock_s,
        data_i => flags_s,
        data_o => synced_s
        );
    tx_pll_locked_ctl_s <= synced_s(0);
    rx_pll_locked_ctl_s <= synced_s(1);
  end block;

  ------------------------------------------------------------------
  -- Outputs

  tx_pps_pulse : nsl_event.tick.tick_pulse
    generic map(clock_hz_c => tx_hz_c, assert_sec_c => pps_pulse_sec_c)
    port map(clock_i => tx_clock_s, reset_n_i => tx_pll_locked_s,
             tick_i => tx_pps_s, pulse_o => tx_pps_pulse_s);

  rx_pps_pulse : nsl_event.tick.tick_pulse
    generic map(clock_hz_c => rx_hz_c, assert_sec_c => pps_pulse_sec_c)
    port map(clock_i => rx_clock_s, reset_n_i => rx_pll_locked_s,
             tick_i => rx_pps_s, pulse_o => rx_pps_pulse_s);

  pps_o <= tx_pps_pulse_s;

  j6_io(1) <= tx_pps_pulse_s;
  j6_io(2) <= rx_pps_pulse_s;
  j6_io(3) <= line_s;
  j6_io(4) <= rx_locked_s;
  j6_io(5) <= '0';
  j6_io(6) <= '0';
  j6_io(7) <= '0';
  j6_io(8) <= '0';

  buttons_sync : nsl_clocking.async.async_sampler
    generic map(
      cycle_count_c => 2,
      data_width_c => 2
      )
    port map(
      clock_i => ctl_clock_s,
      data_i => s_n_i,
      data_o => buttons_n_s
      );

  cut_s <= line_cut_s or not (buttons_n_s(1) and buttons_n_s(2));

  done_led_o <= rx_locked_s;
  ready_led_o <= si5351_done_s and rx_pll_locked_ctl_s;

  ------------------------------------------------------------------
  -- Status screen on J7, controller domain.

  status_display : block is
    constant color_palette_c : rgb24_vector(0 to 7) := (
      rgb24_black,
      rgb24_red,
      rgb24_lime,
      rgb24_blue,
      rgb24_yellow,
      rgb24_cyan,
      rgb24_magenta,
      rgb24_white);

    constant geometry_c : nsl_video.mode.geometry_t := nsl_video.mode.geometry(160, 80);
    constant pixel_config_c : nsl_video.pixel_stream.config_t
      := nsl_video.pixel_stream.config(pixels => 1);
    constant index_config_c : nsl_video.pixel_stream.config_t
      := nsl_video.pixel_stream.config(pixels => 1,
                                       component_bits => nsl_math.arith.log2(color_palette_c'length),
                                       colorspace => nsl_video.pixel_stream.COLORSPACE_INDEXED);
    constant pixel_palette_c : nsl_video.pixel_stream.pixel_vector(0 to color_palette_c'length-1)
      := nsl_video.pixel_stream.palette(pixel_config_c, color_palette_c);

    signal pixel_s, index_s : nsl_video.pixel_stream.bus_t;
    signal text_s : string(1 to screen_text_length_c);
    signal colors_s : label_color_vector(0 to screen_color_count_c-1);
  begin

    status : entity work.screen_text
      port map(
        clock_i => ctl_clock_s,
        reset_n_i => ctl_reset_n_s,
        status_i => status_s,
        tx_pll_locked_i => tx_pll_locked_ctl_s,
        rx_pll_locked_i => rx_pll_locked_ctl_s,
        si5351_done_i => si5351_done_s,
        text_o => text_s,
        colors_o => colors_s
        );

    terminal : nsl_video.terminal.terminal_labels_colormap
      generic map(
        row_count_l2_c => 4,
        column_count_l2_c => 5,
        character_count_l2_c => 8,
        color_count_l2_c => index_config_c.component_bits,
        font_c => nsl_indication.font_6x8.font_6x8_c,
        labels_c => screen_labels_c,
        blank_color_c => screen_color_background_c,
        config_c => index_config_c,
        geometry_c => geometry_c
        )
      port map(
        clock_i => ctl_clock_s,
        reset_n_i => ctl_reset_n_s,
        enable_i => '1',
        out_o => index_s.m,
        out_i => index_s.s,
        text_i => text_s,
        color_i => colors_s
        );

    palette : nsl_video.colormap.palette_expander
      generic map(
        in_config_c => index_config_c,
        out_config_c => pixel_config_c
        )
      port map(
        clock_i => ctl_clock_s,
        reset_n_i => ctl_reset_n_s,
        palette_i => pixel_palette_c,
        in_i => index_s.m,
        in_o => index_s.s,
        out_o => pixel_s.m,
        out_i => pixel_s.s
        );

    display : nsl_icesugar.pmod_lcd_096.pmod_lcd_096_driver
      generic map(
        clock_i_hz_c => ctl_hz_c,
        config_c => pixel_config_c
        )
      port map(
        clock_i => ctl_clock_s,
        reset_n_i => ctl_reset_n_s,
        pixel_i => pixel_s.m,
        pixel_o => pixel_s.s,
        synced_o => open,
        pmod_io => j7_io
        );
  end block;

  ------------------------------------------------------------------
  -- Gatecap rack on the Full Speed USB port.

  instrumentation : block is
    signal usb_o_s : nsl_usb.io.usb_io_c;
    signal usb_i_s : nsl_usb.io.usb_io_s;

    function u32(v : signed) return unsigned is
    begin
      return unsigned(resize(v, 32));
    end function;
  begin

    observer : gatecap_generated.observer.observer_core
      generic map(
        burst_length_l2_c => 6
        )
      port map(
        clock_i => usb_clock_s,
        reset_n_i => usb_reset_n_s,

        usb_o => usb_o_s,
        usb_i => usb_i_s,
        online_o => open,

        rates_board_i => board_clock_s,
        rates_tx_i => tx_clock_s,
        rates_usb_i => usb_clock_s,
        rates_rx_ref_i => rx_ref_clock_s,
        rates_rx_i => rx_clock_s,
        rates_ctl_i => ctl_clock_s,
        panel_ctl_i => ctl_clock_s,
        panel_reset_n_i => ctl_reset_n_s,
        panel_line_cut_o => line_cut_s,
        panel_line_invert_o => line_invert_s,
        panel_tx_pll_locked_i => tx_pll_locked_ctl_s,
        panel_rx_pll_locked_i => rx_pll_locked_ctl_s,
        panel_si5351_done_i => si5351_done_s,
        panel_rx_synced_i => status_s.rx_synced,
        panel_rx_locked_i => status_s.rx_locked,
        panel_tx_second_i => status_s.tx_second,
        panel_rx_second_i => status_s.rx_second,
        panel_rx_sample_i => u32(status_s.rx_sample),
        panel_rx_offset_i => u32(status_s.rx_offset),
        panel_rx_ppb_i => unsigned(status_s.rx_ppb),
        panel_probe_rx_i => u32(status_s.probe_rx),
        panel_probe_tx_i => u32(status_s.probe_tx),
        panel_coarse_skew_i => unsigned(status_s.coarse_skew),
        panel_tx_pps_i => status_s.tx_pps,
        panel_rx_pps_i => status_s.rx_pps,
        panel_probe_rx_count_i => status_s.probe_rx_count,
        panel_probe_tx_count_i => status_s.probe_tx_count,
        panel_ticks_i => status_s.ticks,
        panel_timed_ticks_i => status_s.timed_ticks,
        panel_frame_errors_i => status_s.frame_errors,
        panel_seq_gaps_i => status_s.seq_gaps,
        panel_steps_i => status_s.steps,
        panel_measurements_i => status_s.measurements,
        panel_sync_losses_i => status_s.sync_losses,
        panel_tx_resets_i => status_s.tx_resets,
        panel_rx_resets_i => status_s.rx_resets,
        panel_reset_tx_o => reset_tx_s,
        panel_reset_rx_o => reset_rx_s,
        panel_line_glitch_o => line_glitch_s,
        panel_si5351_init_o => si5351_init_s,

        i2c_si5351_ctl_i => ctl_clock_s,
        i2c_si5351_reset_n_i => ctl_reset_n_s,
        i2c_si5351_scl_i => i2c_s.i.scl,
        i2c_si5351_sda_i => i2c_s.i.sda
        );

    usb_unused_io <= (others => 'Z');

    usb_pads : nsl_usb.io.io_fs_driver
      port map(
        bus_o => usb_i_s,
        bus_i => usb_o_s,
        bus_io.dp => usb_dp_io,
        bus_io.dm => usb_dn_io,
        dp_pullup_control_io => usb_dp_pullup_io
        );
  end block;

end arch;
