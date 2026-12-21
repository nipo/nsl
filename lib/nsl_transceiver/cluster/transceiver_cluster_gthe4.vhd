library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_transceiver, nsl_io, nsl_amba, nsl_data, nsl_math, nsl_clocking, nsl_synthesis;
use nsl_data.bytestream.all;
use nsl_math.int_ext.all;
use nsl_transceiver.target.all;
use nsl_transceiver.lane.all;
use nsl_transceiver.transceiver_utils.all;
use nsl_transceiver.transceiver_sideband.all;
use nsl_transceiver.transceiver_config_gthe4.all;

library unisim;
use unisim.vcomponents.all;

-- Transceiver cluster on an UltraScale+ GTH quad: one GTHE4_CHANNEL per
-- lane, all of them run from one PLL setting, plls(0).
--
-- The VCO frequency plls(0) aims for picks the PLL:
--
-- - from 9800 MHz on, the quad PLL, QPLL0 of one GTHE4_COMMON, whose
--   VCO spans 9.8 to 16.375 GHz;
-- - below, the PLL of each channel (CPLL), whose VCO spans 2 to
--   6.25 GHz. AMD only supports it along with the calibration block of
--   its wizard (UG576 p45), which this backend does not have: prefer
--   the quad PLL wherever it makes the rate.
--
-- The lanes run at one line rate, 12.5 Gb/s at most, and carry:
--
-- - a test pattern (ENCODING_PRBS), from the generator and checker of
--   the channel, data_byte_count 2 or 4;
-- - raw words (ENCODING_RAW), data_byte_count 2 or 4;
-- - 8b/10b words (ENCODING_8B10B), through the codec of the channel,
--   data_byte_count 1, 2 or 4, aligned on K28.5, with the K, invalid
--   code group and disparity error bits of lane.aux_t. The decoder
--   does not tell the running disparity (RX aux bit 3). A lane that
--   gives no pattern at all (null_sync_c) gets the ones of 1000BASE-X.
--
-- The channel takes a word every cycle, so there is no idle pattern to
-- configure. The transceiver attributes are those the vendor
-- configures for such lanes; see transceiver_config_gthe4.
--
-- Each lane presents two clocks: its transmit clock, from the
-- programmable divider of its own transmitter, and its receive clock.
--
-- - A lane without a clock-correction sequence receives on the clock
--   recovered from the line, through its own RXOUTCLK. It needs no
--   relation between the far end's reference and the local one, at
--   the cost of a second clock buffer.
-- - An 8b/10b lane with a clock-correction sequence (sync_t, 1, 2 or
--   4 bytes) receives on its transmit clock, which it also presents as
--   its receive clock: the elastic buffer adds and removes the
--   sequence to absorb the difference, as protocols with an
--   independent clock on each end (1000BASE-X, USB, PCI Express)
--   expect. Its receiver is reset whenever its transmitter is.
--
-- A lane with pipe_sideband, 8b/10b with clock correction and
-- data_byte_count 2 or 4, also takes the controls of
-- transceiver_sideband in tx_m_i.control, synchronous to the transmit
-- clock, where all zero is a plain link, and reports in rx_m_o.status,
-- synchronous to the receive clock. Its out of band detector is on,
-- and rx_m_o.elec_idle is the squelch of the channel (RXELECIDLE),
-- asynchronous. The detector runs on the stable clock divided to
-- 6.67 MHz at most, which the LFPS of USB 3.0 needs (see oob_half_c).
--
-- rx_m_o.pcs_aligned is:
--
-- - for an 8b/10b lane with clock correction and without sideband,
--   the answer of lane_aligner: the channel looks for commas until
--   the adapter has told valid symbols for a while (tx_m_i.valid),
--   then keeps its alignment. rx_s_i.align_trigger starts over;
-- - for any other 8b/10b lane, RXBYTEISALIGNED, the channel following
--   the commas all the time;
-- - otherwise, the receiver out of reset.
--
-- rx_m_o.clock_corrected tells RXCLKCORCNT is not 00. Every lane
-- reports in tx_s_o.status, synchronous to its transmit clock, whether
-- its transmitter [0] and its receiver [1] are out of reset.
--
-- The configuration bus reaches the dynamic reconfiguration port of
-- every channel and of the common block, and registers driving the
-- ports of the channels a link has to be explored with at run time.
-- Byte addresses, 32-bit registers:
--
--   lane n DRP     n * 0x1000 + 4 * address (10-bit DRP address, UG576
--                  table C-2)
--   common DRP     0x4000 + 4 * address (10-bit DRP address, UG576
--                  table C-1), with the quad PLL only
--   lane n ports   0x8000 + n * 0x40:
--     +0x0 control, read/write:
--       [0] hold the transmitter in reset; [1] the receiver
--       [2] invert the transmitted data; [3] the received data
--       [6:4] LOOPBACK, UG576 table 2-36
--       [8] RXLPMEN, low power mode equalizer instead of the DFE
--       [9] RXCDRHOLD; [10] EYESCANRESET; [11] TXINHIBIT
--       [12] RXDFELPMRESET
--     +0x4 transmitter driver, read/write: [4:0] TXDIFFCTRL,
--       [12:8] TXPRECURSOR, [20:16] TXPOSTCURSOR
--     +0x8 receiver equalizer, read/write, the overrides and holds of
--       the adaptation loops: [0] RXLPMHFOVRDEN, [1] RXLPMHFHOLD,
--       [2] RXLPMLFKLOVRDEN, [3] RXLPMLFHOLD, [4] RXDFEAGCOVRDEN,
--       [5] RXDFEAGCHOLD, [6] RXDFELFOVRDEN, [7] RXDFELFHOLD,
--       [8] RXDFEUTOVRDEN, [9] RXDFEUTHOLD, [10] RXDFEVPOVRDEN,
--       [11] RXDFEVPHOLD, [12] RXDFETAP2..15OVRDEN,
--       [13] RXDFETAP2..15HOLD, [14] RXOSOVRDEN, [15] RXOSHOLD,
--       [17:16] RXMONITORSEL, [18] RXDFEKHOVRDEN, [19] RXDFEKHHOLD,
--       [20] RXLPMGCOVRDEN, [21] RXLPMGCHOLD, [22] RXLPMOSOVRDEN,
--       [23] RXLPMOSHOLD
--     +0xc status, read only:
--       [0] transmitter out of reset; [1] receiver out of reset
--       [2] PLL locked; [3] EYESCANDATAERROR
--       [6:4] RXBUFSTATUS; [9:8] TXBUFSTATUS; [10] RXPRBSLOCKED
--       [11] receiver termination off; [23:16] RXMONITOROUT
--   common         0x8100:
--     +0x0 information, read only: [15:0] line rate in Mb/s,
--       [19:16] lane count, [23:20] output divider, [24] quad PLL
--     +0x4 information, read only: [15:0] PLL reference clock in MHz,
--       [31:16] configuration bus clock in MHz
--     +0x8 information, read only: [15:0] VCO of the PLL in MHz
--     +0xc status, read only: [0] every PLL locked, [1] a reference
--       clock lost, [2] reset sequence of every PLL done, [3] power of
--       the quad good
--
-- A DRP access holds the bus until the port answers; one the port
-- does not answer within 1024 cycles completes, a read with an error,
-- and the port of the channel is reset, as UG576 asks (table 2-38).
-- Accesses elsewhere complete at once; a read of an address that maps
-- nothing answers with an error, a write there is ignored.
--
-- The control registers reset to the polarity and loopback of the
-- lane configuration, the driver to the swing and post-cursor
-- emphasis the closest to the analog_t of the lane, or to the vendor
-- defaults where it asks for 0 (TXDIFFCTRL 0b11000, no pre- or
-- post-cursor). The receiver starts with its DFE adapting, or with
-- the low power mode equalizer on an 8b/10b lane, as UG576 advises
-- for 8b/10b links (p209). Lanes are held in reset while pma_reset_n_i
-- is low, whatever the control register says.
entity transceiver_cluster is
  generic(
    config_c : nsl_transceiver.cluster.config_t;
    ref_clock_c : integer_vector
    );
  port(
    reset_n_i : in std_ulogic;

    ref_clock_i : in std_ulogic_vector(0 to ref_clock_c'length-1);

    lane_tx_o : out nsl_io.diff.diff_pair_vector(0 to config_c.lane_count-1);
    lane_rx_i : in nsl_io.diff.diff_pair_vector(0 to config_c.lane_count-1);

    lane_tx_clock_o : out std_ulogic_vector(0 to config_c.lane_count-1);
    lane_rx_clock_o : out std_ulogic_vector(0 to config_c.lane_count-1);

    tx_m_i : in nsl_transceiver.lane.tx_master_vector(0 to config_c.lane_count-1);
    tx_s_o : out nsl_transceiver.lane.tx_slave_vector(0 to config_c.lane_count-1);
    rx_m_o : out nsl_transceiver.lane.rx_master_vector(0 to config_c.lane_count-1);
    rx_s_i : in nsl_transceiver.lane.rx_slave_vector(0 to config_c.lane_count-1);

    pma_reset_n_i : in std_ulogic_vector(0 to config_c.lane_count-1);

    -- Clocked by the "stableclk" reference clock, which runs
    -- independently of the transceivers.
    apb_clock_o : out std_ulogic;
    apb_reset_n_i : in std_ulogic;
    apb_m_i : in nsl_amba.apb.master_t;
    apb_s_o : out nsl_amba.apb.slave_t
    );
end entity;

architecture gthe4 of transceiver_cluster is

  -- Line rate of the enabled lanes, which all run from plls(0).
  function line_rate_mbps return natural is
    variable rate : natural := 0;
  begin
    for i in 0 to config_c.lane_count-1 loop
      if config_c.lanes(i).enabled then
        rate := config_c.lanes(i).line_rate_mbps;
      end if;
    end loop;
    return rate;
  end function;

  function rates_agree return boolean is
  begin
    for i in 0 to config_c.lane_count-1 loop
      if config_c.lanes(i).enabled
        and config_c.lanes(i).line_rate_mbps /= line_rate_mbps then
        return false;
      end if;
    end loop;
    return true;
  end function;

  function rate_supported return boolean is
  begin
    if line_rate_mbps > line_rate_max_mbps_c then
      return false;
    end if;

    for i in 0 to config_c.lane_count-1 loop
      if config_c.lanes(i).enabled
        and config_c.lanes(i).spread_spectrum
        and line_rate_mbps > spread_spectrum_line_rate_max_mbps_c then
        return false;
      end if;
    end loop;
    return true;
  end function;

  function is_coded(lane : nsl_transceiver.lane.config_t) return boolean is
  begin
    return lane.encoding = ENCODING_8B10B;
  end function;

  -- Synchronisation patterns the channel of a lane is set up with.
  function lane_sync(lane : nsl_transceiver.lane.config_t) return sync_t is
  begin
    if is_coded(lane) then
      return effective_sync(lane.sync);
    end if;
    return null_sync_c;
  end function;

  -- An 8b/10b lane with a clock-correction sequence receives on its
  -- transmit clock.
  function local_rx_clock(lane : nsl_transceiver.lane.config_t) return boolean is
    constant sync_c : sync_t := lane_sync(lane);
  begin
    return sync_c.clock_correction_byte_count /= 0;
  end function;

  function lane_supported(lane : nsl_transceiver.lane.config_t) return boolean is
  begin
    if lane.pll_index /= 0 then
      return false;
    end if;

    -- The sideband controls both directions on the transmit clock, and
    -- belongs to protocols with patterns of their own.
    if lane.pipe_sideband
      and (not is_coded(lane)
           or lane.sync.clock_correction_byte_count = 0
           or lane.data_byte_count = 1) then
      return false;
    end if;

    if lane.receiver_detect and not lane.pipe_sideband then
      return false;
    end if;

    case lane.encoding is
      when ENCODING_RAW | ENCODING_PRBS =>
        return lane.data_byte_count = 2 or lane.data_byte_count = 4;

      when ENCODING_8B10B =>
        -- The words of one byte take the width conversion, which runs
        -- on the transmit clock.
        return sync_supported(lane.sync)
          and (lane.data_byte_count = 2
               or lane.data_byte_count = 4
               or (lane.data_byte_count = 1 and local_rx_clock(lane)));

      when others =>
        return false;
    end case;
  end function;

  function lanes_supported return boolean is
  begin
    for i in 0 to config_c.lane_count-1 loop
      if config_c.lanes(i).enabled
        and not lane_supported(config_c.lanes(i)) then
        return false;
      end if;
    end loop;
    return true;
  end function;

  function to_logic(b : boolean) return std_ulogic is
  begin
    if b then
      return '1';
    end if;
    return '0';
  end function;

  function attr_bool(b : boolean) return string is
  begin
    if b then
      return "TRUE";
    end if;
    return "FALSE";
  end function;

  function attr_bit(b : boolean) return bit is
  begin
    if b then
      return '1';
    end if;
    return '0';
  end function;

  -- With the decoder out of the way, only ENCODED is allowed, UG576
  -- table 4-37.
  function cbcc_data_source(lane : nsl_transceiver.lane.config_t) return string is
  begin
    if is_coded(lane) then
      return "DECODED";
    end if;
    return "ENCODED";
  end function;

  function clk_cor_seq_len(lane : nsl_transceiver.lane.config_t) return positive is
    constant sync_c : sync_t := lane_sync(lane);
  begin
    if sync_c.clock_correction_byte_count = 0 then
      return 1;
    end if;
    return sync_c.clock_correction_byte_count;
  end function;

  -- Out of band detector of a lane with the sideband: powered up,
  -- clocked by port SIGVALIDCLK (see oob_half_c), and free to drive
  -- RXELECIDLE. Elsewhere it is off, and RXELECIDLE held low, UG576
  -- tables 4-7 and 4-8.
  function rxoob_clk_cfg(lane : nsl_transceiver.lane.config_t) return string is
  begin
    if lane.pipe_sideband then
      return "FABRIC";
    end if;
    return "PMA";
  end function;

  function rxelecidlemode(lane : nsl_transceiver.lane.config_t) return std_logic_vector is
  begin
    if lane.pipe_sideband then
      return "00";
    end if;
    return "11";
  end function;

  -- Summing node of the receiver, which the vendor tunes to the
  -- equalizer: low power mode on an 8b/10b lane, DFE elsewhere.
  function rx_sum_iref_tune(lane : nsl_transceiver.lane.config_t) return std_logic_vector is
  begin
    if is_coded(lane) then
      return "0100";
    end if;
    return "1001";
  end function;

  function rx_sum_vcmtune(lane : nsl_transceiver.lane.config_t) return std_logic_vector is
  begin
    if is_coded(lane) then
      return "0110";
    end if;
    return "1010";
  end function;

  constant stable_mhz_c : natural
    := nsl_transceiver.cluster.ref_clock_mhz(
      config_c,
      nsl_transceiver.cluster.refclk_port(ref_clock_c, clock_id("stableclk")));
  constant ref_mhz_c : natural := config_c.plls(0).ref_clock_mhz;

  -- The PLL, and only it: the search of the other one could not find
  -- any divider for the rate.
  constant qpll_mode_c : boolean := is_qpll0(config_c.plls(0).target_vco_mhz);

  function qpll0_dividers return qpll0_config_t is
  begin
    if qpll_mode_c then
      return qpll0_config(line_rate_mbps, config_c.plls(0).target_vco_mhz, ref_mhz_c);
    end if;
    return (m => 1, n => 80, d => 1, vco_mhz => 10000);
  end function;

  function cpll_dividers return pll_mult_div_t is
  begin
    if not qpll_mode_c then
      return pll_mult_div_assign(line_rate_mbps, config_c.plls(0).target_vco_mhz, ref_mhz_c);
    end if;
    return (M => 1, N2 => 2, N1 => 5, D => 1);
  end function;

  constant qpll0_c : qpll0_config_t := qpll0_dividers;
  constant qpll0_attr_c : qpll0_attributes_t := qpll0_attributes(qpll0_c);
  constant cpll_c : pll_mult_div_t := cpll_dividers;

  function out_div return natural is
  begin
    if qpll_mode_c then
      return qpll0_c.d;
    end if;
    return cpll_c.D;
  end function;

  constant out_div_c : natural := out_div;
  -- The clock the channels get: half the VCO of the quad PLL, or the
  -- VCO of the channel PLL. Both edges of it move a bit.
  constant pll_clock_mhz_c : natural := line_rate_mbps * out_div_c / 2;

  function vco_mhz return natural is
  begin
    if qpll_mode_c then
      return qpll0_c.vco_mhz;
    end if;
    return pll_clock_mhz_c;
  end function;

  function cpll_attr return cpll_attributes_t is
  begin
    if qpll_mode_c then
      return cpll_attributes(2500);
    end if;
    return cpll_attributes(pll_clock_mhz_c);
  end function;

  constant cpll_attr_c : cpll_attributes_t := cpll_attr;
  constant clock_attr_c : pll_clock_attributes_t := pll_clock_attributes(pll_clock_mhz_c);
  constant clk25_div_c : natural := clk25_div(ref_mhz_c);

  -- TXPLLCLKSEL and RXPLLCLKSEL, TXSYSCLKSEL and RXSYSCLKSEL, UG576
  -- tables 2-7 and 2-8; PCIE_PLL_SEL_MODE_GEN3, which the wizard makes
  -- follow the PLL on every lane.
  function pll_select(quad, channel : std_logic_vector) return std_logic_vector is
  begin
    if qpll_mode_c then
      return quad;
    end if;
    return channel;
  end function;

  constant pll_clk_sel_c : std_logic_vector(1 downto 0) := pll_select("11", "00");
  constant sys_clk_sel_c : std_logic_vector(1 downto 0) := pll_select("10", "00");
  constant pcie_pll_sel_c : std_logic_vector(1 downto 0) := pll_select("10", "11");

  constant cpll_used_c : std_ulogic := to_logic(not qpll_mode_c);
  constant cpll_unused_c : std_ulogic := to_logic(qpll_mode_c);

  -- Only for a receiver without its elastic buffer, which every lane
  -- uses. It follows the line rate in the wizard, so it does here.
  constant rxsync_skip_da_c : bit := attr_bit(line_rate_mbps < 2000);

  constant pll_refclk_sel_c : std_logic_vector(2 downto 0)
    := refclk_sel(ref_clock_c(ref_clock_c'low + config_c.plls(0).ref_clock_index));

  -- Out of band clock of the lanes with the sideband: the stable clock
  -- divided by 2 * oob_half_c. The detector needs transitions in every
  -- period of its clock, UG576 equation 4-1: f <= linerate /
  -- (3 x runlength). 8b/10b data, with runs of 5 bits at most, would
  -- allow the reference clock. The LFPS of USB 3.0 does not: its half
  -- period goes up to 50 ns (tPeriod 20 to 100 ns), 250 bits at 5 Gb/s,
  -- so f <= 6.67 MHz. 100 MHz gives 6.25 MHz.
  constant oob_max_khz_c : natural := 6666;

  function oob_half_cycles(stable_mhz, max_khz : natural) return positive is
  begin
    if stable_mhz * 1000 <= 2 * max_khz then
      return 1;
    end if;
    return (stable_mhz * 1000 + 2 * max_khz - 1) / (2 * max_khz);
  end function;

  constant oob_half_c : positive := oob_half_cycles(stable_mhz_c, oob_max_khz_c);

  -- The clock of the reference buffer, IBUFDS_GTE4, can be used 250 us
  -- after the power of the transceivers is good, UG576 p41.
  constant pll_hold_c : natural := stable_mhz_c * 260;
  constant pll_timeout_c : natural := stable_mhz_c * 2000;
  -- See the power up of the lanes.
  constant power_up_c : natural := stable_mhz_c * 2;

  constant lane_count_msg_c : string := "transceiver_cluster/gthe4: a GTH quad has up to 4 lanes";
  constant pll_count_msg_c : string := "transceiver_cluster/gthe4: the lanes run from the first PLL of the configuration, which has to be enabled";
  constant ref_clk_count_msg_c : string := "transceiver_cluster/gthe4: the backend knows 7 reference clock inputs";
  constant cluster_valid_msg_c : string := "transceiver_cluster/gthe4: configuration failed target-agnostic consistency check";
  constant lane_msg_c : string := "transceiver_cluster/gthe4: lanes run from plls(0) and carry raw words or a test pattern, data_byte_count 2 or 4, or 8b/10b words aligned on K28.5, rate-matched on 0, 1, 2 or 4 bytes, without idle pattern, data_byte_count 2, 4, or 1 with rate matching; pipe_sideband needs the latter kind with 2 or 4 bytes, receiver_detect needs pipe_sideband";
  constant rate_msg_c : string := "transceiver_cluster/gthe4: every enabled lane must ask for the same line rate";
  constant rate_range_msg_c : string := "transceiver_cluster/gthe4: receiver settings are known up to 12.5 Gb/s, 8 Gb/s with spread spectrum";
  constant stable_clk_msg_c : string := "transceiver_cluster/gthe4: refclks must give the rate of the ""stableclk"" reference clock";

  -- Configuration bus.
  constant reg_count_l2_c : natural := 22;
  constant drp_window_c : natural := 2**13;
  constant drp_target_size_c : natural := 2**10;
  constant common_target_c : natural := 4;
  constant ports_base_c : natural := 16#2000#;
  constant ports_size_c : natural := 16;
  constant drp_timeout_c : natural := 1023;

  constant control_reg_c : natural := 0;
  constant driver_reg_c : natural := 1;
  constant eq_reg_c : natural := 2;
  constant status_reg_c : natural := 3;

  constant ctl_tx_reset_c : natural := 0;
  constant ctl_rx_reset_c : natural := 1;
  constant ctl_tx_polarity_c : natural := 2;
  constant ctl_rx_polarity_c : natural := 3;
  constant ctl_loopback_lsb_c : natural := 4;
  constant ctl_lpm_en_c : natural := 8;
  constant ctl_cdr_hold_c : natural := 9;
  constant ctl_eyescan_reset_c : natural := 10;
  constant ctl_tx_inhibit_c : natural := 11;
  constant ctl_dfelpm_reset_c : natural := 12;

  constant eq_lpm_hf_ovrden_c : natural := 0;
  constant eq_lpm_hf_hold_c : natural := 1;
  constant eq_lpm_lf_ovrden_c : natural := 2;
  constant eq_lpm_lf_hold_c : natural := 3;
  constant eq_dfe_agc_ovrden_c : natural := 4;
  constant eq_dfe_agc_hold_c : natural := 5;
  constant eq_dfe_lf_ovrden_c : natural := 6;
  constant eq_dfe_lf_hold_c : natural := 7;
  constant eq_dfe_ut_ovrden_c : natural := 8;
  constant eq_dfe_ut_hold_c : natural := 9;
  constant eq_dfe_vp_ovrden_c : natural := 10;
  constant eq_dfe_vp_hold_c : natural := 11;
  constant eq_dfe_tap_ovrden_c : natural := 12;
  constant eq_dfe_tap_hold_c : natural := 13;
  constant eq_os_ovrden_c : natural := 14;
  constant eq_os_hold_c : natural := 15;
  constant eq_monitor_lsb_c : natural := 16;
  constant eq_dfe_kh_ovrden_c : natural := 18;
  constant eq_dfe_kh_hold_c : natural := 19;
  constant eq_lpm_gc_ovrden_c : natural := 20;
  constant eq_lpm_gc_hold_c : natural := 21;
  constant eq_lpm_os_ovrden_c : natural := 22;
  constant eq_lpm_os_hold_c : natural := 23;

  -- Receiver termination, DRP address 0061h of a channel, bits [1:0],
  -- UG576 tables 4-2 and C-2: to the programmable common mode, the
  -- setting of the channel at configuration, or floating.
  constant rx_cm_sel_addr_c : natural := 16#61#;
  constant rx_cm_programmable_c : std_logic_vector(1 downto 0) := "11";
  constant rx_cm_floating_c : std_logic_vector(1 downto 0) := "10";

  -- What a lane reports, gathered on its clocks and crossed to the
  -- configuration bus.
  constant status_width_c : natural := 16;

  subtype word_t is std_ulogic_vector(31 downto 0);
  type word_vector is array (natural range <>) of word_t;
  subtype drp_data_t is std_logic_vector(15 downto 0);
  type drp_data_vector is array (natural range <>) of drp_data_t;
  type status_vector is array (natural range <>) of std_ulogic_vector(status_width_c-1 downto 0);
  type monitor_vector is array (natural range <>) of std_ulogic_vector(7 downto 0);

  function control_reset(lane : natural) return word_t is
    variable ret : word_t := (others => '0');
  begin
    if config_c.lanes(lane).polarity_invert_tx then
      ret(ctl_tx_polarity_c) := '1';
    end if;
    if config_c.lanes(lane).polarity_invert_rx then
      ret(ctl_rx_polarity_c) := '1';
    end if;
    ret(ctl_loopback_lsb_c+2 downto ctl_loopback_lsb_c)
      := std_ulogic_vector(loopback_configure(config_c.lanes(lane).loopback));
    if is_coded(config_c.lanes(lane)) then
      ret(ctl_lpm_en_c) := '1';
    end if;
    return ret;
  end function;

  constant driver_reset_c : word_t := x"00000018";

  -- The driver register at reset: the swing and post-cursor emphasis
  -- the lane asks for, the vendor defaults where it asks for 0.
  function driver_reset(lane : natural) return word_t is
    variable ret : word_t := driver_reset_c;
  begin
    if config_c.lanes(lane).analog.tx_swing_mv /= 0 then
      ret(4 downto 0) := txdiffctrl(config_c.lanes(lane).analog.tx_swing_mv);
    end if;
    if config_c.lanes(lane).analog.tx_preemphasis_db /= 0 then
      ret(20 downto 16) := txpostcursor(config_c.lanes(lane).analog.tx_preemphasis_db);
    end if;
    return ret;
  end function;

  function is_lane(index : natural) return boolean is
  begin
    if index >= config_c.lane_count then
      return false;
    end if;
    return config_c.lanes(index).enabled;
  end function;

  -- Whether a register number reaches a DRP port that exists.
  function is_drp(reg_no : natural) return boolean is
    variable target_v : natural;
  begin
    if reg_no >= drp_window_c then
      return false;
    end if;
    target_v := reg_no / drp_target_size_c;
    return is_lane(target_v)
      or (target_v = common_target_c and qpll_mode_c);
  end function;

  type drp_state_t is (
    DRP_IDLE,
    DRP_WAIT,
    DRP_DONE,
    DRP_TERM_READ,
    DRP_TERM_WRITE
    );

  type regs_t is
  record
    control : word_vector(0 to config_c.lane_count-1);
    driver : word_vector(0 to config_c.lane_count-1);
    eq : word_vector(0 to config_c.lane_count-1);

    drp_state : drp_state_t;
    drp_target : natural range 0 to common_target_c;
    drp_addr : unsigned(9 downto 0);
    drp_di : drp_data_t;
    drp_we : std_ulogic;
    drp_en : std_ulogic;
    drp_do : drp_data_t;
    drp_error : std_ulogic;
    drp_timer : natural range 0 to drp_timeout_c;
    drp_reset : std_ulogic;

    -- What the termination of each lane was last set to, once it was.
    term_known : std_ulogic_vector(0 to config_c.lane_count-1);
    term_off : std_ulogic_vector(0 to config_c.lane_count-1);
  end record;

  function regs_reset return regs_t is
    variable ret : regs_t;
  begin
    for i in 0 to config_c.lane_count-1 loop
      ret.control(i) := control_reset(i);
      ret.driver(i) := driver_reset(i);
      ret.eq(i) := (others => '0');
    end loop;
    ret.drp_state := DRP_IDLE;
    ret.drp_target := 0;
    ret.drp_addr := (others => '0');
    ret.drp_di := (others => '0');
    ret.drp_we := '0';
    ret.drp_en := '0';
    ret.drp_do := (others => '0');
    ret.drp_error := '0';
    ret.drp_timer := 0;
    ret.drp_reset := '0';
    ret.term_known := (others => '0');
    ret.term_off := (others => '0');
    return ret;
  end function;

  constant regs_reset_c : regs_t := regs_reset;

  -- A design that does not use the bus may tie its reset high: the
  -- registers start from their reset values all the same.
  signal r, rin : regs_t := regs_reset_c;

  signal s_reg_no : integer range 0 to 2**reg_count_l2_c-1;
  signal s_w_value, s_r_value : unsigned(31 downto 0);
  signal s_w_strobe, s_r_strobe, s_w_ready, s_r_valid, s_r_error : std_ulogic;

  signal s_refclk_vec, s_lane_refclk_vec : std_ulogic_vector(0 to refclk_vec_length_c-1);
  signal s_stable_clock : std_ulogic;
  signal s_oob_clock : std_ulogic := '0';
  signal s_oob_count : natural range 0 to oob_half_c - 1 := 0;

  signal s_qpll_clock, s_qpll_refclock : std_ulogic;
  signal s_lane_power_good : std_ulogic_vector(0 to config_c.lane_count-1);
  signal s_power_good : std_ulogic;

  -- The PLL each lane runs from: the quad PLL for all, or its own.
  signal s_pll_lock, s_pll_lock_sync : std_ulogic_vector(0 to config_c.lane_count-1);
  signal s_pll_refclk_lost_sync : std_ulogic_vector(0 to config_c.lane_count-1);
  signal s_pll_reset, s_pll_done : std_ulogic_vector(0 to config_c.lane_count-1);

  signal s_drp_addr : std_logic_vector(9 downto 0);
  signal s_common_drp_addr : std_logic_vector(15 downto 0);
  signal s_drp_di : drp_data_t;
  signal s_drp_we : std_logic;
  signal s_drp_en : std_logic_vector(0 to common_target_c);
  signal s_drp_reset : std_logic_vector(0 to common_target_c);
  signal s_lane_drp_do : drp_data_vector(0 to 3);
  signal s_lane_drp_rdy : std_logic_vector(0 to 3);
  signal s_common_drp_do : drp_data_t;
  signal s_common_drp_rdy : std_logic;

  signal s_lane_status : status_vector(0 to config_c.lane_count-1);
  signal s_lane_monitor : monitor_vector(0 to config_c.lane_count-1);
  signal s_lane_term_off : std_ulogic_vector(0 to config_c.lane_count-1);

begin

  assert config_c.lane_count <= 4
    report lane_count_msg_c
    severity failure;

  lane_count_check : nsl_synthesis.assertion.synth_assert
    generic map(
      message_c => lane_count_msg_c,
      condition_c => config_c.lane_count <= 4
      )
    port map(
      unused_i => '0'
      );

  assert config_c.pll_count >= 1 and config_c.plls(0).enabled
    report pll_count_msg_c
    severity failure;

  pll_count_check : nsl_synthesis.assertion.synth_assert
    generic map(
      message_c => pll_count_msg_c,
      condition_c => config_c.pll_count >= 1 and config_c.plls(0).enabled
      )
    port map(
      unused_i => '0'
      );

  assert ref_clock_c'length <= refclk_vec_length_c
    report ref_clk_count_msg_c
    severity failure;

  ref_clk_count_check : nsl_synthesis.assertion.synth_assert
    generic map(
      message_c => ref_clk_count_msg_c,
      condition_c => ref_clock_c'length <= refclk_vec_length_c
      )
    port map(
      unused_i => '0'
      );

  assert nsl_transceiver.cluster.is_valid(config_c)
    report cluster_valid_msg_c
    severity failure;

  cluster_valid_check : nsl_synthesis.assertion.synth_assert
    generic map(
      message_c => cluster_valid_msg_c,
      condition_c => nsl_transceiver.cluster.is_valid(config_c)
      )
    port map(
      unused_i => '0'
      );

  assert lanes_supported
    report lane_msg_c
    severity failure;

  lane_check : nsl_synthesis.assertion.synth_assert
    generic map(
      message_c => lane_msg_c,
      condition_c => lanes_supported
      )
    port map(
      unused_i => '0'
      );

  assert rates_agree
    report rate_msg_c
    severity failure;

  rate_check : nsl_synthesis.assertion.synth_assert
    generic map(
      message_c => rate_msg_c,
      condition_c => rates_agree
      )
    port map(
      unused_i => '0'
      );

  assert rate_supported
    report rate_range_msg_c
    severity failure;

  rate_range_check : nsl_synthesis.assertion.synth_assert
    generic map(
      message_c => rate_range_msg_c,
      condition_c => rate_supported
      )
    port map(
      unused_i => '0'
      );

  assert stable_mhz_c /= 0
    report stable_clk_msg_c
    severity failure;

  stable_clk_check : nsl_synthesis.assertion.synth_assert
    generic map(
      message_c => stable_clk_msg_c,
      condition_c => stable_mhz_c /= 0
      )
    port map(
      unused_i => '0'
      );

  s_refclk_vec <= build_refclk_vec(ref_clock_c, ref_clock_i);
  s_stable_clock <= s_refclk_vec(clock_id("stableclk"));
  apb_clock_o <= s_stable_clock;

  -- The channels only take the reference clocks for their own PLL.
  lane_refclks: if not qpll_mode_c generate
    s_lane_refclk_vec <= s_refclk_vec;
  end generate;

  no_lane_refclks: if qpll_mode_c generate
    s_lane_refclk_vec <= (others => '0');
  end generate;

  -- Out of band clock ------------------------------------------------
  -- The clock of the out of band detector of the lanes with the
  -- sideband (see oob_half_c): the stable clock, which always runs,
  -- divided by 2 * oob_half_c. A toggle flip-flop gives a 50 % duty
  -- cycle. The lanes take it on SIGVALIDCLK straight from the fabric.

  oob_divider: process(s_stable_clock) is
  begin
    if rising_edge(s_stable_clock) then
      if s_oob_count = 0 then
        s_oob_count <= oob_half_c - 1;
        s_oob_clock <= not s_oob_clock;
      else
        s_oob_count <= s_oob_count - 1;
      end if;
    end if;
  end process;

  -- Configuration bus ------------------------------------------------

  csr: nsl_amba.apb.apb_regmap
    generic map(
      config_c => nsl_transceiver.cluster.csr_config_c,
      reg_count_l2_c => reg_count_l2_c
      )
    port map(
      clock_i => s_stable_clock,
      reset_n_i => apb_reset_n_i,
      apb_i => apb_m_i,
      apb_o => apb_s_o,
      reg_no_o => s_reg_no,
      w_value_o => s_w_value,
      w_strobe_o => s_w_strobe,
      r_value_i => s_r_value,
      r_strobe_o => s_r_strobe,
      w_ready_i => s_w_ready,
      r_valid_i => s_r_valid,
      r_error_i => s_r_error
      );

  regs: process(s_stable_clock, apb_reset_n_i) is
  begin
    if rising_edge(s_stable_clock) then
      r <= rin;
    end if;

    if apb_reset_n_i = '0' then
      r <= regs_reset_c;
    end if;
  end process;

  -- The DRP ports serve two masters: the configuration bus, which goes
  -- first, and the termination of the receivers, which follows the
  -- sideband of their lane. A change of the latter reads the register
  -- it shares with other settings, then writes it back.
  transition: process(r, s_reg_no, s_w_value, s_w_strobe, s_r_strobe,
                      s_lane_drp_rdy, s_lane_drp_do,
                      s_common_drp_rdy, s_common_drp_do, s_lane_term_off,
                      s_lane_power_good) is
    variable target_v, lane_v, reg_v : natural;
    variable rdy_v : std_ulogic;
    variable do_v : drp_data_t;
  begin
    rin <= r;
    -- DRPEN and DRPWE are single-cycle strobes (UG576 p93), so is the
    -- reset of a port that does not answer.
    rin.drp_en <= '0';
    rin.drp_we <= '0';
    rin.drp_reset <= '0';

    target_v := (s_reg_no mod drp_window_c) / drp_target_size_c;
    -- Only meaningful for register numbers in their own window.
    lane_v := ((s_reg_no - ports_base_c) mod 2**10) / ports_size_c;
    reg_v := (s_reg_no - ports_base_c) mod ports_size_c;

    if r.drp_target = common_target_c then
      rdy_v := s_common_drp_rdy;
      do_v := s_common_drp_do;
    else
      rdy_v := s_lane_drp_rdy(r.drp_target);
      do_v := s_lane_drp_do(r.drp_target);
    end if;

    if r.drp_timer /= drp_timeout_c then
      rin.drp_timer <= r.drp_timer + 1;
    end if;

    case r.drp_state is
      when DRP_IDLE =>
        rin.drp_timer <= 0;

        for i in 0 to config_c.lane_count-1 loop
          if config_c.lanes(i).enabled and config_c.lanes(i).pipe_sideband
            and s_lane_power_good(i) = '1'
            and (r.term_known(i) = '0' or r.term_off(i) /= s_lane_term_off(i)) then
            rin.drp_state <= DRP_TERM_READ;
            rin.drp_target <= i;
            rin.drp_addr <= to_unsigned(rx_cm_sel_addr_c, 10);
            rin.drp_en <= '1';
          end if;
        end loop;

        if (s_w_strobe = '1' or s_r_strobe = '1') and is_drp(s_reg_no) then
          rin.drp_state <= DRP_WAIT;
          rin.drp_target <= target_v;
          rin.drp_addr <= to_unsigned(s_reg_no mod drp_target_size_c, 10);
          rin.drp_di <= std_logic_vector(s_w_value(15 downto 0));
          rin.drp_we <= s_w_strobe;
          rin.drp_en <= '1';
        end if;

      when DRP_WAIT =>
        if rdy_v = '1' then
          rin.drp_do <= do_v;
          rin.drp_error <= '0';
          rin.drp_state <= DRP_DONE;
        elsif r.drp_timer = drp_timeout_c then
          rin.drp_do <= (others => '0');
          rin.drp_error <= '1';
          rin.drp_reset <= '1';
          rin.drp_state <= DRP_DONE;
        end if;

      when DRP_DONE =>
        rin.drp_state <= DRP_IDLE;

      when DRP_TERM_READ =>
        if rdy_v = '1' then
          rin.drp_di <= do_v;
          if s_lane_term_off(r.drp_target) = '1' then
            rin.drp_di(1 downto 0) <= rx_cm_floating_c;
          else
            rin.drp_di(1 downto 0) <= rx_cm_programmable_c;
          end if;
          rin.term_known(r.drp_target) <= '0';
          rin.term_off(r.drp_target) <= s_lane_term_off(r.drp_target);
          rin.drp_we <= '1';
          rin.drp_en <= '1';
          rin.drp_timer <= 0;
          rin.drp_state <= DRP_TERM_WRITE;
        elsif r.drp_timer = drp_timeout_c then
          rin.drp_reset <= '1';
          rin.drp_state <= DRP_IDLE;
        end if;

      when DRP_TERM_WRITE =>
        if rdy_v = '1' then
          rin.term_known(r.drp_target) <= '1';
          rin.drp_state <= DRP_IDLE;
        elsif r.drp_timer = drp_timeout_c then
          rin.drp_reset <= '1';
          rin.drp_state <= DRP_IDLE;
        end if;
    end case;

    if s_w_strobe = '1' and s_reg_no >= ports_base_c
      and lane_v < config_c.lane_count
      and s_reg_no < ports_base_c + config_c.lane_count * ports_size_c then
      case reg_v is
        when control_reg_c => rin.control(lane_v) <= std_ulogic_vector(s_w_value);
        when driver_reg_c => rin.driver(lane_v) <= std_ulogic_vector(s_w_value);
        when eq_reg_c => rin.eq(lane_v) <= std_ulogic_vector(s_w_value);
        when others => null;
      end case;
    end if;
  end process;

  -- Answers: a DRP access when the port did, anything else at once.
  mealy: process(r, s_reg_no, s_lane_status, s_lane_monitor, s_pll_lock_sync,
                 s_pll_refclk_lost_sync, s_pll_done, s_power_good) is
    variable lane_v, reg_v : natural;
    variable value_v : word_t;
  begin
    value_v := (others => '0');
    s_r_error <= '0';
    s_w_ready <= '1';
    s_r_valid <= '1';

    lane_v := ((s_reg_no - ports_base_c) mod 2**10) / ports_size_c;
    reg_v := (s_reg_no - ports_base_c) mod ports_size_c;

    if is_drp(s_reg_no) then
      value_v(15 downto 0) := std_ulogic_vector(r.drp_do);
      s_r_error <= r.drp_error;
      if r.drp_state = DRP_DONE then
        s_w_ready <= '1';
        s_r_valid <= '1';
      else
        s_w_ready <= '0';
        s_r_valid <= '0';
      end if;
    elsif s_reg_no >= ports_base_c and lane_v < config_c.lane_count
      and s_reg_no < ports_base_c + config_c.lane_count * ports_size_c then
      case reg_v is
        when control_reg_c => value_v := r.control(lane_v);
        when driver_reg_c => value_v := r.driver(lane_v);
        when eq_reg_c => value_v := r.eq(lane_v);
        when status_reg_c =>
          value_v(10 downto 0) := s_lane_status(lane_v)(10 downto 0);
          value_v(2) := s_pll_lock_sync(lane_v);
          value_v(11) := r.term_known(lane_v) and r.term_off(lane_v);
          value_v(23 downto 16) := s_lane_monitor(lane_v);
        when others => s_r_error <= '1';
      end case;
    elsif s_reg_no >= ports_base_c + common_target_c * ports_size_c
      and s_reg_no < ports_base_c + (common_target_c + 1) * ports_size_c then
      case reg_v is
        when 0 =>
          value_v(15 downto 0) := std_ulogic_vector(to_unsigned(line_rate_mbps, 16));
          value_v(19 downto 16) := std_ulogic_vector(to_unsigned(config_c.lane_count, 4));
          value_v(23 downto 20) := std_ulogic_vector(to_unsigned(out_div_c, 4));
          value_v(24) := to_logic(qpll_mode_c);
        when 1 =>
          value_v(15 downto 0) := std_ulogic_vector(to_unsigned(ref_mhz_c, 16));
          value_v(31 downto 16) := std_ulogic_vector(to_unsigned(stable_mhz_c, 16));
        when 2 =>
          value_v(15 downto 0) := std_ulogic_vector(to_unsigned(vco_mhz, 16));
        when status_reg_c =>
          value_v(0) := '1';
          value_v(2) := '1';
          for i in 0 to config_c.lane_count-1 loop
            if config_c.lanes(i).enabled then
              value_v(0) := value_v(0) and s_pll_lock_sync(i);
              value_v(1) := value_v(1) or s_pll_refclk_lost_sync(i);
              value_v(2) := value_v(2) and s_pll_done(i);
            end if;
          end loop;
          value_v(3) := s_power_good;
        when others => s_r_error <= '1';
      end case;
    else
      s_r_error <= '1';
    end if;

    s_r_value <= unsigned(value_v);
  end process;

  s_drp_addr <= std_logic_vector(r.drp_addr);
  s_common_drp_addr <= "000000" & std_logic_vector(r.drp_addr);
  s_drp_di <= r.drp_di;
  s_drp_we <= r.drp_we;
  drp_targets: for i in 0 to common_target_c generate
    s_drp_en(i) <= r.drp_en when r.drp_target = i else '0';
    s_drp_reset(i) <= r.drp_reset when r.drp_target = i else '0';
  end generate;

  -- Lanes the configuration does not have never answer.
  absent_lanes: for i in 0 to 3 generate
    absent: if not is_lane(i) generate
      s_lane_drp_do(i) <= (others => '0');
      s_lane_drp_rdy(i) <= '0';
    end generate;
  end generate;

  -- The power of the quad is good once every channel says so.
  quad_power: process(s_lane_power_good) is
    variable good_v : std_ulogic;
  begin
    good_v := '1';
    for i in 0 to config_c.lane_count-1 loop
      if config_c.lanes(i).enabled then
        good_v := good_v and s_lane_power_good(i);
      end if;
    end loop;
    s_power_good <= good_v;
  end process;

  -- Quad PLL --------------------------------------------------------

  quad_pll: if qpll_mode_c generate

    signal s_qpll_lock, s_qpll_refclk_lost : std_logic;
    signal s_qpll_lock_sync, s_qpll_refclk_lost_sync : std_ulogic;
    signal s_qpll_reset, s_qpll_done : std_ulogic;

  begin

    qpll_reset: gthe4_pll_reset_fsm
      generic map(
        hold_delay_c => pll_hold_c,
        timeout_delay_c => pll_timeout_c
        )
      port map(
        clock_i => s_stable_clock,
        reset_n_i => reset_n_i,
        power_good_i => s_power_good,
        locked_i => s_qpll_lock_sync,
        pll_reset_o => s_qpll_reset,
        done_o => s_qpll_done
        );

    qpll_lock_sync: nsl_clocking.async.async_deglitcher
      port map(
        clock_i => s_stable_clock,
        data_i => s_qpll_lock,
        data_o => s_qpll_lock_sync
        );

    qpll_lost_sync: nsl_clocking.async.async_deglitcher
      port map(
        clock_i => s_stable_clock,
        data_i => s_qpll_refclk_lost,
        data_o => s_qpll_refclk_lost_sync
        );

    s_pll_lock <= (others => s_qpll_lock);
    s_pll_lock_sync <= (others => s_qpll_lock_sync);
    s_pll_refclk_lost_sync <= (others => s_qpll_refclk_lost_sync);
    s_pll_done <= (others => s_qpll_done);
    -- The PLLs of the channels stay off.
    s_pll_reset <= (others => '1');

    gthe4_common_i: GTHE4_COMMON
      generic map(
        AEN_QPLL0_FBDIV => '1',
        AEN_QPLL1_FBDIV => '1',
        AEN_SDM0TOGGLE => '0',
        AEN_SDM1TOGGLE => '0',
        A_SDM0TOGGLE => '0',
        A_SDM1DATA_HIGH => "000000000",
        A_SDM1DATA_LOW => "0000000000000000",
        A_SDM1TOGGLE => '0',
        BIAS_CFG0 => "0000000000000000",
        BIAS_CFG1 => "0000000000000000",
        BIAS_CFG2 => "0000000100100100",
        BIAS_CFG3 => "0000000001000001",
        BIAS_CFG4 => "0000000000010000",
        BIAS_CFG_RSVD => "0000000000000000",
        COMMON_CFG0 => "0000000000000000",
        COMMON_CFG1 => "0000000000000000",
        POR_CFG => "0000000000000000",
        PPF0_CFG => qpll0_attr_c.ppf_cfg,
        PPF1_CFG => "0000011000000000",
        QPLL0CLKOUT_RATE => "HALF",
        QPLL0_CFG0 => qpll0_attr_c.cfg0,
        QPLL0_CFG1 => "1101000000111000",
        QPLL0_CFG1_G3 => "1101000000111000",
        QPLL0_CFG2 => qpll0_attr_c.cfg2,
        QPLL0_CFG2_G3 => qpll0_attr_c.cfg2,
        QPLL0_CFG3 => "0000000100100000",
        QPLL0_CFG4 => qpll0_attr_c.cfg4,
        QPLL0_CP => "0011111111",
        QPLL0_CP_G3 => "0000001111",
        QPLL0_FBDIV => qpll0_c.n,
        QPLL0_FBDIV_G3 => 160,
        QPLL0_INIT_CFG0 => "0000001010110010",
        QPLL0_INIT_CFG1 => "00000000",
        QPLL0_LOCK_CFG => "0010010111101000",
        QPLL0_LOCK_CFG_G3 => "0010010111101000",
        QPLL0_LPF => qpll0_attr_c.lpf,
        QPLL0_LPF_G3 => "0111010101",
        QPLL0_PCI_EN => '0',
        QPLL0_RATE_SW_USE_DRP => '1',
        QPLL0_REFCLK_DIV => qpll0_c.m,
        QPLL0_SDM_CFG0 => "0000000010000000",
        QPLL0_SDM_CFG1 => "0000000000000000",
        QPLL0_SDM_CFG2 => "0000000000000000",
        QPLL1CLKOUT_RATE => "HALF",
        QPLL1_CFG0 => "0011001100011100",
        QPLL1_CFG1 => "1101000000111000",
        QPLL1_CFG1_G3 => "1101000000111000",
        QPLL1_CFG2 => "0000111111000011",
        QPLL1_CFG2_G3 => "0000111111000011",
        QPLL1_CFG3 => "0000000100100000",
        QPLL1_CFG4 => "0000000000000011",
        QPLL1_CP => "0011111111",
        QPLL1_CP_G3 => "0001111111",
        QPLL1_FBDIV => 66,
        QPLL1_FBDIV_G3 => 80,
        QPLL1_INIT_CFG0 => "0000001010110010",
        QPLL1_INIT_CFG1 => "00000000",
        QPLL1_LOCK_CFG => "0010010111101000",
        QPLL1_LOCK_CFG_G3 => "0010010111101000",
        QPLL1_LPF => "1000011111",
        QPLL1_LPF_G3 => "0111010100",
        QPLL1_PCI_EN => '0',
        QPLL1_RATE_SW_USE_DRP => '1',
        QPLL1_REFCLK_DIV => 1,
        QPLL1_SDM_CFG0 => "0000000010000000",
        QPLL1_SDM_CFG1 => "0000000000000000",
        QPLL1_SDM_CFG2 => "0000000000000000",
        RSVD_ATTR0 => "0000000000000000",
        RSVD_ATTR1 => "0000000000000000",
        RSVD_ATTR2 => "0000000000000000",
        RSVD_ATTR3 => "0000000000000000",
        RXRECCLKOUT0_SEL => "00",
        RXRECCLKOUT1_SEL => "00",
        SARC_ENB => '0',
        SARC_SEL => '0',
        SDM0INITSEED0_0 => "0000000100010001",
        SDM0INITSEED0_1 => "000010001",
        SDM1INITSEED0_0 => "0000000100010001",
        SDM1INITSEED0_1 => "000010001",
        SIM_DEVICE => "ULTRASCALE_PLUS"
        )
      port map(
        DRPDO => s_common_drp_do,
        DRPRDY => s_common_drp_rdy,
        PMARSVDOUT0 => open,
        PMARSVDOUT1 => open,
        QPLL0FBCLKLOST => open,
        QPLL0LOCK => s_qpll_lock,
        QPLL0OUTCLK => s_qpll_clock,
        QPLL0OUTREFCLK => s_qpll_refclock,
        QPLL0REFCLKLOST => s_qpll_refclk_lost,
        QPLL1FBCLKLOST => open,
        QPLL1LOCK => open,
        QPLL1OUTCLK => open,
        QPLL1OUTREFCLK => open,
        QPLL1REFCLKLOST => open,
        QPLLDMONITOR0 => open,
        QPLLDMONITOR1 => open,
        REFCLKOUTMONITOR0 => open,
        REFCLKOUTMONITOR1 => open,
        RXRECCLK0SEL => open,
        RXRECCLK1SEL => open,
        SDM0FINALOUT => open,
        SDM0TESTDATA => open,
        SDM1FINALOUT => open,
        SDM1TESTDATA => open,
        TCONGPO => open,
        TCONRSVDOUT0 => open,
        BGBYPASSB => '1',
        BGMONITORENB => '1',
        BGPDB => '1',
        BGRCALOVRD => "11111",
        BGRCALOVRDENB => '1',
        DRPADDR => s_common_drp_addr,
        DRPCLK => s_stable_clock,
        DRPDI => s_drp_di,
        DRPEN => s_drp_en(common_target_c),
        DRPWE => s_drp_we,
        GTGREFCLK0 => '0',
        GTGREFCLK1 => '0',
        GTNORTHREFCLK00 => s_refclk_vec(clock_id("gtnorthrefclk0")),
        GTNORTHREFCLK01 => '0',
        GTNORTHREFCLK10 => s_refclk_vec(clock_id("gtnorthrefclk1")),
        GTNORTHREFCLK11 => '0',
        GTREFCLK00 => s_refclk_vec(clock_id("gtrefclk0")),
        GTREFCLK01 => '0',
        GTREFCLK10 => s_refclk_vec(clock_id("gtrefclk1")),
        GTREFCLK11 => '0',
        GTSOUTHREFCLK00 => s_refclk_vec(clock_id("gtsouthrefclk0")),
        GTSOUTHREFCLK01 => '0',
        GTSOUTHREFCLK10 => s_refclk_vec(clock_id("gtsouthrefclk1")),
        GTSOUTHREFCLK11 => '0',
        PCIERATEQPLL0 => "000",
        PCIERATEQPLL1 => "000",
        PMARSVD0 => "00000000",
        PMARSVD1 => "00000000",
        QPLL0CLKRSVD0 => '0',
        QPLL0CLKRSVD1 => '0',
        QPLL0FBDIV => "00000000",
        QPLL0LOCKDETCLK => s_stable_clock,
        QPLL0LOCKEN => '1',
        QPLL0PD => '0',
        QPLL0REFCLKSEL => pll_refclk_sel_c,
        QPLL0RESET => s_qpll_reset,
        QPLL1CLKRSVD0 => '0',
        QPLL1CLKRSVD1 => '0',
        QPLL1FBDIV => "00000000",
        QPLL1LOCKDETCLK => '0',
        QPLL1LOCKEN => '0',
        QPLL1PD => '1',
        QPLL1REFCLKSEL => "001",
        QPLL1RESET => '1',
        QPLLRSVD1 => "00000000",
        QPLLRSVD2 => "00000",
        QPLLRSVD3 => "00000",
        QPLLRSVD4 => "00000000",
        RCALENB => '1',
        SDM0DATA => (others => '0'),
        SDM0RESET => '0',
        SDM0TOGGLE => '0',
        SDM0WIDTH => "00",
        SDM1DATA => (others => '0'),
        SDM1RESET => '0',
        SDM1TOGGLE => '0',
        SDM1WIDTH => "00",
        TCONGPI => (others => '0'),
        TCONPOWERUP => '0',
        TCONRESET => "00",
        TCONRSVDIN1 => "00"
        );

  end generate;

  no_quad_pll: if not qpll_mode_c generate
    s_qpll_clock <= '0';
    s_qpll_refclock <= '0';
    s_common_drp_do <= (others => '0');
    s_common_drp_rdy <= '0';
  end generate;

  -- Lanes ------------------------------------------------------------

  lanes: for lane_idx in 0 to config_c.lane_count-1 generate

    absent: if not config_c.lanes(lane_idx).enabled generate
      lane_tx_o(lane_idx).p <= '0';
      lane_tx_o(lane_idx).n <= '1';
      lane_tx_clock_o(lane_idx) <= '0';
      lane_rx_clock_o(lane_idx) <= '0';
      tx_s_o(lane_idx) <= (ready => '0', pll_lock => '0', status => (others => '0'));
      rx_m_o(lane_idx) <= (data => (others => (others => '-')),
                           aux => (others => (others => '-')),
                           valid => '0',
                           pma_lock => '0',
                           pcs_aligned => '0',
                           clock_corrected => '0',
                           elec_idle => '0',
                           status => (others => '0'),
                           prbs_locked => '0',
                           prbs_error => '0');
      s_lane_power_good(lane_idx) <= '0';
      s_lane_status(lane_idx) <= (others => '0');
      s_lane_monitor(lane_idx) <= (others => '0');
      s_lane_term_off(lane_idx) <= '0';

      -- The quad PLL serves every lane, this one included.
      no_channel_pll: if not qpll_mode_c generate
        s_pll_lock(lane_idx) <= '0';
        s_pll_lock_sync(lane_idx) <= '0';
        s_pll_refclk_lost_sync(lane_idx) <= '0';
        s_pll_reset(lane_idx) <= '1';
        s_pll_done(lane_idx) <= '0';
      end generate;
    end generate;

    used: if config_c.lanes(lane_idx).enabled generate

      constant lane_c : nsl_transceiver.lane.config_t := config_c.lanes(lane_idx);
      constant sync_c : sync_t := lane_sync(lane_c);
      -- An 8b/10b lane uses the codec and the comma alignment of the
      -- channel.
      constant coded_c : boolean := is_coded(lane_c);
      constant coded_l_c : std_ulogic := to_logic(coded_c);
      -- An 8b/10b lane with a clock-correction sequence runs its
      -- receiver on its transmit clock, the elastic buffer adding and
      -- removing the sequence to absorb the difference.
      constant local_rx_clock_c : boolean := local_rx_clock(lane_c);
      constant pipe_c : boolean := lane_c.pipe_sideband;
      -- Whether lane_aligner tells when to look for commas.
      constant supervised_c : boolean := local_rx_clock_c and not pipe_c;

      constant byte_count_c : natural := lane_c.data_byte_count;
      constant data_width_c : data_width_t := determine_data_width(byte_count_c, coded_c);
      constant interface_width_c : natural := data_width_c.interface_width;
      constant interface_byte_count_c : natural := interface_width_c / 8;
      constant width_ratio_c : real := real(interface_byte_count_c) / real(byte_count_c);
      -- Whether the receiver has a 2-byte internal data path behind
      -- its 4-byte interface.
      constant rx_half_path_c : boolean
        := rx_half_path(byte_count_c, sync_c, line_rate_mbps, lane_c.spread_spectrum);
      constant rx_data_width_c : data_width_t := rx_data_width(data_width_c, rx_half_path_c);
      constant out_clock_multiple_c : positive
        := out_clock_multiple(out_div_c, data_width_c, byte_count_c, rx_half_path_c);

      constant comma_enable_c : std_logic_vector(9 downto 0) := (others => coded_l_c);
      constant rxelecidlemode_c : std_logic_vector(1 downto 0) := rxelecidlemode(lane_c);
      constant rxbuf_attr_c : rxbuf_attributes_t
        := rxbuf_attributes(rx_data_width_c, sync_c, lane_c.spread_spectrum);
      constant rxcdr_attr_c : rxcdr_attributes_t
        := rxcdr_attributes(line_rate_mbps, out_div_c, rx_data_width_c, coded_c, lane_c.spread_spectrum);

      -- Clocks: what the channel gives, what its interface runs on,
      -- and what the words of the lane do.
      signal s_tx_out_clock, s_tx_interface_clock, s_tx_clock : std_ulogic;
      signal s_rx_out_clock, s_rx_interface_clock, s_rx_clock : std_ulogic;
      -- RXUSRCLK: the clock of the internal data path of the receiver.
      signal s_rx_path_clock : std_ulogic;
      signal s_tx_clock_clear, s_tx_clear_sync, s_tx_ce_sync : std_ulogic;
      signal s_sigvalid_clock : std_ulogic;

      signal s_power_good_raw : std_logic;
      signal s_power_good_sync : std_ulogic;
      signal s_powering_up : std_ulogic := '1';
      signal s_power_up_count : natural range 0 to power_up_c := power_up_c;
      signal s_gtrxreset_out : std_ulogic := '1';
      signal s_rx_rate : std_logic_vector(2 downto 0);

      signal s_gttxreset, s_gtrxreset, s_tx_progdiv_reset : std_ulogic;
      signal s_tx_user_ready, s_rx_user_ready : std_ulogic;
      signal s_tx_done, s_rx_done, s_lane_done, s_user_reset_n : std_ulogic;
      signal s_tx_pma_reset_done, s_tx_progdiv_done, s_rx_pma_reset_done : std_logic;
      signal s_tx_pma_reset_done_sync, s_tx_progdiv_done_sync, s_rx_pma_reset_done_sync : std_ulogic;
      signal s_tx_reset_done, s_rx_reset_done : std_logic;
      signal s_tx_reset_done_sync, s_rx_reset_done_sync : std_ulogic;
      signal s_tx_request, s_rx_request, s_rx_wait_tx, s_rx_reset_req : std_ulogic;
      signal s_pll_ready : std_ulogic;
      signal s_pma_reset_n : std_ulogic_vector(0 downto 0);
      signal s_done_sync : std_ulogic_vector(1 downto 0);

      signal s_cpll_lock, s_cpll_refclk_lost : std_logic;

      -- Words of the lane, then of the interface of the channel, and
      -- the flags of each byte.
      signal s_tx_data, s_rx_data : std_ulogic_vector(byte_count_c*8-1 downto 0);
      signal s_tx_charisk, s_tx_disp_frc, s_tx_disp_val : std_ulogic_vector(byte_count_c-1 downto 0);
      signal s_rx_charisk, s_rx_disp_err, s_rx_code_err : std_ulogic_vector(byte_count_c-1 downto 0);
      signal s_if_tx_data, s_if_rx_data : std_ulogic_vector(interface_width_c-1 downto 0);
      signal s_if_tx_charisk, s_if_tx_disp_frc, s_if_tx_disp_val : std_ulogic_vector(interface_byte_count_c-1 downto 0);
      signal s_if_rx_charisk, s_if_rx_disp_err, s_if_rx_code_err : std_ulogic_vector(interface_byte_count_c-1 downto 0);

      signal s_gt_tx_data, s_gt_rx_data : std_logic_vector(127 downto 0);
      signal s_txctrl0, s_txctrl1, s_rxctrl0, s_rxctrl1 : std_logic_vector(15 downto 0);
      signal s_txctrl2, s_rxctrl3 : std_logic_vector(7 downto 0);
      signal s_tx_bypass : std_logic_vector(7 downto 0);
      signal s_rx_prbs_error, s_rx_prbs_locked : std_logic;

      signal s_align_en : std_ulogic;
      signal s_rx_byte_aligned : std_logic;
      signal s_rx_clk_cor_cnt : std_logic_vector(1 downto 0);

      -- Sideband.
      signal s_tx_elec_idle, s_tx_detect_rx : std_logic;
      signal s_pd, s_rx_pd : std_logic_vector(1 downto 0);
      signal s_rx_buf_reset : std_logic;
      signal s_rx_elec_idle, s_phy_status, s_rx_valid : std_logic;
      signal s_rx_status : std_logic_vector(2 downto 0);

      signal s_loopback, s_loopback_reg : std_logic_vector(2 downto 0);
      signal s_tx_diff_ctrl : std_logic_vector(4 downto 0);
      signal s_tx_precursor : std_logic_vector(4 downto 0);
      signal s_tx_postcursor, s_tx_postcursor_reg : std_logic_vector(4 downto 0);
      signal s_rx_cdr_hold, s_eyescan_reset, s_rx_dfelpm_reset, s_rx_lpm_en : std_logic;
      signal s_rx_cdr_hold_req : std_logic;
      signal s_rx_monitor_sel : std_logic_vector(1 downto 0);
      signal s_rx_eq : std_logic_vector(23 downto 0);

      -- Ports synchronous to the user clock of their direction.
      signal s_tx_sync_in, s_tx_sync : std_ulogic_vector(1 downto 0);
      signal s_rx_sync_in, s_rx_sync : std_ulogic_vector(0 downto 0);
      signal s_tx_polarity, s_tx_inhibit, s_rx_polarity : std_logic;

      -- What the channel reports, crossed to the configuration bus.
      signal s_eyescan_error : std_logic;
      signal s_rx_buf_status : std_logic_vector(2 downto 0);
      signal s_tx_buf_status : std_logic_vector(1 downto 0);
      signal s_rx_monitor : std_logic_vector(7 downto 0);
      signal s_report, s_report_sync : std_ulogic_vector(14 downto 0);

    begin

      -- Clocks -------------------------------------------------------
      -- The programmable divider of the transmitter gives TXOUTCLK.
      -- The buffers wait for it, and start together.

      s_tx_clock_clear <= not (s_tx_pma_reset_done and s_tx_progdiv_done);

      tx_bufg_sync: BUFG_GT_SYNC
        port map(
          CESYNC => s_tx_ce_sync,
          CLRSYNC => s_tx_clear_sync,
          CE => '1',
          CLK => s_tx_out_clock,
          CLR => s_tx_clock_clear
          );

      tx_interface_bufg: BUFG_GT
        generic map(
          SIM_DEVICE => "ULTRASCALE_PLUS"
          )
        port map(
          O => s_tx_interface_clock,
          CE => s_tx_ce_sync,
          CEMASK => '0',
          CLR => s_tx_clear_sync,
          CLRMASK => '0',
          DIV => bufg_gt_div_assign(1.0, out_clock_multiple_c),
          I => s_tx_out_clock
          );

      tx_same_clock: if byte_count_c = interface_byte_count_c generate
        s_tx_clock <= s_tx_interface_clock;
      end generate;

      -- The words are half the interface: their clock is twice the one
      -- of the latter.
      tx_word_clock: if byte_count_c /= interface_byte_count_c generate
        tx_bufg: BUFG_GT
          generic map(
            SIM_DEVICE => "ULTRASCALE_PLUS"
            )
          port map(
            O => s_tx_clock,
            CE => s_tx_ce_sync,
            CEMASK => '0',
            CLR => s_tx_clear_sync,
            CLRMASK => '0',
            DIV => bufg_gt_div_assign(width_ratio_c, out_clock_multiple_c),
            I => s_tx_out_clock
            );
      end generate;

      rx_local: if local_rx_clock_c generate
        s_rx_interface_clock <= s_tx_interface_clock;
        s_rx_clock <= s_tx_clock;
      end generate;

      rx_recovered: if not local_rx_clock_c generate
        signal s_clear, s_clear_sync, s_ce_sync : std_ulogic;
      begin
        s_clear <= not s_rx_pma_reset_done;

        rx_bufg_sync: BUFG_GT_SYNC
          port map(
            CESYNC => s_ce_sync,
            CLRSYNC => s_clear_sync,
            CE => '1',
            CLK => s_rx_out_clock,
            CLR => s_clear
            );

        rx_bufg: BUFG_GT
          generic map(
            SIM_DEVICE => "ULTRASCALE_PLUS"
            )
          port map(
            O => s_rx_interface_clock,
            CE => s_ce_sync,
            CEMASK => '0',
            CLR => s_clear_sync,
            CLRMASK => '0',
            DIV => "000",
            I => s_rx_out_clock
            );

        s_rx_clock <= s_rx_interface_clock;
      end generate;

      rx_full_path: if not rx_half_path_c generate
        s_rx_path_clock <= s_rx_interface_clock;
      end generate;

      -- Such a lane corrects its clock, so its receiver is on the
      -- transmit clock: both clocks of the receiver come from TXOUTCLK.
      rx_fast_path: if rx_half_path_c generate
        rx_path_bufg: BUFG_GT
          generic map(
            SIM_DEVICE => "ULTRASCALE_PLUS"
            )
          port map(
            O => s_rx_path_clock,
            CE => s_tx_ce_sync,
            CEMASK => '0',
            CLR => s_tx_clear_sync,
            CLRMASK => '0',
            DIV => bufg_gt_div_assign(2.0, out_clock_multiple_c),
            I => s_tx_out_clock
            );
      end generate;

      lane_tx_clock_o(lane_idx) <= s_tx_clock;
      lane_rx_clock_o(lane_idx) <= s_rx_clock;

      -- The out of band detector of a lane with the sideband runs on
      -- SIGVALIDCLK. Other lanes have it powered down.
      oob_clocked: if pipe_c generate
        s_sigvalid_clock <= s_oob_clock;
      end generate;

      oob_unused: if not pipe_c generate
        s_sigvalid_clock <= '0';
      end generate;

      -- Power up -----------------------------------------------------
      -- Until its power is good, and for a while after, a receiver has
      -- to be powered down, set for another rate and out of reset, then
      -- to leave all three together. UG576 does not tell, but every
      -- channel the vendor wizard sets up for this family goes through
      -- it (its delay_powergood block).

      power_good_sync: nsl_clocking.async.async_deglitcher
        port map(
          clock_i => s_stable_clock,
          data_i => s_power_good_raw,
          data_o => s_power_good_sync
          );

      s_lane_power_good(lane_idx) <= s_power_good_sync;

      power_up: process(s_stable_clock) is
      begin
        if rising_edge(s_stable_clock) then
          if s_power_good_sync /= '1' then
            s_power_up_count <= power_up_c;
            s_powering_up <= '1';
            s_gtrxreset_out <= '1';
          elsif s_power_up_count /= 0 then
            s_power_up_count <= s_power_up_count - 1;
            s_gtrxreset_out <= '0';
          else
            s_powering_up <= '0';
            s_gtrxreset_out <= s_gtrxreset;
          end if;
        end if;
      end process;

      s_rx_pd <= "11" when s_powering_up = '1' else s_pd;
      s_rx_rate <= "001" when s_powering_up = '1' else "000";

      -- PLL of the channel -------------------------------------------

      channel_pll: if not qpll_mode_c generate
        signal s_lock_sync, s_lost_sync, s_reset, s_done : std_ulogic;
      begin

        cpll_lock_sync: nsl_clocking.async.async_deglitcher
          port map(
            clock_i => s_stable_clock,
            data_i => s_cpll_lock,
            data_o => s_lock_sync
            );

        cpll_lost_sync: nsl_clocking.async.async_deglitcher
          port map(
            clock_i => s_stable_clock,
            data_i => s_cpll_refclk_lost,
            data_o => s_lost_sync
            );

        cpll_reset: gthe4_pll_reset_fsm
          generic map(
            hold_delay_c => pll_hold_c,
            timeout_delay_c => pll_timeout_c
            )
          port map(
            clock_i => s_stable_clock,
            reset_n_i => reset_n_i,
            power_good_i => s_power_good_sync,
            locked_i => s_lock_sync,
            pll_reset_o => s_reset,
            done_o => s_done
            );

        s_pll_lock(lane_idx) <= s_cpll_lock;
        s_pll_lock_sync(lane_idx) <= s_lock_sync;
        s_pll_refclk_lost_sync(lane_idx) <= s_lost_sync;
        s_pll_reset(lane_idx) <= s_reset;
        s_pll_done(lane_idx) <= s_done;
      end generate;

      s_pll_ready <= s_pll_lock_sync(lane_idx) and s_pll_done(lane_idx);

      -- Resets -------------------------------------------------------

      pma_reset_sync: nsl_clocking.interdomain.interdomain_reg
        generic map(
          data_width_c => 1
          )
        port map(
          clock_i => s_stable_clock,
          data_i(0) => pma_reset_n_i(lane_idx),
          data_o => s_pma_reset_n
          );

      -- A receiver running on the transmit clock is held in reset until
      -- that clock runs, and starts over whenever the transmitter does.
      s_rx_wait_tx <= not s_tx_done when local_rx_clock_c else '0';

      s_tx_request <= r.control(lane_idx)(ctl_tx_reset_c) or not s_pma_reset_n(0);
      s_rx_request <= r.control(lane_idx)(ctl_rx_reset_c) or not s_pma_reset_n(0)
                      or s_rx_wait_tx or s_rx_reset_req;

      tx_pma_done_sync: nsl_clocking.async.async_deglitcher
        port map(
          clock_i => s_stable_clock,
          data_i => s_tx_pma_reset_done,
          data_o => s_tx_pma_reset_done_sync
          );

      tx_progdiv_done_sync: nsl_clocking.async.async_deglitcher
        port map(
          clock_i => s_stable_clock,
          data_i => s_tx_progdiv_done,
          data_o => s_tx_progdiv_done_sync
          );

      tx_done_sync: nsl_clocking.async.async_deglitcher
        port map(
          clock_i => s_stable_clock,
          data_i => s_tx_reset_done,
          data_o => s_tx_reset_done_sync
          );

      rx_pma_done_sync: nsl_clocking.async.async_deglitcher
        port map(
          clock_i => s_stable_clock,
          data_i => s_rx_pma_reset_done,
          data_o => s_rx_pma_reset_done_sync
          );

      rx_done_sync: nsl_clocking.async.async_deglitcher
        port map(
          clock_i => s_stable_clock,
          data_i => s_rx_reset_done,
          data_o => s_rx_reset_done_sync
          );

      tx_reset: gthe4_reset_fsm
        generic map(
          settle_delay_c => stable_mhz_c * 2,
          timeout_delay_c => stable_mhz_c * 2000
          )
        port map(
          clock_i => s_stable_clock,
          reset_n_i => reset_n_i,
          request_i => s_tx_request,
          pll_locked_i => s_pll_ready,
          pma_reset_done_i => s_tx_pma_reset_done_sync,
          progdiv_reset_done_i => s_tx_progdiv_done_sync,
          reset_done_i => s_tx_reset_done_sync,
          gt_reset_o => s_gttxreset,
          progdiv_reset_o => s_tx_progdiv_reset,
          user_ready_o => s_tx_user_ready,
          done_o => s_tx_done
          );

      rx_reset: gthe4_reset_fsm
        generic map(
          settle_delay_c => stable_mhz_c * 2,
          timeout_delay_c => stable_mhz_c * 2000
          )
        port map(
          clock_i => s_stable_clock,
          reset_n_i => reset_n_i,
          request_i => s_rx_request,
          pll_locked_i => s_pll_ready,
          pma_reset_done_i => s_rx_pma_reset_done_sync,
          reset_done_i => s_rx_reset_done_sync,
          gt_reset_o => s_gtrxreset,
          progdiv_reset_o => open,
          user_ready_o => s_rx_user_ready,
          done_o => s_rx_done
          );

      -- Both sequences, told to the adapter on the transmit clock.
      done_sync: nsl_clocking.async.async_sampler
        generic map(
          data_width_c => 2
          )
        port map(
          clock_i => s_tx_clock,
          data_i(0) => s_tx_done,
          data_i(1) => s_rx_done,
          data_o => s_done_sync
          );

      tx_status: process(s_done_sync) is
        variable v : status_t;
      begin
        v := (others => '0');
        v(sideband_tx_done_c) := s_done_sync(0);
        v(sideband_rx_done_c) := s_done_sync(1);
        tx_s_o(lane_idx).status <= v;
      end process;

      s_lane_done <= s_tx_done and s_rx_done;

      user_reset_sync: nsl_clocking.async.async_edge
        port map(
          clock_i => s_tx_clock,
          data_i => s_lane_done,
          data_o => s_user_reset_n
          );

      -- Run time controls --------------------------------------------

      -- Asynchronous ports, driven from the configuration bus.
      s_loopback_reg <= std_logic_vector(r.control(lane_idx)(ctl_loopback_lsb_c+2 downto ctl_loopback_lsb_c));
      s_rx_lpm_en <= r.control(lane_idx)(ctl_lpm_en_c);
      s_rx_cdr_hold <= r.control(lane_idx)(ctl_cdr_hold_c) or s_rx_cdr_hold_req;
      s_eyescan_reset <= r.control(lane_idx)(ctl_eyescan_reset_c);
      s_rx_dfelpm_reset <= r.control(lane_idx)(ctl_dfelpm_reset_c);
      s_tx_diff_ctrl <= std_logic_vector(r.driver(lane_idx)(4 downto 0));
      s_tx_precursor <= std_logic_vector(r.driver(lane_idx)(12 downto 8));
      s_tx_postcursor_reg <= std_logic_vector(r.driver(lane_idx)(20 downto 16));
      s_rx_eq <= std_logic_vector(r.eq(lane_idx)(23 downto 0));
      s_rx_monitor_sel <= std_logic_vector(r.eq(lane_idx)(eq_monitor_lsb_c+1 downto eq_monitor_lsb_c));

      -- Ports synchronous to a user clock, crossed to it.
      s_tx_sync_in <= r.control(lane_idx)(ctl_tx_inhibit_c) & r.control(lane_idx)(ctl_tx_polarity_c);

      tx_sync: nsl_clocking.interdomain.interdomain_reg
        generic map(
          data_width_c => s_tx_sync_in'length,
          stable_count_c => 2
          )
        port map(
          clock_i => s_tx_interface_clock,
          data_i => s_tx_sync_in,
          data_o => s_tx_sync
          );

      s_tx_polarity <= s_tx_sync(0);
      s_tx_inhibit <= s_tx_sync(1);

      s_rx_sync_in(0) <= r.control(lane_idx)(ctl_rx_polarity_c);

      rx_sync: nsl_clocking.interdomain.interdomain_reg
        generic map(
          data_width_c => s_rx_sync_in'length,
          stable_count_c => 2
          )
        port map(
          clock_i => s_rx_interface_clock,
          data_i => s_rx_sync_in,
          data_o => s_rx_sync
          );

      -- Sideband -----------------------------------------------------

      pipe_sideband: if pipe_c generate
        signal s_stable_request, s_stable_request_sync : std_ulogic_vector(1 downto 0);
      begin
        -- Both directions run on the transmit clock, the one of the
        -- controls.
        s_rx_polarity <= s_rx_sync(0) xor tx_m_i(lane_idx).control(sideband_rx_polarity_c);
        s_tx_elec_idle <= tx_m_i(lane_idx).control(sideband_tx_elec_idle_c);
        s_tx_detect_rx <= tx_m_i(lane_idx).control(sideband_tx_detect_rx_c) and to_logic(lane_c.receiver_detect);
        s_pd <= std_logic_vector(tx_m_i(lane_idx).control(sideband_power_down_lsb_c+1 downto sideband_power_down_lsb_c));
        s_loopback <= std_logic_vector(tx_m_i(lane_idx).control(sideband_loopback_lsb_c+2 downto sideband_loopback_lsb_c))
                      when tx_m_i(lane_idx).control(sideband_loopback_lsb_c+2 downto sideband_loopback_lsb_c) /= "000"
                      else s_loopback_reg;
        s_tx_bypass(byte_count_c-1 downto 0)
          <= std_logic_vector(tx_m_i(lane_idx).control(sideband_tx_bypass_lsb_c+byte_count_c-1 downto sideband_tx_bypass_lsb_c));
        s_tx_bypass(7 downto byte_count_c) <= (others => '0');
        s_tx_postcursor <= std_logic_vector(tx_m_i(lane_idx).control(sideband_tx_postcursor_lsb_c+4 downto sideband_tx_postcursor_lsb_c))
                           when tx_m_i(lane_idx).control(sideband_tx_postcursor_override_c) = '1'
                           else s_tx_postcursor_reg;
        s_rx_buf_reset <= tx_m_i(lane_idx).control(sideband_rx_buf_reset_c);
        s_rx_cdr_hold_req <= tx_m_i(lane_idx).control(sideband_rx_cdr_hold_c);

        -- What the reset sequencer and the DRP master act on.
        s_stable_request <= tx_m_i(lane_idx).control(sideband_rx_termination_off_c)
                            & tx_m_i(lane_idx).control(sideband_rx_reset_c);

        stable_request_sync: nsl_clocking.async.async_sampler
          generic map(
            data_width_c => 2
            )
          port map(
            clock_i => s_stable_clock,
            data_i => s_stable_request,
            data_o => s_stable_request_sync
            );

        s_rx_reset_req <= s_stable_request_sync(0);
        s_lane_term_off(lane_idx) <= s_stable_request_sync(1);

        rx_status: process(s_phy_status, s_rx_status, s_rx_valid, s_rx_buf_status,
                           s_rx_clk_cor_cnt, s_rx_reset_done) is
          variable v : status_t;
        begin
          v := (others => '0');
          v(sideband_phy_status_c) := s_phy_status;
          v(sideband_rx_status_lsb_c+2 downto sideband_rx_status_lsb_c) := std_ulogic_vector(s_rx_status);
          v(sideband_rx_valid_c) := s_rx_valid;
          v(sideband_rx_buf_status_lsb_c+2 downto sideband_rx_buf_status_lsb_c) := std_ulogic_vector(s_rx_buf_status);
          v(sideband_clk_cor_cnt_lsb_c+1 downto sideband_clk_cor_cnt_lsb_c) := std_ulogic_vector(s_rx_clk_cor_cnt);
          v(sideband_rx_reset_done_c) := s_rx_reset_done;
          rx_m_o(lane_idx).status <= v;
        end process;

        -- The squelch, asynchronous.
        rx_m_o(lane_idx).elec_idle <= s_rx_elec_idle;
      end generate;

      no_sideband: if not pipe_c generate
        s_rx_polarity <= s_rx_sync(0);
        s_tx_elec_idle <= '0';
        s_tx_detect_rx <= '0';
        s_pd <= "00";
        s_loopback <= s_loopback_reg;
        s_tx_bypass <= (others => '0');
        s_tx_postcursor <= s_tx_postcursor_reg;
        s_rx_buf_reset <= '0';
        s_rx_cdr_hold_req <= '0';
        s_rx_reset_req <= '0';
        s_lane_term_off(lane_idx) <= '0';
        rx_m_o(lane_idx).status <= (others => '0');
        rx_m_o(lane_idx).elec_idle <= '0';
      end generate;

      -- Status -------------------------------------------------------

      s_report <= std_ulogic_vector(s_rx_monitor)
                  & s_rx_prbs_locked
                  & std_ulogic_vector(s_tx_buf_status)
                  & std_ulogic_vector(s_rx_buf_status)
                  & s_eyescan_error;

      report_sync: nsl_clocking.interdomain.interdomain_reg
        generic map(
          data_width_c => s_report'length
          )
        port map(
          clock_i => s_stable_clock,
          data_i => s_report,
          data_o => s_report_sync
          );

      -- Laid out as the status register: [3] EYESCANDATAERROR,
      -- [6:4] RXBUFSTATUS, [9:8] TXBUFSTATUS, [10] RXPRBSLOCKED, bit 2
      -- being the one of the PLL.
      s_lane_status(lane_idx) <= "00000"
                                 & s_report_sync(6)
                                 & s_report_sync(5 downto 4)
                                 & "0" & s_report_sync(3 downto 1)
                                 & s_report_sync(0) & "0"
                                 & s_rx_done & s_tx_done;
      s_lane_monitor(lane_idx) <= s_report_sync(14 downto 7);

      -- Data path ----------------------------------------------------

      bytes: for i in 0 to byte_count_c-1 generate
        s_tx_data(8*i+7 downto 8*i) <= tx_m_i(lane_idx).data(i);
        rx_m_o(lane_idx).data(i) <= s_rx_data(8*i+7 downto 8*i);

        coded_flags: if coded_c generate
          s_tx_charisk(i) <= tx_m_i(lane_idx).aux(i)(0);
          -- A bypassed byte is a code group whose two upper bits come
          -- in the disparity controls; any other byte has its
          -- disparity forced only when aux bit 1 asks for it.
          s_tx_disp_frc(i) <= tx_m_i(lane_idx).aux(i)(1);
          s_tx_disp_val(i) <= tx_m_i(lane_idx).aux(i)(2)
                              when s_tx_bypass(i) = '1'
                              else tx_m_i(lane_idx).aux(i)(1) and tx_m_i(lane_idx).aux(i)(2);

          rx_m_o(lane_idx).aux(i)(0) <= s_rx_charisk(i);
          rx_m_o(lane_idx).aux(i)(1) <= s_rx_code_err(i);
          rx_m_o(lane_idx).aux(i)(2) <= s_rx_disp_err(i);
          -- The decoder does not tell the running disparity.
          rx_m_o(lane_idx).aux(i)(aux_t'left downto 3) <= (others => '-');
        end generate;

        uncoded_flags: if not coded_c generate
          s_tx_charisk(i) <= '0';
          s_tx_disp_frc(i) <= '0';
          s_tx_disp_val(i) <= '0';
          rx_m_o(lane_idx).aux(i) <= (others => '-');
        end generate;
      end generate;

      unused_bytes: for i in byte_count_c to max_data_byte_count_c-1 generate
        rx_m_o(lane_idx).data(i) <= (others => '-');
        rx_m_o(lane_idx).aux(i) <= (others => '-');
      end generate;

      -- Straight through when the words are as wide as the interface.
      gearbox: lane_gearbox
        generic map(
          data_byte_count_c => byte_count_c,
          interface_width_c => interface_width_c
          )
        port map(
          clock_i => s_tx_clock,
          reset_n_i => s_user_reset_n,

          tx_data_i => s_tx_data,
          tx_charisk_i => s_tx_charisk,
          tx_disp_frc_i => s_tx_disp_frc,
          tx_disp_val_i => s_tx_disp_val,

          rx_data_o => s_rx_data,
          rx_charisk_o => s_rx_charisk,
          rx_disperr_o => s_rx_disp_err,
          rx_codeerr_o => s_rx_code_err,

          gt_tx_data_o => s_if_tx_data,
          gt_tx_charisk_o => s_if_tx_charisk,
          gt_tx_disp_frc_o => s_if_tx_disp_frc,
          gt_tx_disp_val_o => s_if_tx_disp_val,

          gt_rx_data_i => s_if_rx_data,
          gt_rx_charisk_i => s_if_rx_charisk,
          gt_rx_disperr_i => s_if_rx_disp_err,
          gt_rx_codeerr_i => s_if_rx_code_err
          );

      s_gt_tx_data <= (127 downto interface_width_c => '0') & std_logic_vector(s_if_tx_data);
      s_txctrl0 <= (15 downto interface_byte_count_c => '0') & std_logic_vector(s_if_tx_disp_val);
      s_txctrl1 <= (15 downto interface_byte_count_c => '0') & std_logic_vector(s_if_tx_disp_frc);
      s_txctrl2 <= (7 downto interface_byte_count_c => '0') & std_logic_vector(s_if_tx_charisk);

      s_if_rx_data <= std_ulogic_vector(s_gt_rx_data(interface_width_c-1 downto 0));
      s_if_rx_charisk <= std_ulogic_vector(s_rxctrl0(interface_byte_count_c-1 downto 0));
      s_if_rx_disp_err <= std_ulogic_vector(s_rxctrl1(interface_byte_count_c-1 downto 0));
      s_if_rx_code_err <= std_ulogic_vector(s_rxctrl3(interface_byte_count_c-1 downto 0));

      -- The channel takes and gives a word every cycle of its user
      -- clocks, its buffers absorbing the phase differences.
      tx_s_o(lane_idx).ready <= '1';
      tx_s_o(lane_idx).pll_lock <= s_pll_lock(lane_idx);

      rx_m_o(lane_idx).valid <= '1';
      rx_m_o(lane_idx).pma_lock <= s_rx_reset_done;

      -- Alignment ----------------------------------------------------

      supervised: if supervised_c generate
        signal s_align_ready : std_ulogic;
      begin
        aligner: lane_aligner
          generic map(
            bypass_c => lane_c.loopback = LOOPBACK_FAR_END_PMA
            )
          port map(
            clock_i => s_rx_clock,
            reset_n_i => s_user_reset_n,
            valid_i => tx_m_i(lane_idx).valid,
            restart_i => rx_s_i(lane_idx).align_trigger,
            align_en_o => s_align_en,
            ready_o => s_align_ready
            );

        rx_m_o(lane_idx).pcs_aligned <= s_align_ready;
      end generate;

      followed: if coded_c and not supervised_c generate
        s_align_en <= '1';
        rx_m_o(lane_idx).pcs_aligned <= s_rx_byte_aligned;
      end generate;

      -- Raw words have no alignment to find.
      unaligned: if not coded_c generate
        s_align_en <= '0';
        rx_m_o(lane_idx).pcs_aligned <= s_rx_reset_done;
      end generate;

      rx_m_o(lane_idx).clock_corrected <= '1' when local_rx_clock_c and s_rx_clk_cor_cnt /= "00" else '0';

      -- Test pattern -------------------------------------------------
      -- The channel's own generator and checker sit past the PCS, so
      -- selecting a pattern takes over the serialiser whatever the rest
      -- of the data path is configured for.
      --
      -- The checker tells the words it could not predict, and whether
      -- it found the pattern at all. The latter stays until
      -- prbs_error_reset, UG576 table 4-23.

      rx_m_o(lane_idx).prbs_error <= s_rx_prbs_error;
      rx_m_o(lane_idx).prbs_locked <= s_rx_prbs_locked;

      -- Channel ------------------------------------------------------

      gthe4_channel_i: GTHE4_CHANNEL
        generic map(
          ACJTAG_DEBUG_MODE => '0',
          ACJTAG_MODE => '0',
          ACJTAG_RESET => '0',
          ADAPT_CFG0 => "0001000000000000",
          ADAPT_CFG1 => "1100100000000000",
          ADAPT_CFG2 => "0000000000000000",
          ALIGN_COMMA_DOUBLE => "FALSE",
          ALIGN_COMMA_ENABLE => comma_enable_c,
          ALIGN_COMMA_WORD => align_comma_word(sync_c),
          ALIGN_MCOMMA_DET => attr_bool(coded_c),
          ALIGN_MCOMMA_VALUE => "1010000011",
          ALIGN_PCOMMA_DET => attr_bool(coded_c),
          ALIGN_PCOMMA_VALUE => "0101111100",
          A_RXOSCALRESET => '0',
          A_RXPROGDIVRESET => '0',
          A_RXTERMINATION => '1',
          A_TXDIFFCTRL => "01100",
          A_TXPROGDIVRESET => '0',
          CAPBYPASS_FORCE => '0',
          CBCC_DATA_SOURCE_SEL => cbcc_data_source(lane_c),
          CDR_SWAP_MODE_EN => '0',
          CFOK_PWRSVE_EN => '1',
          CHAN_BOND_KEEP_ALIGN => "FALSE",
          CHAN_BOND_MAX_SKEW => 1,
          CHAN_BOND_SEQ_1_1 => "0000000000",
          CHAN_BOND_SEQ_1_2 => "0000000000",
          CHAN_BOND_SEQ_1_3 => "0000000000",
          CHAN_BOND_SEQ_1_4 => "0000000000",
          CHAN_BOND_SEQ_1_ENABLE => "1111",
          CHAN_BOND_SEQ_2_1 => "0000000000",
          CHAN_BOND_SEQ_2_2 => "0000000000",
          CHAN_BOND_SEQ_2_3 => "0000000000",
          CHAN_BOND_SEQ_2_4 => "0000000000",
          CHAN_BOND_SEQ_2_ENABLE => "1111",
          CHAN_BOND_SEQ_2_USE => "FALSE",
          CHAN_BOND_SEQ_LEN => 1,
          CH_HSPMUX => clock_attr_c.ch_hspmux,
          CKCAL1_CFG_0 => "1100000011000000",
          CKCAL1_CFG_1 => "0101000011000000",
          CKCAL1_CFG_2 => "0000000000001010",
          CKCAL1_CFG_3 => "0000000000000000",
          CKCAL2_CFG_0 => "1100000011000000",
          CKCAL2_CFG_1 => "1000000011000000",
          CKCAL2_CFG_2 => "0000000000000000",
          CKCAL2_CFG_3 => "0000000000000000",
          CKCAL2_CFG_4 => "0000000000000000",
          CKCAL_RSVD0 => "0000000010000000",
          CKCAL_RSVD1 => "0000010000000000",
          CLK_CORRECT_USE => attr_bool(local_rx_clock_c),
          CLK_COR_KEEP_IDLE => "FALSE",
          CLK_COR_MAX_LAT => rxbuf_attr_c.cor_max_lat,
          CLK_COR_MIN_LAT => rxbuf_attr_c.cor_min_lat,
          CLK_COR_PRECEDENCE => "TRUE",
          CLK_COR_REPEAT_WAIT => 0,
          CLK_COR_SEQ_1_1 => clk_cor_seq(sync_c, 1, 0),
          CLK_COR_SEQ_1_2 => clk_cor_seq(sync_c, 1, 1),
          CLK_COR_SEQ_1_3 => clk_cor_seq(sync_c, 1, 2),
          CLK_COR_SEQ_1_4 => clk_cor_seq(sync_c, 1, 3),
          CLK_COR_SEQ_1_ENABLE => "1111",
          CLK_COR_SEQ_2_1 => clk_cor_seq(sync_c, 2, 0),
          CLK_COR_SEQ_2_2 => clk_cor_seq(sync_c, 2, 1),
          CLK_COR_SEQ_2_3 => clk_cor_seq(sync_c, 2, 2),
          CLK_COR_SEQ_2_4 => clk_cor_seq(sync_c, 2, 3),
          CLK_COR_SEQ_2_ENABLE => "1111",
          CLK_COR_SEQ_2_USE => attr_bool(clk_cor_seq_2_use(sync_c)),
          CLK_COR_SEQ_LEN => clk_cor_seq_len(lane_c),
          CPLL_CFG0 => cpll_attr_c.cfg0,
          CPLL_CFG1 => cpll_attr_c.cfg1,
          CPLL_CFG2 => cpll_attr_c.cfg2,
          CPLL_CFG3 => "0000000000000000",
          CPLL_FBDIV => cpll_c.N2,
          CPLL_FBDIV_45 => cpll_c.N1,
          CPLL_INIT_CFG0 => "0000001010110010",
          CPLL_LOCK_CFG => "0000000111101000",
          CPLL_REFCLK_DIV => cpll_c.M,
          CTLE3_OCAP_EXT_CTRL => "000",
          CTLE3_OCAP_EXT_EN => '0',
          DDI_CTRL => "00",
          DDI_REALIGN_WAIT => 15,
          DEC_MCOMMA_DETECT => attr_bool(coded_c),
          DEC_PCOMMA_DETECT => attr_bool(coded_c),
          DEC_VALID_COMMA_ONLY => "FALSE",
          DELAY_ELEC => '0',
          DMONITOR_CFG0 => "0000000000",
          DMONITOR_CFG1 => "00000000",
          ES_CLK_PHASE_SEL => '0',
          ES_CONTROL => "000000",
          ES_ERRDET_EN => "FALSE",
          ES_EYE_SCAN_EN => "FALSE",
          ES_HORZ_OFFSET => "000000000000",
          ES_PRESCALE => "00000",
          ES_QUALIFIER0 => "0000000000000000",
          ES_QUALIFIER1 => "0000000000000000",
          ES_QUALIFIER2 => "0000000000000000",
          ES_QUALIFIER3 => "0000000000000000",
          ES_QUALIFIER4 => "0000000000000000",
          ES_QUALIFIER5 => "0000000000000000",
          ES_QUALIFIER6 => "0000000000000000",
          ES_QUALIFIER7 => "0000000000000000",
          ES_QUALIFIER8 => "0000000000000000",
          ES_QUALIFIER9 => "0000000000000000",
          ES_QUAL_MASK0 => "0000000000000000",
          ES_QUAL_MASK1 => "0000000000000000",
          ES_QUAL_MASK2 => "0000000000000000",
          ES_QUAL_MASK3 => "0000000000000000",
          ES_QUAL_MASK4 => "0000000000000000",
          ES_QUAL_MASK5 => "0000000000000000",
          ES_QUAL_MASK6 => "0000000000000000",
          ES_QUAL_MASK7 => "0000000000000000",
          ES_QUAL_MASK8 => "0000000000000000",
          ES_QUAL_MASK9 => "0000000000000000",
          ES_SDATA_MASK0 => "0000000000000000",
          ES_SDATA_MASK1 => "0000000000000000",
          ES_SDATA_MASK2 => "0000000000000000",
          ES_SDATA_MASK3 => "0000000000000000",
          ES_SDATA_MASK4 => "0000000000000000",
          ES_SDATA_MASK5 => "0000000000000000",
          ES_SDATA_MASK6 => "0000000000000000",
          ES_SDATA_MASK7 => "0000000000000000",
          ES_SDATA_MASK8 => "0000000000000000",
          ES_SDATA_MASK9 => "0000000000000000",
          EYE_SCAN_SWAP_EN => '0',
          FTS_DESKEW_SEQ_ENABLE => "1111",
          FTS_LANE_DESKEW_CFG => "1111",
          FTS_LANE_DESKEW_EN => "FALSE",
          GEARBOX_MODE => "00000",
          ISCAN_CK_PH_SEL2 => '0',
          LOCAL_MASTER => '1',
          LPBK_BIAS_CTRL => "100",
          LPBK_EN_RCAL_B => '0',
          LPBK_EXT_RCAL => "1000",
          LPBK_IND_CTRL0 => "000",
          LPBK_IND_CTRL1 => "000",
          LPBK_IND_CTRL2 => "000",
          LPBK_RG_CTRL => "1110",
          OOBDIVCTL => "00",
          OOB_PWRUP => attr_bit(pipe_c),
          PCI3_AUTO_REALIGN => "OVR_1K_BLK",
          PCI3_PIPE_RX_ELECIDLE => '0',
          PCI3_RX_ASYNC_EBUF_BYPASS => "00",
          PCI3_RX_ELECIDLE_EI2_ENABLE => '0',
          PCI3_RX_ELECIDLE_H2L_COUNT => "000000",
          PCI3_RX_ELECIDLE_H2L_DISABLE => "000",
          PCI3_RX_ELECIDLE_HI_COUNT => "000000",
          PCI3_RX_ELECIDLE_LP4_DISABLE => '0',
          PCI3_RX_FIFO_DISABLE => '0',
          PCIE3_CLK_COR_EMPTY_THRSH => "00000",
          PCIE3_CLK_COR_FULL_THRSH => "010000",
          PCIE3_CLK_COR_MAX_LAT => "00100",
          PCIE3_CLK_COR_MIN_LAT => "00000",
          PCIE3_CLK_COR_THRSH_TIMER => "001000",
          PCIE_BUFG_DIV_CTRL => "0001000000000000",
          PCIE_PLL_SEL_MODE_GEN12 => "00",
          PCIE_PLL_SEL_MODE_GEN3 => pcie_pll_sel_c,
          PCIE_PLL_SEL_MODE_GEN4 => "10",
          PCIE_RXPCS_CFG_GEN3 => "0000101010100101",
          PCIE_RXPMA_CFG => "0010100000001010",
          PCIE_TXPCS_CFG_GEN3 => "0010110010100100",
          PCIE_TXPMA_CFG => "0010100000001010",
          -- No PCI Express mode, not even for the receiver detection,
          -- which works without it. With it the decoder gives EDB for
          -- every code group it rejects (PIPE 3.0, 6.14.1) in place of
          -- the ten bits of UG576 p252, and LFPS cannot be told from
          -- noise.
          PCS_PCIE_EN => "FALSE",
          PCS_RSVD0 => "0000000000000000",
          PD_TRANS_TIME_FROM_P2 => "000000111100",
          PD_TRANS_TIME_NONE_P2 => "00011001",
          PD_TRANS_TIME_TO_P2 => "01100100",
          PREIQ_FREQ_BST => clock_attr_c.preiq_freq_bst,
          PROCESS_PAR => "010",
          RATE_SW_USE_DRP => '1',
          RCLK_SIPO_DLY_ENB => '0',
          RCLK_SIPO_INV_EN => '0',
          RESET_POWERSAVE_DISABLE => '0',
          RTX_BUF_CML_CTRL => "010",
          RTX_BUF_TERM_CTRL => "00",
          RXBUFRESET_TIME => "00011",
          RXBUF_ADDR_MODE => rxbuf_attr_c.addr_mode,
          RXBUF_EIDLE_HI_CNT => "1000",
          RXBUF_EIDLE_LO_CNT => "0000",
          RXBUF_EN => "TRUE",
          RXBUF_RESET_ON_CB_CHANGE => "TRUE",
          RXBUF_RESET_ON_COMMAALIGN => "FALSE",
          RXBUF_RESET_ON_EIDLE => "FALSE",
          RXBUF_RESET_ON_RATE_CHANGE => "TRUE",
          RXBUF_THRESH_OVFLW => rxbuf_attr_c.thresh_ovflw,
          RXBUF_THRESH_OVRD => attr_bool(rxbuf_attr_c.thresh_ovrd),
          RXBUF_THRESH_UNDFLW => rxbuf_attr_c.thresh_undflw,
          RXCDRFREQRESET_TIME => "00001",
          RXCDRPHRESET_TIME => "00001",
          RXCDR_CFG0 => "0000000000000011",
          RXCDR_CFG0_GEN3 => "0000000000000011",
          RXCDR_CFG1 => "0000000000000000",
          RXCDR_CFG1_GEN3 => "0000000000000000",
          RXCDR_CFG2 => rxcdr_attr_c.cfg2,
          RXCDR_CFG2_GEN2 => rxcdr_attr_c.cfg2_gen2,
          RXCDR_CFG2_GEN3 => rxcdr_attr_c.cfg2_gen3,
          RXCDR_CFG2_GEN4 => "0000000101100100",
          RXCDR_CFG3 => rxcdr_attr_c.cfg3,
          RXCDR_CFG3_GEN2 => rxcdr_attr_c.cfg3_gen2,
          RXCDR_CFG3_GEN3 => rxcdr_attr_c.cfg3,
          RXCDR_CFG3_GEN4 => "0000000000010010",
          RXCDR_CFG4 => "0101110011110110",
          RXCDR_CFG4_GEN3 => "0101110011110110",
          RXCDR_CFG5 => "1011010001101011",
          RXCDR_CFG5_GEN3 => "0001010001101011",
          RXCDR_FR_RESET_ON_EIDLE => '0',
          RXCDR_HOLD_DURING_EIDLE => '0',
          RXCDR_LOCK_CFG0 => "0010001000000001",
          RXCDR_LOCK_CFG1 => "1001111111111111",
          RXCDR_LOCK_CFG2 => "0111011111000011",
          RXCDR_LOCK_CFG3 => "0000000000000001",
          RXCDR_LOCK_CFG4 => "0000000000000000",
          RXCDR_PH_RESET_ON_EIDLE => '0',
          RXCFOK_CFG0 => "0000000000000000",
          RXCFOK_CFG1 => "1000000000010101",
          RXCFOK_CFG2 => "0000001010101110",
          RXCKCAL1_IQ_LOOP_RST_CFG => "0000000000000100",
          RXCKCAL1_I_LOOP_RST_CFG => "0000000000000100",
          RXCKCAL1_Q_LOOP_RST_CFG => "0000000000000100",
          RXCKCAL2_DX_LOOP_RST_CFG => "0000000000000100",
          RXCKCAL2_D_LOOP_RST_CFG => "0000000000000100",
          RXCKCAL2_S_LOOP_RST_CFG => "0000000000000100",
          RXCKCAL2_X_LOOP_RST_CFG => "0000000000000100",
          RXDFELPMRESET_TIME => "0001111",
          RXDFELPM_KL_CFG0 => "0000000000000000",
          RXDFELPM_KL_CFG1 => "1010000011100010",
          RXDFELPM_KL_CFG2 => "0000000100000000",
          RXDFE_CFG0 => "0000101000000000",
          RXDFE_CFG1 => "0000000000000000",
          RXDFE_GC_CFG0 => "0000000000000000",
          RXDFE_GC_CFG1 => "1000000000000000",
          RXDFE_GC_CFG2 => "1111111111100000",
          RXDFE_H2_CFG0 => "0000000000000000",
          RXDFE_H2_CFG1 => "0000000000000010",
          RXDFE_H3_CFG0 => "0000000000000000",
          RXDFE_H3_CFG1 => "1000000000000010",
          RXDFE_H4_CFG0 => "0000000000000000",
          RXDFE_H4_CFG1 => "1000000000000010",
          RXDFE_H5_CFG0 => "0000000000000000",
          RXDFE_H5_CFG1 => "1000000000000010",
          RXDFE_H6_CFG0 => "0000000000000000",
          RXDFE_H6_CFG1 => "1000000000000010",
          RXDFE_H7_CFG0 => "0000000000000000",
          RXDFE_H7_CFG1 => "1000000000000010",
          RXDFE_H8_CFG0 => "0000000000000000",
          RXDFE_H8_CFG1 => "1000000000000010",
          RXDFE_H9_CFG0 => "0000000000000000",
          RXDFE_H9_CFG1 => "1000000000000010",
          RXDFE_HA_CFG0 => "0000000000000000",
          RXDFE_HA_CFG1 => "1000000000000010",
          RXDFE_HB_CFG0 => "0000000000000000",
          RXDFE_HB_CFG1 => "1000000000000010",
          RXDFE_HC_CFG0 => "0000000000000000",
          RXDFE_HC_CFG1 => "1000000000000010",
          RXDFE_HD_CFG0 => "0000000000000000",
          RXDFE_HD_CFG1 => "1000000000000010",
          RXDFE_HE_CFG0 => "0000000000000000",
          RXDFE_HE_CFG1 => "1000000000000010",
          RXDFE_HF_CFG0 => "0000000000000000",
          RXDFE_HF_CFG1 => "1000000000000010",
          RXDFE_KH_CFG0 => "0000000000000000",
          RXDFE_KH_CFG1 => "1000000000000000",
          RXDFE_KH_CFG2 => "0010011000010011",
          RXDFE_KH_CFG3 => "0100000100011100",
          RXDFE_OS_CFG0 => "0000000000000000",
          RXDFE_OS_CFG1 => "1000000000000010",
          RXDFE_PWR_SAVING => '1',
          RXDFE_UT_CFG0 => "0000000000000000",
          RXDFE_UT_CFG1 => "0000000000000011",
          RXDFE_UT_CFG2 => "0000000000000000",
          RXDFE_VP_CFG0 => "0000000000000000",
          RXDFE_VP_CFG1 => "1000000000110011",
          RXDLY_CFG => "0000000000010000",
          RXDLY_LCFG => "0000000000110000",
          RXELECIDLE_CFG => "SIGCFG_4",
          RXGBOX_FIFO_INIT_RD_ADDR => 4,
          RXGEARBOX_EN => "FALSE",
          RXISCANRESET_TIME => "00001",
          RXLPM_CFG => "0000000000000000",
          RXLPM_GC_CFG => "1000000000000000",
          RXLPM_KH_CFG0 => "0000000000000000",
          RXLPM_KH_CFG1 => "0000000000000010",
          RXLPM_OS_CFG0 => "0000000000000000",
          RXLPM_OS_CFG1 => "1000000000000010",
          RXOOB_CFG => "000000110",
          RXOOB_CLK_CFG => rxoob_clk_cfg(lane_c),
          RXOSCALRESET_TIME => "00011",
          RXOUT_DIV => out_div_c,
          RXPCSRESET_TIME => "00011",
          RXPHBEACON_CFG => "0000000000000000",
          RXPHDLY_CFG => "0010000001110000",
          RXPHSAMP_CFG => "0010000100000000",
          RXPHSLIP_CFG => "1001100100110011",
          RXPH_MONITOR_SEL => "00000",
          RXPI_AUTO_BW_SEL_BYPASS => '0',
          RXPI_CFG0 => clock_attr_c.rxpi_cfg0,
          RXPI_CFG1 => clock_attr_c.rxpi_cfg1,
          RXPI_LPM => '0',
          RXPI_SEL_LC => "00",
          RXPI_STARTCODE => "00",
          RXPI_VREFSEL => '0',
          RXPMACLK_SEL => "DATA",
          RXPMARESET_TIME => "00011",
          RXPRBS_ERR_LOOPBACK => '0',
          RXPRBS_LINKACQ_CNT => 15,
          RXREFCLKDIV2_SEL => '0',
          RXSLIDE_AUTO_WAIT => 7,
          RXSLIDE_MODE => "OFF",
          RXSYNC_MULTILANE => '0',
          RXSYNC_OVRD => '0',
          RXSYNC_SKIP_DA => rxsync_skip_da_c,
          RX_AFE_CM_EN => '0',
          RX_BIAS_CFG0 => "0001010101010100",
          RX_BUFFER_CFG => "000000",
          RX_CAPFF_SARC_ENB => '0',
          RX_CLK25_DIV => clk25_div_c,
          RX_CLKMUX_EN => '1',
          RX_CLK_SLIP_OVRD => "00000",
          RX_CM_BUF_CFG => "1010",
          RX_CM_BUF_PD => '0',
          -- The DRP master changes it for the sideband.
          RX_CM_SEL => 3,
          RX_CM_TRIM => 10,
          RX_CTLE3_LPF => "11111111",
          RX_DATA_WIDTH => rx_data_width_c.internal_width,
          RX_DDI_SEL => "000000",
          RX_DEFER_RESET_BUF_EN => "TRUE",
          RX_DEGEN_CTRL => "011",
          RX_DFELPM_CFG0 => 6,
          RX_DFELPM_CFG1 => '1',
          RX_DFELPM_KLKH_AGC_STUP_EN => '1',
          RX_DFE_AGC_CFG0 => "10",
          RX_DFE_AGC_CFG1 => 4,
          RX_DFE_KL_LPM_KH_CFG0 => 1,
          RX_DFE_KL_LPM_KH_CFG1 => 4,
          RX_DFE_KL_LPM_KL_CFG0 => "01",
          RX_DFE_KL_LPM_KL_CFG1 => 4,
          RX_DFE_LPM_HOLD_DURING_EIDLE => '0',
          RX_DISPERR_SEQ_MATCH => "TRUE",
          RX_DIV2_MODE_B => '0',
          RX_DIVRESET_TIME => "00001",
          RX_EN_CTLE_RCAL_B => '0',
          RX_EN_HI_LR => '1',
          RX_EXT_RL_CTRL => "000000000",
          RX_EYESCAN_VS_CODE => "0000000",
          RX_EYESCAN_VS_NEG_DIR => '0',
          RX_EYESCAN_VS_RANGE => "00",
          RX_EYESCAN_VS_UT_SIGN => '0',
          RX_FABINT_USRCLK_FLOP => '0',
          RX_INT_DATAWIDTH => rx_data_width_c.int_data_width,
          RX_PMA_POWER_SAVE => '0',
          RX_PMA_RSV0 => "0000000000000000",
          RX_PROGDIV_CFG => 0.0,
          RX_PROGDIV_RATE => "0000000000000001",
          RX_RESLOAD_CTRL => "0000",
          RX_RESLOAD_OVRD => '0',
          RX_SAMPLE_PERIOD => "111",
          RX_SIG_VALID_DLY => 11,
          RX_SUM_DFETAPREP_EN => '0',
          RX_SUM_IREF_TUNE => rx_sum_iref_tune(lane_c),
          RX_SUM_RESLOAD_CTRL => "0011",
          RX_SUM_VCMTUNE => rx_sum_vcmtune(lane_c),
          RX_SUM_VCM_OVWR => '0',
          RX_SUM_VREF_TUNE => "100",
          RX_TUNE_AFE_OS => "00",
          RX_VREG_CTRL => "101",
          RX_VREG_PDB => '1',
          RX_WIDEMODE_CDR => rxcdr_attr_c.widemode,
          RX_WIDEMODE_CDR_GEN3 => "00",
          RX_WIDEMODE_CDR_GEN4 => "01",
          RX_XCLK_SEL => "RXDES",
          RX_XMODE_SEL => '0',
          SAMPLE_CLK_PHASE => '0',
          SAS_12G_MODE => '0',
          SATA_BURST_SEQ_LEN => "1111",
          SATA_BURST_VAL => "100",
          SATA_CPLL_CFG => "VCO_3000MHZ",
          SATA_EIDLE_VAL => "100",
          SHOW_REALIGN_COMMA => "TRUE",
          SIM_DEVICE => "ULTRASCALE_PLUS",
          SIM_MODE => "FAST",
          SIM_RECEIVER_DETECT_PASS => "TRUE",
          SIM_RESET_SPEEDUP => "TRUE",
          SIM_TX_EIDLE_DRIVE_LEVEL => "Z",
          SRSTMODE => '0',
          TAPDLY_SET_TX => "00",
          TEMPERATURE_PAR => "0010",
          TERM_RCAL_CFG => "100001000010001",
          TERM_RCAL_OVRD => "000",
          TRANS_TIME_RATE => "00001110",
          TST_RSV0 => "00000000",
          TST_RSV1 => "00000000",
          TXBUF_EN => "TRUE",
          TXBUF_RESET_ON_RATE_CHANGE => "TRUE",
          TXDLY_CFG => "1000000000010000",
          TXDLY_LCFG => "0000000000110000",
          TXDRVBIAS_N => "1010",
          TXFIFO_ADDR_CFG => "LOW",
          TXGBOX_FIFO_INIT_RD_ADDR => 4,
          TXGEARBOX_EN => "FALSE",
          TXOUT_DIV => out_div_c,
          TXPCSRESET_TIME => "00011",
          TXPHDLY_CFG0 => "0110000001110000",
          TXPHDLY_CFG1 => "0000000000001111",
          TXPH_CFG => txph_cfg(out_div_c, data_width_c),
          TXPH_CFG2 => "0000000000000000",
          TXPH_MONITOR_SEL => "00000",
          TXPI_CFG => clock_attr_c.txpi_cfg,
          TXPI_CFG0 => "00",
          TXPI_CFG1 => "00",
          TXPI_CFG2 => "00",
          TXPI_CFG3 => clock_attr_c.txpi_cfg3,
          TXPI_CFG4 => clock_attr_c.txpi_cfg4,
          TXPI_CFG5 => "000",
          TXPI_GRAY_SEL => '0',
          TXPI_INVSTROBE_SEL => '0',
          TXPI_LPM => '0',
          TXPI_PPM => '0',
          TXPI_PPMCLK_SEL => "TXUSRCLK2",
          TXPI_PPM_CFG => "00000000",
          TXPI_SYNFREQ_PPM => "001",
          TXPI_VREFSEL => '0',
          TXPMARESET_TIME => "00011",
          TXREFCLKDIV2_SEL => '0',
          TXSYNC_MULTILANE => '0',
          TXSYNC_OVRD => '0',
          TXSYNC_SKIP_DA => '0',
          TX_CLK25_DIV => clk25_div_c,
          TX_CLKMUX_EN => '1',
          TX_DATA_WIDTH => data_width_c.internal_width,
          TX_DCC_LOOP_RST_CFG => "0000000000000100",
          TX_DEEMPH0 => "000000",
          TX_DEEMPH1 => "000000",
          TX_DEEMPH2 => "000000",
          TX_DEEMPH3 => "000000",
          TX_DIVRESET_TIME => "00001",
          TX_DRIVE_MODE => "DIRECT",
          TX_DRVMUX_CTRL => 2,
          TX_EIDLE_ASSERT_DELAY => "100",
          TX_EIDLE_DEASSERT_DELAY => "011",
          TX_FABINT_USRCLK_FLOP => '0',
          TX_FIFO_BYP_EN => '0',
          TX_IDLE_DATA_ZERO => '0',
          TX_INT_DATAWIDTH => data_width_c.int_data_width,
          TX_LOOPBACK_DRIVE_HIZ => "FALSE",
          TX_MAINCURSOR_SEL => '0',
          TX_MARGIN_FULL_0 => "1011111",
          TX_MARGIN_FULL_1 => "1011110",
          TX_MARGIN_FULL_2 => "1011100",
          TX_MARGIN_FULL_3 => "1011010",
          TX_MARGIN_FULL_4 => "1011000",
          TX_MARGIN_LOW_0 => "1000110",
          TX_MARGIN_LOW_1 => "1000101",
          TX_MARGIN_LOW_2 => "1000011",
          TX_MARGIN_LOW_3 => "1000010",
          TX_MARGIN_LOW_4 => "1000000",
          TX_PHICAL_CFG0 => "0000000000000000",
          TX_PHICAL_CFG1 => "0111111000000000",
          TX_PHICAL_CFG2 => "0000001000000001",
          TX_PI_BIASSET => clock_attr_c.tx_pi_biasset,
          TX_PI_IBIAS_MID => "00",
          TX_PMADATA_OPT => '0',
          TX_PMA_POWER_SAVE => '0',
          TX_PMA_RSV0 => "0000000000001000",
          TX_PREDRV_CTRL => 2,
          TX_PROGCLK_SEL => "PREPI",
          TX_PROGDIV_CFG => prog_div_assign(out_div_c, data_width_c, out_clock_multiple_c),
          TX_PROGDIV_RATE => "0000000000000001",
          TX_QPI_STATUS_EN => '0',
          TX_RXDETECT_CFG => "00000000110010",
          TX_RXDETECT_REF => 4,
          TX_SAMPLE_PERIOD => "111",
          TX_SARC_LPBK_ENB => '0',
          TX_SW_MEAS => "00",
          TX_VREG_CTRL => "000",
          TX_VREG_PDB => '0',
          TX_VREG_VREFSEL => "00",
          TX_XCLK_SEL => "TXOUT",
          USB_BOTH_BURST_IDLE => '0',
          USB_BURSTMAX_U3WAKE => "1111111",
          USB_BURSTMIN_U3WAKE => "1100011",
          USB_CLK_COR_EQ_EN => '0',
          USB_EXT_CNTL => '1',
          USB_IDLEMAX_POLLING => "1010111011",
          USB_IDLEMIN_POLLING => "0100101011",
          USB_LFPSPING_BURST => "000000101",
          USB_LFPSPOLLING_BURST => "000110001",
          USB_LFPSPOLLING_IDLE_MS => "000000100",
          USB_LFPSU1EXIT_BURST => "000011101",
          USB_LFPSU2LPEXIT_BURST_MS => "001100011",
          USB_LFPSU3WAKE_BURST_MS => "111110011",
          USB_LFPS_TPERIOD => "0011",
          USB_LFPS_TPERIOD_ACCURATE => '1',
          USB_MODE => '0',
          USB_PCIE_ERR_REP_DIS => '0',
          USB_PING_SATA_MAX_INIT => 21,
          USB_PING_SATA_MIN_INIT => 12,
          USB_POLL_SATA_MAX_BURST => 8,
          USB_POLL_SATA_MIN_BURST => 4,
          USB_RAW_ELEC => '0',
          USB_RXIDLE_P0_CTRL => '1',
          USB_TXIDLE_TUNE_ENABLE => '1',
          USB_U1_SATA_MAX_WAKE => 7,
          USB_U1_SATA_MIN_WAKE => 4,
          USB_U2_SAS_MAX_COM => 64,
          USB_U2_SAS_MIN_COM => 36,
          USE_PCS_CLK_PHASE_SEL => '0',
          Y_ALL_MODE => '0'
          )
        port map(
          CDRSTEPDIR => '0',
          CDRSTEPSQ => '0',
          CDRSTEPSX => '0',
          CFGRESET => '0',
          CLKRSVD0 => '0',
          CLKRSVD1 => '0',
          CPLLFREQLOCK => '0',
          -- For CPLLREFCLKLOST only.
          CPLLLOCKDETCLK => s_stable_clock,
          CPLLLOCKEN => cpll_used_c,
          CPLLPD => s_pll_reset(lane_idx),
          CPLLREFCLKSEL => pll_refclk_sel_c,
          CPLLRESET => cpll_unused_c,
          DMONFIFORESET => '0',
          DMONITORCLK => '0',
          DRPADDR => s_drp_addr,
          DRPCLK => s_stable_clock,
          DRPDI => s_drp_di,
          DRPEN => s_drp_en(lane_idx),
          DRPRST => s_drp_reset(lane_idx),
          DRPWE => s_drp_we,
          EYESCANRESET => s_eyescan_reset,
          EYESCANTRIGGER => '0',
          FREQOS => '0',
          GTGREFCLK => '0',
          GTHRXN => lane_rx_i(lane_idx).n,
          GTHRXP => lane_rx_i(lane_idx).p,
          GTNORTHREFCLK0 => s_lane_refclk_vec(clock_id("gtnorthrefclk0")),
          GTNORTHREFCLK1 => s_lane_refclk_vec(clock_id("gtnorthrefclk1")),
          GTREFCLK0 => s_lane_refclk_vec(clock_id("gtrefclk0")),
          GTREFCLK1 => s_lane_refclk_vec(clock_id("gtrefclk1")),
          GTRSVD => (others => '0'),
          GTRXRESET => s_gtrxreset_out,
          GTRXRESETSEL => '0',
          GTSOUTHREFCLK0 => s_lane_refclk_vec(clock_id("gtsouthrefclk0")),
          GTSOUTHREFCLK1 => s_lane_refclk_vec(clock_id("gtsouthrefclk1")),
          GTTXRESET => s_gttxreset,
          GTTXRESETSEL => '0',
          INCPCTRL => '0',
          LOOPBACK => s_loopback,
          PCIEEQRXEQADAPTDONE => '0',
          PCIERSTIDLE => '0',
          PCIERSTTXSYNCSTART => '0',
          PCIEUSERRATEDONE => '0',
          PCSRSVDIN => (others => '0'),
          QPLL0CLK => s_qpll_clock,
          QPLL0FREQLOCK => '0',
          QPLL0REFCLK => s_qpll_refclock,
          QPLL1CLK => '0',
          QPLL1FREQLOCK => '0',
          QPLL1REFCLK => '0',
          RESETOVRD => '0',
          RX8B10BEN => coded_l_c,
          RXAFECFOKEN => '1',
          RXBUFRESET => s_rx_buf_reset,
          RXCDRFREQRESET => '0',
          RXCDRHOLD => s_rx_cdr_hold,
          RXCDROVRDEN => '0',
          RXCDRRESET => '0',
          RXCHBONDEN => '0',
          RXCHBONDI => (others => '0'),
          RXCHBONDLEVEL => (others => '0'),
          RXCHBONDMASTER => '0',
          RXCHBONDSLAVE => '0',
          RXCKCALRESET => '0',
          RXCKCALSTART => (others => '0'),
          RXCOMMADETEN => coded_l_c,
          RXDFEAGCCTRL => "01",
          RXDFEAGCHOLD => s_rx_eq(eq_dfe_agc_hold_c),
          RXDFEAGCOVRDEN => s_rx_eq(eq_dfe_agc_ovrden_c),
          RXDFECFOKFCNUM => "1101",
          RXDFECFOKFEN => '0',
          RXDFECFOKFPULSE => '0',
          RXDFECFOKHOLD => '0',
          RXDFECFOKOVREN => '0',
          RXDFEKHHOLD => s_rx_eq(eq_dfe_kh_hold_c),
          RXDFEKHOVRDEN => s_rx_eq(eq_dfe_kh_ovrden_c),
          RXDFELFHOLD => s_rx_eq(eq_dfe_lf_hold_c),
          RXDFELFOVRDEN => s_rx_eq(eq_dfe_lf_ovrden_c),
          RXDFELPMRESET => s_rx_dfelpm_reset,
          RXDFETAP10HOLD => s_rx_eq(eq_dfe_tap_hold_c),
          RXDFETAP10OVRDEN => s_rx_eq(eq_dfe_tap_ovrden_c),
          RXDFETAP11HOLD => s_rx_eq(eq_dfe_tap_hold_c),
          RXDFETAP11OVRDEN => s_rx_eq(eq_dfe_tap_ovrden_c),
          RXDFETAP12HOLD => s_rx_eq(eq_dfe_tap_hold_c),
          RXDFETAP12OVRDEN => s_rx_eq(eq_dfe_tap_ovrden_c),
          RXDFETAP13HOLD => s_rx_eq(eq_dfe_tap_hold_c),
          RXDFETAP13OVRDEN => s_rx_eq(eq_dfe_tap_ovrden_c),
          RXDFETAP14HOLD => s_rx_eq(eq_dfe_tap_hold_c),
          RXDFETAP14OVRDEN => s_rx_eq(eq_dfe_tap_ovrden_c),
          RXDFETAP15HOLD => s_rx_eq(eq_dfe_tap_hold_c),
          RXDFETAP15OVRDEN => s_rx_eq(eq_dfe_tap_ovrden_c),
          RXDFETAP2HOLD => s_rx_eq(eq_dfe_tap_hold_c),
          RXDFETAP2OVRDEN => s_rx_eq(eq_dfe_tap_ovrden_c),
          RXDFETAP3HOLD => s_rx_eq(eq_dfe_tap_hold_c),
          RXDFETAP3OVRDEN => s_rx_eq(eq_dfe_tap_ovrden_c),
          RXDFETAP4HOLD => s_rx_eq(eq_dfe_tap_hold_c),
          RXDFETAP4OVRDEN => s_rx_eq(eq_dfe_tap_ovrden_c),
          RXDFETAP5HOLD => s_rx_eq(eq_dfe_tap_hold_c),
          RXDFETAP5OVRDEN => s_rx_eq(eq_dfe_tap_ovrden_c),
          RXDFETAP6HOLD => s_rx_eq(eq_dfe_tap_hold_c),
          RXDFETAP6OVRDEN => s_rx_eq(eq_dfe_tap_ovrden_c),
          RXDFETAP7HOLD => s_rx_eq(eq_dfe_tap_hold_c),
          RXDFETAP7OVRDEN => s_rx_eq(eq_dfe_tap_ovrden_c),
          RXDFETAP8HOLD => s_rx_eq(eq_dfe_tap_hold_c),
          RXDFETAP8OVRDEN => s_rx_eq(eq_dfe_tap_ovrden_c),
          RXDFETAP9HOLD => s_rx_eq(eq_dfe_tap_hold_c),
          RXDFETAP9OVRDEN => s_rx_eq(eq_dfe_tap_ovrden_c),
          RXDFEUTHOLD => s_rx_eq(eq_dfe_ut_hold_c),
          RXDFEUTOVRDEN => s_rx_eq(eq_dfe_ut_ovrden_c),
          RXDFEVPHOLD => s_rx_eq(eq_dfe_vp_hold_c),
          RXDFEVPOVRDEN => s_rx_eq(eq_dfe_vp_ovrden_c),
          RXDFEXYDEN => '1',
          RXDLYBYPASS => '1',
          RXDLYEN => '0',
          RXDLYOVRDEN => '0',
          RXDLYSRESET => '0',
          RXELECIDLEMODE => rxelecidlemode_c,
          RXEQTRAINING => '0',
          RXGEARBOXSLIP => '0',
          RXLATCLK => '0',
          RXLPMEN => s_rx_lpm_en,
          RXLPMGCHOLD => s_rx_eq(eq_lpm_gc_hold_c),
          RXLPMGCOVRDEN => s_rx_eq(eq_lpm_gc_ovrden_c),
          RXLPMHFHOLD => s_rx_eq(eq_lpm_hf_hold_c),
          RXLPMHFOVRDEN => s_rx_eq(eq_lpm_hf_ovrden_c),
          RXLPMLFHOLD => s_rx_eq(eq_lpm_lf_hold_c),
          RXLPMLFKLOVRDEN => s_rx_eq(eq_lpm_lf_ovrden_c),
          RXLPMOSHOLD => s_rx_eq(eq_lpm_os_hold_c),
          RXLPMOSOVRDEN => s_rx_eq(eq_lpm_os_ovrden_c),
          RXMCOMMAALIGNEN => s_align_en,
          RXMONITORSEL => s_rx_monitor_sel,
          RXOOBRESET => '0',
          RXOSCALRESET => '0',
          RXOSHOLD => s_rx_eq(eq_os_hold_c),
          RXOSOVRDEN => s_rx_eq(eq_os_ovrden_c),
          -- RXOUTCLKPMA, the recovered clock at the interface rate.
          RXOUTCLKSEL => "010",
          RXPCOMMAALIGNEN => s_align_en,
          RXPCSRESET => '0',
          RXPD => s_rx_pd,
          RXPHALIGN => '0',
          RXPHALIGNEN => '0',
          RXPHDLYPD => '1',
          RXPHDLYRESET => '0',
          RXPHOVRDEN => '0',
          RXPLLCLKSEL => pll_clk_sel_c,
          RXPMARESET => '0',
          RXPOLARITY => s_rx_polarity,
          RXPRBSCNTRESET => rx_s_i(lane_idx).prbs_error_reset,
          RXPRBSSEL => prbs_configure(rx_s_i(lane_idx).prbs_select),
          RXPROGDIVRESET => '0',
          RXQPIEN => '0',
          RXRATE => s_rx_rate,
          -- RXRATE is asynchronous while the receiver powers up.
          RXRATEMODE => s_powering_up,
          RXSLIDE => '0',
          RXSLIPOUTCLK => '0',
          RXSLIPPMA => '0',
          RXSYNCALLIN => '0',
          RXSYNCIN => '0',
          RXSYNCMODE => '0',
          RXSYSCLKSEL => sys_clk_sel_c,
          RXTERMINATION => '0',
          RXUSERRDY => s_rx_user_ready,
          RXUSRCLK => s_rx_path_clock,
          RXUSRCLK2 => s_rx_interface_clock,
          SIGVALIDCLK => s_sigvalid_clock,
          TSTIN => (others => '0'),
          TX8B10BBYPASS => s_tx_bypass,
          TX8B10BEN => coded_l_c,
          TXCOMINIT => '0',
          TXCOMSAS => '0',
          TXCOMWAKE => '0',
          TXCTRL0 => s_txctrl0,
          TXCTRL1 => s_txctrl1,
          TXCTRL2 => s_txctrl2,
          TXDATA => s_gt_tx_data,
          TXDATAEXTENDRSVD => (others => '0'),
          TXDCCFORCESTART => '0',
          TXDCCRESET => '0',
          TXDEEMPH => (others => '0'),
          TXDETECTRX => s_tx_detect_rx,
          TXDIFFCTRL => s_tx_diff_ctrl,
          TXDLYBYPASS => '1',
          TXDLYEN => '0',
          TXDLYHOLD => '0',
          TXDLYOVRDEN => '0',
          TXDLYSRESET => '0',
          TXDLYUPDOWN => '0',
          TXELECIDLE => s_tx_elec_idle,
          TXHEADER => (others => '0'),
          TXINHIBIT => s_tx_inhibit,
          TXLATCLK => '0',
          TXLFPSTRESET => '0',
          TXLFPSU2LPEXIT => '0',
          TXLFPSU3WAKE => '0',
          TXMAINCURSOR => (others => '0'),
          TXMARGIN => (others => '0'),
          TXMUXDCDEXHOLD => '0',
          TXMUXDCDORWREN => '0',
          TXONESZEROS => '0',
          -- The programmable divider.
          TXOUTCLKSEL => "101",
          TXPCSRESET => '0',
          TXPD => s_pd,
          TXPDELECIDLEMODE => '0',
          TXPHALIGN => '0',
          TXPHALIGNEN => '0',
          TXPHDLYPD => '1',
          TXPHDLYRESET => '0',
          TXPHDLYTSTCLK => '0',
          TXPHINIT => '0',
          TXPHOVRDEN => '0',
          TXPIPPMEN => '0',
          TXPIPPMOVRDEN => '0',
          TXPIPPMPD => '0',
          TXPIPPMSEL => '0',
          TXPIPPMSTEPSIZE => (others => '0'),
          TXPISOPD => '0',
          TXPLLCLKSEL => pll_clk_sel_c,
          TXPMARESET => '0',
          TXPOLARITY => s_tx_polarity,
          TXPOSTCURSOR => s_tx_postcursor,
          TXPRBSFORCEERR => tx_m_i(lane_idx).prbs_force_error,
          TXPRBSSEL => prbs_configure(tx_m_i(lane_idx).prbs_select),
          TXPRECURSOR => s_tx_precursor,
          TXPROGDIVRESET => s_tx_progdiv_reset,
          TXQPIBIASEN => '0',
          TXQPIWEAKPUP => '0',
          TXRATE => (others => '0'),
          TXRATEMODE => '0',
          TXSEQUENCE => (others => '0'),
          TXSWING => '0',
          TXSYNCALLIN => '0',
          TXSYNCIN => '0',
          TXSYNCMODE => '0',
          TXSYSCLKSEL => sys_clk_sel_c,
          TXUSERRDY => s_tx_user_ready,
          TXUSRCLK => s_tx_interface_clock,
          TXUSRCLK2 => s_tx_interface_clock,
          BUFGTCE => open,
          BUFGTCEMASK => open,
          BUFGTDIV => open,
          BUFGTRESET => open,
          BUFGTRSTMASK => open,
          CPLLFBCLKLOST => open,
          CPLLLOCK => s_cpll_lock,
          CPLLREFCLKLOST => s_cpll_refclk_lost,
          DMONITOROUT => open,
          DMONITOROUTCLK => open,
          DRPDO => s_lane_drp_do(lane_idx),
          DRPRDY => s_lane_drp_rdy(lane_idx),
          EYESCANDATAERROR => s_eyescan_error,
          GTHTXN => lane_tx_o(lane_idx).n,
          GTHTXP => lane_tx_o(lane_idx).p,
          GTPOWERGOOD => s_power_good_raw,
          GTREFCLKMONITOR => open,
          PCIERATEGEN3 => open,
          PCIERATEIDLE => open,
          PCIERATEQPLLPD => open,
          PCIERATEQPLLRESET => open,
          PCIESYNCTXSYNCDONE => open,
          PCIEUSERGEN3RDY => open,
          PCIEUSERPHYSTATUSRST => open,
          PCIEUSERRATESTART => open,
          PCSRSVDOUT => open,
          PHYSTATUS => s_phy_status,
          PINRSRVDAS => open,
          POWERPRESENT => open,
          RESETEXCEPTION => open,
          RXBUFSTATUS => s_rx_buf_status,
          RXBYTEISALIGNED => s_rx_byte_aligned,
          RXBYTEREALIGN => open,
          RXCDRLOCK => open,
          RXCDRPHDONE => open,
          RXCHANBONDSEQ => open,
          RXCHANISALIGNED => open,
          RXCHANREALIGN => open,
          RXCHBONDO => open,
          RXCKCALDONE => open,
          RXCLKCORCNT => s_rx_clk_cor_cnt,
          RXCOMINITDET => open,
          RXCOMMADET => open,
          RXCOMSASDET => open,
          RXCOMWAKEDET => open,
          RXCTRL0 => s_rxctrl0,
          RXCTRL1 => s_rxctrl1,
          RXCTRL2 => open,
          RXCTRL3 => s_rxctrl3,
          RXDATA => s_gt_rx_data,
          RXDATAEXTENDRSVD => open,
          RXDATAVALID => open,
          RXDLYSRESETDONE => open,
          RXELECIDLE => s_rx_elec_idle,
          RXHEADER => open,
          RXHEADERVALID => open,
          RXLFPSTRESETDET => open,
          RXLFPSU2LPEXITDET => open,
          RXLFPSU3WAKEDET => open,
          RXMONITOROUT => s_rx_monitor,
          RXOSINTDONE => open,
          RXOSINTSTARTED => open,
          RXOSINTSTROBEDONE => open,
          RXOSINTSTROBESTARTED => open,
          RXOUTCLK => s_rx_out_clock,
          RXOUTCLKFABRIC => open,
          RXOUTCLKPCS => open,
          RXPHALIGNDONE => open,
          RXPHALIGNERR => open,
          RXPMARESETDONE => s_rx_pma_reset_done,
          RXPRBSERR => s_rx_prbs_error,
          RXPRBSLOCKED => s_rx_prbs_locked,
          RXPRGDIVRESETDONE => open,
          RXQPISENN => open,
          RXQPISENP => open,
          RXRATEDONE => open,
          RXRECCLKOUT => open,
          RXRESETDONE => s_rx_reset_done,
          RXSLIDERDY => open,
          RXSLIPDONE => open,
          RXSLIPOUTCLKRDY => open,
          RXSLIPPMARDY => open,
          RXSTARTOFSEQ => open,
          RXSTATUS => s_rx_status,
          RXSYNCDONE => open,
          RXSYNCOUT => open,
          RXVALID => s_rx_valid,
          TXBUFSTATUS => s_tx_buf_status,
          TXCOMFINISH => open,
          TXDCCDONE => open,
          TXDLYSRESETDONE => open,
          TXOUTCLK => s_tx_out_clock,
          TXOUTCLKFABRIC => open,
          TXOUTCLKPCS => open,
          TXPHALIGNDONE => open,
          TXPHINITDONE => open,
          TXPMARESETDONE => s_tx_pma_reset_done,
          TXPRGDIVRESETDONE => s_tx_progdiv_done,
          TXQPISENN => open,
          TXQPISENP => open,
          TXRATEDONE => open,
          TXRESETDONE => s_tx_reset_done,
          TXSYNCDONE => open,
          TXSYNCOUT => open
          );

    end generate;

  end generate;

end architecture;
