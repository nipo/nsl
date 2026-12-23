library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_transceiver, nsl_io, nsl_amba, nsl_data, nsl_math, nsl_clocking, nsl_synthesis;
use nsl_data.bytestream.all;
use nsl_math.int_ext.all;
use nsl_transceiver.target.all;
use nsl_transceiver.lane.all;
use nsl_transceiver.transceiver_utils.all;
use nsl_transceiver.transceiver_config_gtxe2.all;

library unisim;
use unisim.vcomponents.all;

-- Transceiver cluster on a 7 series GTX quad: one GTXE2_COMMON, its
-- quad PLL driving the lanes, and one GTXE2_CHANNEL per lane.
--
-- The lanes run at one line rate, from the quad PLL with an output
-- divider of 1 or 2, and carry, data_byte_count 4:
--
-- - a test pattern (ENCODING_PRBS), from the generator and checker of
--   the channel;
-- - raw 32-bit words (ENCODING_RAW);
-- - 8b/10b words (ENCODING_8B10B), through the codec of the channel,
--   aligned on one comma byte (K28.1, K28.5 or K28.7, which share the
--   seven comma bits the channel looks for), with the K, invalid code
--   group and disparity error bits of lane.aux_t. The decoder does not
--   tell the running disparity (RX aux bit 3). The channel takes a
--   word every cycle, so there is no idle pattern to configure.
--
-- The transceiver attributes are those the vendor configures for such
-- rates; see transceiver_config_gtxe2. An 8b/10b lane gets the
-- receiver CDR setting for a far end with spread-spectrum clocking.
--
-- Each lane presents two clocks: its transmit clock, from its own
-- TXOUTCLK, and its receive clock.
--
-- - A lane without a clock-correction sequence receives on the clock
--   recovered from the line, through its own RXOUTCLK. It needs no
--   relation between the far end's reference and the local one, at
--   the cost of a second global clock buffer.
-- - An 8b/10b lane with a clock-correction sequence (sync_t, 1, 2 or
--   4 bytes) receives on its transmit clock, which it also presents as
--   its receive clock: the elastic buffer adds and removes the
--   sequence to absorb the difference, as protocols with an
--   independent clock on each end (USB, PCI Express, SATA) expect.
--   Its receiver is reset whenever its transmitter is.
--
-- An 8b/10b lane with pipe_sideband also takes the controls of
-- transceiver_sideband in tx_m_i.control, synchronous to the transmit
-- clock, where all zero is a plain link, and reports in
-- rx_m_o.status, synchronous to the receive clock. The reset of the
-- receiver goes to its reset sequence; the termination and the clock
-- recovery hold of the receiver are not there, those bits are
-- ignored.
--
-- With receiver_detect, TXDETECTRX follows the sideband: in P1, the
-- channel looks for a receiver at the far end and answers in RXSTATUS
-- on a PHYSTATUS pulse, 011 present, 000 absent (UG476 p163 to 165).
-- The PCI Express mode of the channel (PCS_PCIE_EN) stays off, as it
-- would also change the decoder and the use of TXCHARDISPMODE. Other
-- lanes keep TXDETECTRX low.
--
-- The out of band detector of such a lane is on, and
-- rx_m_o.elec_idle is the squelch of the channel (RXELECIDLE),
-- asynchronous. The detector runs on the stable clock divided to
-- 6.67 MHz at most, which the LFPS of USB 3.0 needs (see
-- pcs_rsvd_attr).
--
-- On any 8b/10b lane rx_m_o.pcs_aligned is RXBYTEISALIGNED, and
-- rx_m_o.clock_corrected tells RXCLKCORCNT is not 00.
--
-- Every lane reports in tx_s_o.status, synchronous to its transmit
-- clock: [0] transmitter out of reset, [1] receiver out of reset.
--
-- The configuration bus reaches the dynamic reconfiguration port of
-- every channel and of the common block, and registers driving the
-- ports of the channels a link has to be explored with at run time.
-- Byte addresses, 32-bit registers:
--
--   lane n DRP     n * 0x800 + 4 * address (9-bit DRP address)
--   common DRP     0x2000 + 4 * address (8-bit DRP address)
--   lane n ports   0x8000 + n * 0x40:
--     +0x0 control, read/write:
--       [0] hold the transmitter in reset; [1] the receiver
--       [2] invert the transmitted data; [3] the received data
--       [6:4] LOOPBACK, UG476 table 2-37
--       [8] RXLPMEN, low power mode equalizer instead of the DFE
--       [9] RXCDRHOLD; [10] EYESCANRESET; [11] TXINHIBIT
--       [12] RXDFELPMRESET
--     +0x4 transmitter driver, read/write: [3:0] TXDIFFCTRL,
--       [12:8] TXPRECURSOR, [20:16] TXPOSTCURSOR
--     +0x8 receiver equalizer, read/write, the overrides and holds of
--       the adaptation loops: [0] RXLPMHFOVRDEN, [1] RXLPMHFHOLD,
--       [2] RXLPMLFKLOVRDEN, [3] RXLPMLFHOLD, [4] RXDFEAGCOVRDEN,
--       [5] RXDFEAGCHOLD, [6] RXDFELFOVRDEN, [7] RXDFELFHOLD,
--       [8] RXDFEUTOVRDEN, [9] RXDFEUTHOLD, [10] RXDFEVPOVRDEN,
--       [11] RXDFEVPHOLD, [12] RXDFETAP2..5OVRDEN, [13] RXDFETAP2..5HOLD,
--       [14] RXOSOVRDEN, [15] RXOSHOLD, [17:16] RXMONITORSEL
--     +0xc status, read only:
--       [0] transmitter out of reset; [1] receiver out of reset
--       [2] quad PLL locked; [3] EYESCANDATAERROR
--       [6:4] RXBUFSTATUS; [9:8] TXBUFSTATUS; [22:16] RXMONITOROUT
--   common         0x8100:
--     +0x0 information, read only: [15:0] line rate in Mb/s,
--       [19:16] lane count, [23:20] output divider
--     +0x4 information, read only: [15:0] quad PLL reference clock in
--       MHz, [31:16] configuration bus clock in MHz
--     +0xc status, read only: [0] quad PLL locked, [1] its reference
--       clock lost, [2] its reset sequence done
--
-- A DRP access holds the bus until the port answers; one the port
-- does not answer within 1024 cycles completes, a read with an error.
-- Accesses elsewhere complete at once; a read of an address that maps
-- nothing answers with an error, a write there is ignored.
--
-- The control registers reset to the polarity and loopback of the
-- lane configuration, the driver to the swing and post-cursor
-- emphasis the closest to the analog_t of the lane, or to the vendor
-- defaults where it asks for 0 (TXDIFFCTRL 0b1000, no pre- or
-- post-cursor). The receiver starts with its DFE adapting, or with
-- the low power mode equalizer on an 8b/10b lane, as UG476 advises
-- for 8b/10b links (p206). Lanes are held in reset while pma_reset_n_i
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

architecture gtxe2 of transceiver_cluster is

  -- Line rate of the enabled lanes, which all run from the quad PLL.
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

  -- The channel aligns on the seven comma bits these share.
  function is_comma(b : byte) return boolean is
  begin
    return b = x"3c" or b = x"bc" or b = x"fc";
  end function;

  function lane_supported(lane : nsl_transceiver.lane.config_t) return boolean is
  begin
    if lane.data_byte_count /= 4 then
      return false;
    end if;

    -- The sideband goes with the 8b/10b codec, and the receiver
    -- detection with the sideband, which starts it.
    if (lane.pipe_sideband and lane.encoding /= ENCODING_8B10B)
      or (lane.receiver_detect and not lane.pipe_sideband) then
      return false;
    end if;

    case lane.encoding is
      when ENCODING_RAW | ENCODING_PRBS =>
        return true;

      when ENCODING_8B10B =>
        return lane.sync.comma_byte_count = 1
          and lane.sync.comma_k(0) = '1'
          and is_comma(lane.sync.comma_value(0))
          and not lane.sync.comma_negated
          and (lane.sync.clock_correction_byte_count = 0
               or lane.sync.clock_correction_byte_count = 1
               or lane.sync.clock_correction_byte_count = 2
               or lane.sync.clock_correction_byte_count = 4)
          and lane.sync.idle_byte_count = 0;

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

  -- An 8b/10b lane with a clock-correction sequence receives on its
  -- transmit clock.
  function local_rx_clock(lane : nsl_transceiver.lane.config_t) return boolean is
  begin
    return lane.encoding = ENCODING_8B10B
      and lane.sync.clock_correction_byte_count /= 0;
  end function;

  -- 8b/10b needs the 40-bit interface, UG476 table 3-3.
  function data_width(lane : nsl_transceiver.lane.config_t) return natural is
  begin
    if lane.encoding = ENCODING_8B10B then
      return 40;
    end if;
    return 32;
  end function;

  -- The elastic buffer corrects the clock in its full address mode
  -- only, UG476 table 4-41.
  function rxbuf_addr_mode(lane : nsl_transceiver.lane.config_t) return string is
  begin
    if local_rx_clock(lane) then
      return "FULL";
    end if;
    return "FAST";
  end function;

  function lane_clk_cor_seq(lane : nsl_transceiver.lane.config_t;
                            index : natural) return bit_vector is
  begin
    if local_rx_clock(lane) then
      return clk_cor_seq(lane.sync, index);
    end if;
    return clk_cor_seq(null_sync_c, index);
  end function;

  function clk_cor_seq_len(lane : nsl_transceiver.lane.config_t) return natural is
  begin
    if local_rx_clock(lane) then
      return lane.sync.clock_correction_byte_count;
    end if;
    return 1;
  end function;

  -- A lane with the sideband powers its out of band detector up (bit 8)
  -- and clocks it from port CLKRSVD[0] (bit 3 high), UG476 table 4-8 and
  -- figure 4-7. Two selectors are in series there: port TXSYSCLKSEL picks
  -- sysclk, the reference clock of the CPLL or of the QPLL, then
  -- PCS_RSVD_ATTR[3] picks the clock of the detector, sysclk (0) or
  -- CLKRSVD[0] (1). TXSYSCLKSEL alone never selects CLKRSVD[0].
  --
  -- The detector needs transitions in every period of its clock, UG476
  -- equation 4-1: f <= linerate / (3 x runlength). 8b/10b data, with
  -- runs of 5 bits at most, would allow the reference clock. The LFPS of
  -- USB 3.0 does not: its half period goes up to 50 ns (tPeriod 20 to
  -- 100 ns), 250 bits at 5 Gb/s, so f <= 6.67 MHz, where a 125 MHz
  -- reference clock only allows runs of 13 bits. CLKRSVD[0] gets the out
  -- of band clock below. usb3_pipe sets the same two bits on a Kintex-7
  -- GTX, with a 15.6 MHz clock.
  function pcs_rsvd_attr(lane : nsl_transceiver.lane.config_t) return bit_vector is
    variable ret : bit_vector(47 downto 0) := (others => '0');
  begin
    if lane.pipe_sideband then
      ret(8) := '1';
      ret(3) := '1';
    end if;
    return ret;
  end function;

  -- The squelch of a lane with the sideband; elsewhere it is held
  -- low, UG476 table 4-7.
  function rxelecidlemode(lane : nsl_transceiver.lane.config_t) return std_logic_vector is
    variable ret : std_logic_vector(1 downto 0) := "11";
  begin
    if lane.pipe_sideband then
      ret := "00";
    end if;
    return ret;
  end function;

  constant stable_mhz_c : natural
    := nsl_transceiver.cluster.ref_clock_mhz(
      config_c,
      nsl_transceiver.cluster.refclk_port(ref_clock_c, clock_id("stableclk")));
  constant ref_mhz_c : natural := config_c.plls(0).ref_clock_mhz;
  constant qpll_c : qpll_config_t
    := qpll_config(line_rate_mbps, ref_mhz_c, config_c.plls(0).target_vco_mhz);
  constant out_div_c : natural := qpll_c.d;
  constant clk25_div_c : natural := clk25_div(ref_mhz_c);

  -- Out of band clock: the stable clock divided by 2 * oob_half_c, at
  -- oob_max_khz_c at most, the bound of UG476 equation 4-1 for the LFPS
  -- of USB 3.0 (see pcs_rsvd_attr). 100 MHz gives 6.25 MHz.
  constant oob_max_khz_c : natural := 6666;

  function oob_half_cycles(stable_mhz, max_khz : natural) return positive is
  begin
    if stable_mhz * 1000 <= 2 * max_khz then
      return 1;
    end if;
    return (stable_mhz * 1000 + 2 * max_khz - 1) / (2 * max_khz);
  end function;

  constant oob_half_c : positive := oob_half_cycles(stable_mhz_c, oob_max_khz_c);

  function lane_rxcdr_cfg(lane : nsl_transceiver.lane.config_t) return bit_vector is
  begin
    if lane.encoding = ENCODING_8B10B then
      return rxcdr_cfg_ssc(qpll_c.d);
    end if;
    return rxcdr_cfg(qpll_c.d);
  end function;
  constant qpll_refclk_sel_c : std_logic_vector(2 downto 0)
    := qpll_refclk_sel(ref_clock_c(ref_clock_c'low + config_c.plls(0).ref_clock_index));

  constant lane_count_msg_c : string := "transceiver_cluster/gtxe2: a GTX quad has up to 4 lanes";
  constant pll_count_msg_c : string := "transceiver_cluster/gtxe2: the lanes run from the quad PLL, the only PLL of the configuration";
  constant ref_clk_count_msg_c : string := "transceiver_cluster/gtxe2: the backend knows 8 reference clock inputs";
  constant cluster_valid_msg_c : string := "transceiver_cluster/gtxe2: configuration failed target-agnostic consistency check";
  constant lane_msg_c : string := "transceiver_cluster/gtxe2: lanes carry raw 32-bit words, a test pattern, or 8b/10b words aligned on one comma byte (K28.1, K28.5 or K28.7, a K code), rate-matched on 0, 1, 2 or 4 bytes, without idle pattern; data_byte_count 4; pipe_sideband on 8b/10b lanes only, receiver_detect needs pipe_sideband";
  constant rate_msg_c : string := "transceiver_cluster/gtxe2: every enabled lane must ask for the same line rate";
  constant stable_clk_msg_c : string := "transceiver_cluster/gtxe2: refclks must give the rate of the ""stableclk"" reference clock";

  -- Configuration bus.
  constant reg_count_l2_c : natural := 22;
  constant drp_window_c : natural := 2**12;
  constant drp_target_size_c : natural := 2**9;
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

  -- What a lane reports, gathered on its clocks and crossed to the
  -- configuration bus.
  constant status_width_c : natural := 16;

  subtype word_t is std_ulogic_vector(31 downto 0);
  type word_vector is array (natural range <>) of word_t;
  subtype drp_data_t is std_logic_vector(15 downto 0);
  type drp_data_vector is array (natural range <>) of drp_data_t;
  type status_vector is array (natural range <>) of std_ulogic_vector(status_width_c-1 downto 0);
  type monitor_vector is array (natural range <>) of std_ulogic_vector(6 downto 0);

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
      := loopback_configure(config_c.lanes(lane).loopback);
    if config_c.lanes(lane).encoding = ENCODING_8B10B then
      ret(ctl_lpm_en_c) := '1';
    end if;
    return ret;
  end function;

  constant driver_reset_c : word_t := x"00000008";

  -- The driver register at reset: the swing and post-cursor emphasis
  -- the lane asks for, the vendor defaults where it asks for 0.
  function driver_reset(lane : natural) return word_t is
    variable ret : word_t := driver_reset_c;
  begin
    if config_c.lanes(lane).analog.tx_swing_mv /= 0 then
      ret(3 downto 0) := txdiffctrl(config_c.lanes(lane).analog.tx_swing_mv);
    end if;
    if config_c.lanes(lane).analog.tx_preemphasis_db /= 0 then
      ret(20 downto 16) := txpostcursor(config_c.lanes(lane).analog.tx_preemphasis_db);
    end if;
    return ret;
  end function;

  -- Whether a register number reaches a DRP port that exists.
  function is_drp(reg_no : natural) return boolean is
    variable target_v : natural;
  begin
    if reg_no >= drp_window_c then
      return false;
    end if;
    target_v := reg_no / drp_target_size_c;
    return target_v < config_c.lane_count
      or (target_v = common_target_c and reg_no mod drp_target_size_c < 256);
  end function;

  type drp_state_t is (
    DRP_IDLE,
    DRP_WAIT,
    DRP_DONE
    );

  type regs_t is
  record
    control : word_vector(0 to config_c.lane_count-1);
    driver : word_vector(0 to config_c.lane_count-1);
    eq : word_vector(0 to config_c.lane_count-1);

    drp_state : drp_state_t;
    drp_target : natural range 0 to common_target_c;
    drp_addr : unsigned(8 downto 0);
    drp_di : drp_data_t;
    drp_we : std_ulogic;
    drp_en : std_ulogic;
    drp_do : drp_data_t;
    drp_error : std_ulogic;
    drp_timer : natural range 0 to drp_timeout_c;
  end record;

  signal r, rin : regs_t;

  signal s_reg_no : integer range 0 to 2**reg_count_l2_c-1;
  signal s_w_value, s_r_value : unsigned(31 downto 0);
  signal s_w_strobe, s_r_strobe, s_w_ready, s_r_valid, s_r_error : std_ulogic;

  signal s_refclk_vec : std_ulogic_vector(0 to refclk_vec_length_c-1);
  signal s_stable_clock : std_ulogic;
  signal s_oob_clock : std_ulogic := '0';
  signal s_oob_count : natural range 0 to oob_half_c - 1 := 0;

  signal s_qpll_clock, s_qpll_refclock : std_ulogic;
  signal s_qpll_lock, s_qpll_refclk_lost : std_ulogic;
  signal s_qpll_pd, s_qpll_reset, s_qpll_reset_done : std_ulogic;
  signal s_qpll_lock_sync, s_qpll_refclk_lost_sync, s_pll_ready : std_ulogic;

  signal s_drp_addr : std_logic_vector(8 downto 0);
  signal s_drp_di : drp_data_t;
  signal s_drp_we : std_logic;
  signal s_drp_en : std_logic_vector(0 to common_target_c);
  signal s_lane_drp_do : drp_data_vector(0 to 3);
  signal s_lane_drp_rdy : std_logic_vector(0 to 3);
  signal s_common_drp_do : drp_data_t;
  signal s_common_drp_rdy : std_logic;

  signal s_lane_status : status_vector(0 to config_c.lane_count-1);
  signal s_lane_monitor : monitor_vector(0 to config_c.lane_count-1);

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

  assert config_c.pll_count = 1
    report pll_count_msg_c
    severity failure;

  pll_count_check : nsl_synthesis.assertion.synth_assert
    generic map(
      message_c => pll_count_msg_c,
      condition_c => config_c.pll_count = 1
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

  -- Out of band clock ------------------------------------------------
  -- The clock of the out of band detector of the 8b/10b lanes (see
  -- pcs_rsvd_attr): the stable clock, which always runs, divided by
  -- 2 * oob_half_c. A toggle flip-flop gives the 50 % duty cycle UG476
  -- asks for (figure 4-8). The lanes take it on CLKRSVD[0] straight from
  -- the fabric, as the PCIe core of Vivado does with its own
  -- (pipe_user.v).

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
      for i in 0 to config_c.lane_count-1 loop
        r.control(i) <= control_reset(i);
        r.driver(i) <= driver_reset(i);
        r.eq(i) <= (others => '0');
      end loop;
      r.drp_state <= DRP_IDLE;
      r.drp_en <= '0';
      r.drp_we <= '0';
    end if;
  end process;

  transition: process(r, s_reg_no, s_w_value, s_w_strobe, s_r_strobe,
                      s_lane_drp_rdy, s_lane_drp_do,
                      s_common_drp_rdy, s_common_drp_do) is
    variable target_v, lane_v, reg_v : natural;
    variable rdy_v : std_ulogic;
    variable do_v : drp_data_t;
  begin
    rin <= r;
    -- DRPEN and DRPWE are single-cycle strobes (UG476). A DRPWE left
    -- high after a write lets the channel take the next change of
    -- DRPADDR and DRPDI as another write.
    rin.drp_en <= '0';
    rin.drp_we <= '0';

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

    case r.drp_state is
      when DRP_IDLE =>
        if (s_w_strobe = '1' or s_r_strobe = '1') and is_drp(s_reg_no) then
          rin.drp_state <= DRP_WAIT;
          rin.drp_target <= target_v;
          rin.drp_addr <= to_unsigned(s_reg_no mod drp_target_size_c, 9);
          rin.drp_di <= std_logic_vector(s_w_value(15 downto 0));
          rin.drp_we <= s_w_strobe;
          rin.drp_en <= '1';
          rin.drp_timer <= 0;
        end if;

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

      when DRP_WAIT =>
        if rdy_v = '1' then
          rin.drp_do <= do_v;
          rin.drp_error <= '0';
          rin.drp_state <= DRP_DONE;
        elsif r.drp_timer = drp_timeout_c then
          rin.drp_do <= (others => '0');
          rin.drp_error <= '1';
          rin.drp_state <= DRP_DONE;
        else
          rin.drp_timer <= r.drp_timer + 1;
        end if;

      when DRP_DONE =>
        rin.drp_state <= DRP_IDLE;
    end case;
  end process;

  -- Answers: a DRP access when the port did, anything else at once.
  mealy: process(r, s_reg_no, s_lane_status, s_lane_monitor,
                 s_qpll_lock_sync, s_qpll_refclk_lost_sync, s_qpll_reset_done) is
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
          value_v(9 downto 0) := s_lane_status(lane_v)(9 downto 0);
          value_v(2) := s_qpll_lock_sync;
          value_v(22 downto 16) := s_lane_monitor(lane_v);
        when others => s_r_error <= '1';
      end case;
    elsif s_reg_no >= ports_base_c + common_target_c * ports_size_c
      and s_reg_no < ports_base_c + (common_target_c + 1) * ports_size_c then
      case reg_v is
        when 0 =>
          value_v(15 downto 0) := std_ulogic_vector(to_unsigned(line_rate_mbps, 16));
          value_v(19 downto 16) := std_ulogic_vector(to_unsigned(config_c.lane_count, 4));
          value_v(23 downto 20) := std_ulogic_vector(to_unsigned(out_div_c, 4));
        when 1 =>
          value_v(15 downto 0) := std_ulogic_vector(to_unsigned(ref_mhz_c, 16));
          value_v(31 downto 16) := std_ulogic_vector(to_unsigned(stable_mhz_c, 16));
        when status_reg_c =>
          value_v(0) := s_qpll_lock_sync;
          value_v(1) := s_qpll_refclk_lost_sync;
          value_v(2) := s_qpll_reset_done;
        when others => s_r_error <= '1';
      end case;
    else
      s_r_error <= '1';
    end if;

    s_r_value <= unsigned(value_v);
  end process;

  s_drp_addr <= std_logic_vector(r.drp_addr);
  s_drp_di <= r.drp_di;
  s_drp_we <= r.drp_we;
  drp_en: for i in 0 to common_target_c generate
    s_drp_en(i) <= r.drp_en when r.drp_target = i else '0';
  end generate;

  -- Lanes the configuration does not instantiate never answer.
  absent_lanes: for i in config_c.lane_count to 3 generate
    s_lane_drp_do(i) <= (others => '0');
    s_lane_drp_rdy(i) <= '0';
  end generate;

  -- Quad PLL --------------------------------------------------------

  qpll_reset: gtpe2_pll_reset_fsm
    generic map(
      delay500ns_c => stable_mhz_c / 2 + stable_mhz_c / 4
      )
    port map(
      clock_i => s_stable_clock,
      reset_n_i => reset_n_i,
      pll_pd_o => s_qpll_pd,
      pll_rst_o => s_qpll_reset,
      done_o => s_qpll_reset_done
      );

  qpll_lock_sync: nsl_clocking.async.async_sampler
    generic map(
      data_width_c => 1
      )
    port map(
      clock_i => s_stable_clock,
      data_i(0) => s_qpll_lock,
      data_o(0) => s_qpll_lock_sync
      );

  qpll_lost_sync: nsl_clocking.async.async_sampler
    generic map(
      data_width_c => 1
      )
    port map(
      clock_i => s_stable_clock,
      data_i(0) => s_qpll_refclk_lost,
      data_o(0) => s_qpll_refclk_lost_sync
      );

  s_pll_ready <= s_qpll_lock_sync and s_qpll_reset_done;

  common: block is
  begin
    gtxe2_common_i: GTXE2_COMMON
      generic map(
        BIAS_CFG => "0000000000000000000001000000000000000000000000000001000000000000",
        COMMON_CFG => "00000000000000000000000000000000",
        QPLL_CFG => qpll_c.cfg,
        QPLL_CLKOUT_CFG => "0000",
        QPLL_COARSE_FREQ_OVRD => "010000",
        QPLL_COARSE_FREQ_OVRD_EN => '0',
        QPLL_CP => "0000011111",
        QPLL_CP_MONITOR_EN => '0',
        QPLL_DMONITOR_SEL => '0',
        QPLL_FBDIV => qpll_c.fbdiv,
        QPLL_FBDIV_MONITOR_EN => '1',
        QPLL_FBDIV_RATIO => qpll_c.fbdiv_ratio,
        QPLL_INIT_CFG => "000000000000000000101000",
        QPLL_LOCK_CFG => "0010000111101000",
        QPLL_LPF => "1111",
        QPLL_REFCLK_DIV => qpll_c.m
        )
      port map(
        DRPDO => s_common_drp_do,
        DRPRDY => s_common_drp_rdy,
        QPLLDMONITOR => open,
        QPLLFBCLKLOST => open,
        QPLLLOCK => s_qpll_lock,
        QPLLOUTCLK => s_qpll_clock,
        QPLLOUTREFCLK => s_qpll_refclock,
        QPLLREFCLKLOST => s_qpll_refclk_lost,
        REFCLKOUTMONITOR => open,
        BGBYPASSB => '1',
        BGMONITORENB => '1',
        BGPDB => '1',
        BGRCALOVRD => "11111",
        DRPADDR => s_drp_addr(7 downto 0),
        DRPCLK => s_stable_clock,
        DRPDI => s_drp_di,
        DRPEN => s_drp_en(common_target_c),
        DRPWE => s_drp_we,
        GTGREFCLK => '0',
        GTNORTHREFCLK0 => s_refclk_vec(clock_id("gtnorthrefclk0")),
        GTNORTHREFCLK1 => s_refclk_vec(clock_id("gtnorthrefclk1")),
        GTREFCLK0 => s_refclk_vec(clock_id("gtrefclk0")),
        GTREFCLK1 => s_refclk_vec(clock_id("gtrefclk1")),
        GTSOUTHREFCLK0 => s_refclk_vec(clock_id("gtsouthrefclk0")),
        GTSOUTHREFCLK1 => s_refclk_vec(clock_id("gtsouthrefclk1")),
        PMARSVD => (others => '0'),
        QPLLLOCKDETCLK => s_stable_clock,
        QPLLLOCKEN => '1',
        QPLLOUTRESET => '0',
        QPLLPD => s_qpll_pd,
        QPLLREFCLKSEL => qpll_refclk_sel_c,
        QPLLRESET => s_qpll_reset,
        QPLLRSVD1 => (others => '0'),
        QPLLRSVD2 => "11111",
        RCALENB => '1'
        );
  end block;

  -- Lanes ------------------------------------------------------------

  lanes: for lane_idx in 0 to config_c.lane_count-1 generate

    constant lane_c : nsl_transceiver.lane.config_t := config_c.lanes(lane_idx);
    -- An 8b/10b lane uses the codec and the comma alignment of the
    -- channel.
    constant coded_c : boolean := lane_c.encoding = ENCODING_8B10B;
    -- With the sideband, it uses its out of band detector and its run
    -- time controls as well.
    constant pipe_c : boolean := lane_c.pipe_sideband;
    -- An 8b/10b lane with a clock-correction sequence runs its
    -- receiver on its transmit clock, the elastic buffer adding and
    -- removing the sequence to absorb the difference.
    constant local_rx_clock_c : boolean := local_rx_clock(lane_c);
    constant coded_l_c : std_ulogic := to_logic(coded_c);
    constant rxelecidlemode_c : std_logic_vector(1 downto 0) := rxelecidlemode(lane_c);
    constant rxcdr_cfg_c : bit_vector(71 downto 0) := lane_rxcdr_cfg(lane_c);
    constant pcs_rsvd_attr_c : bit_vector(47 downto 0) := pcs_rsvd_attr(lane_c);

    signal s_tx_out_clock, s_tx_clock : std_ulogic;
    signal s_rx_out_clock, s_rx_clock : std_ulogic;

    signal s_gttxreset, s_gtrxreset : std_ulogic;
    signal s_tx_user_ready, s_rx_user_ready : std_ulogic;
    signal s_tx_done, s_rx_done : std_ulogic;
    signal s_tx_reset_done, s_rx_reset_done : std_logic;
    signal s_tx_request, s_rx_request, s_rx_wait_tx, s_rx_reset_req : std_ulogic;
    signal s_pma_reset_n : std_ulogic_vector(0 downto 0);
    signal s_done_sync : std_ulogic_vector(1 downto 0);

    signal s_tx_data, s_rx_data : std_logic_vector(63 downto 0);
    signal s_rx_prbs_error : std_logic;

    -- 8b/10b code groups and their flags.
    signal s_tx_charisk, s_tx_disp_mode, s_tx_disp_val : std_logic_vector(7 downto 0);
    signal s_tx_bypass : std_logic_vector(7 downto 0);
    signal s_rx_charisk, s_rx_disp_err, s_rx_not_in_table : std_logic_vector(7 downto 0);
    signal s_rx_byte_aligned : std_logic;
    signal s_rx_clk_cor_cnt : std_logic_vector(1 downto 0);

    -- Sideband.
    signal s_tx_elec_idle, s_tx_detect_rx : std_logic;
    signal s_tx_pd, s_rx_pd : std_logic_vector(1 downto 0);
    signal s_rx_buf_reset : std_logic;
    signal s_rx_polarity_req : std_logic;
    signal s_rx_elec_idle, s_phy_status, s_rx_valid : std_logic;
    signal s_rx_status : std_logic_vector(2 downto 0);
    signal s_clk_rsvd : std_logic_vector(3 downto 0);

    signal s_loopback, s_loopback_reg : std_logic_vector(2 downto 0);
    signal s_tx_diff_ctrl : std_logic_vector(3 downto 0);
    signal s_tx_precursor : std_logic_vector(4 downto 0);
    signal s_tx_postcursor, s_tx_postcursor_reg : std_logic_vector(4 downto 0);
    signal s_rx_cdr_hold, s_eyescan_reset, s_rx_dfelpm_reset : std_logic;
    signal s_rx_monitor_sel : std_logic_vector(1 downto 0);

    -- Ports synchronous to the user clock of their direction.
    signal s_tx_sync_in, s_tx_sync : std_ulogic_vector(1 downto 0);
    signal s_rx_sync_in, s_rx_sync : std_ulogic_vector(17 downto 0);
    signal s_tx_polarity, s_tx_inhibit : std_logic;
    signal s_rx_polarity, s_rx_lpm_en : std_logic;
    signal s_rx_eq : std_logic_vector(15 downto 0);

    -- What the channel reports, crossed to the configuration bus.
    signal s_eyescan_error : std_logic;
    signal s_rx_buf_status : std_logic_vector(2 downto 0);
    signal s_tx_buf_status : std_logic_vector(1 downto 0);
    signal s_rx_monitor : std_logic_vector(6 downto 0);
    signal s_report, s_report_sync : std_ulogic_vector(15 downto 0);

    signal s_tx_reset_done_sync, s_rx_reset_done_sync : std_ulogic;
    signal s_rx_prbs_locked : std_ulogic;

  begin

    -- Clocks ---------------------------------------------------------

    tx_bufg: nsl_clocking.distribution.clock_buffer
      port map(
        clock_i => s_tx_out_clock,
        clock_o => s_tx_clock
        );

    lane_tx_clock_o(lane_idx) <= s_tx_clock;

    rx_recovered: if not local_rx_clock_c generate
      rx_bufg: nsl_clocking.distribution.clock_buffer
        port map(
          clock_i => s_rx_out_clock,
          clock_o => s_rx_clock
          );

      lane_rx_clock_o(lane_idx) <= s_rx_clock;
    end generate;

    rx_local: if local_rx_clock_c generate
      s_rx_clock <= s_tx_clock;
      lane_rx_clock_o(lane_idx) <= s_tx_clock;
    end generate;

    -- The out of band detector of the sideband runs on CLKRSVD[0]
    -- (pcs_rsvd_attr sets PCS_RSVD_ATTR[3]). Other lanes have it powered
    -- down and the pin tied low.
    oob_clocked: if pipe_c generate
      s_clk_rsvd <= "000" & s_oob_clock;
    end generate;

    oob_unused: if not pipe_c generate
      s_clk_rsvd <= "0000";
    end generate;

    -- Resets ---------------------------------------------------------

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

    tx_done_sync: nsl_clocking.async.async_sampler
      generic map(
        data_width_c => 1
        )
      port map(
        clock_i => s_stable_clock,
        data_i(0) => s_tx_reset_done,
        data_o(0) => s_tx_reset_done_sync
        );

    rx_done_sync: nsl_clocking.async.async_sampler
      generic map(
        data_width_c => 1
        )
      port map(
        clock_i => s_stable_clock,
        data_i(0) => s_rx_reset_done,
        data_o(0) => s_rx_reset_done_sync
        );

    tx_reset: gtxe2_reset_fsm
      generic map(
        settle_delay_c => stable_mhz_c * 2,
        timeout_delay_c => stable_mhz_c * 2000
        )
      port map(
        clock_i => s_stable_clock,
        reset_n_i => reset_n_i,
        request_i => s_tx_request,
        pll_locked_i => s_pll_ready,
        reset_done_i => s_tx_reset_done_sync,
        gt_reset_o => s_gttxreset,
        user_ready_o => s_tx_user_ready,
        done_o => s_tx_done
        );

    rx_reset: gtxe2_reset_fsm
      generic map(
        settle_delay_c => stable_mhz_c * 2,
        timeout_delay_c => stable_mhz_c * 2000
        )
      port map(
        clock_i => s_stable_clock,
        reset_n_i => reset_n_i,
        request_i => s_rx_request,
        pll_locked_i => s_pll_ready,
        reset_done_i => s_rx_reset_done_sync,
        gt_reset_o => s_gtrxreset,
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

    -- Run time controls ----------------------------------------------

    -- Asynchronous ports, driven from the configuration bus.
    s_loopback_reg <= std_logic_vector(r.control(lane_idx)(ctl_loopback_lsb_c+2 downto ctl_loopback_lsb_c));
    s_rx_cdr_hold <= r.control(lane_idx)(ctl_cdr_hold_c);
    s_eyescan_reset <= r.control(lane_idx)(ctl_eyescan_reset_c);
    s_rx_dfelpm_reset <= r.control(lane_idx)(ctl_dfelpm_reset_c);
    s_tx_diff_ctrl <= std_logic_vector(r.driver(lane_idx)(3 downto 0));
    s_tx_precursor <= std_logic_vector(r.driver(lane_idx)(12 downto 8));
    s_tx_postcursor_reg <= std_logic_vector(r.driver(lane_idx)(20 downto 16));
    s_rx_monitor_sel <= std_logic_vector(r.eq(lane_idx)(eq_monitor_lsb_c+1 downto eq_monitor_lsb_c));

    -- Ports synchronous to a user clock, crossed to it.
    s_tx_sync_in <= r.control(lane_idx)(ctl_tx_inhibit_c) & r.control(lane_idx)(ctl_tx_polarity_c);

    tx_sync: nsl_clocking.interdomain.interdomain_reg
      generic map(
        data_width_c => s_tx_sync_in'length,
        stable_count_c => 2
        )
      port map(
        clock_i => s_tx_clock,
        data_i => s_tx_sync_in,
        data_o => s_tx_sync
        );

    s_tx_polarity <= s_tx_sync(0);
    s_tx_inhibit <= s_tx_sync(1);

    s_rx_sync_in <= r.control(lane_idx)(ctl_lpm_en_c)
                    & r.control(lane_idx)(ctl_rx_polarity_c)
                    & r.eq(lane_idx)(15 downto 0);

    rx_sync: nsl_clocking.interdomain.interdomain_reg
      generic map(
        data_width_c => s_rx_sync_in'length,
        stable_count_c => 2
        )
      port map(
        clock_i => s_rx_clock,
        data_i => s_rx_sync_in,
        data_o => s_rx_sync
        );

    s_rx_eq <= std_logic_vector(s_rx_sync(15 downto 0));
    s_rx_lpm_en <= s_rx_sync(17);

    -- Sideband -------------------------------------------------------

    pipe_sideband: if pipe_c generate
      -- An inversion asked for by the adapter, on the receive clock.
      polarity_local: if local_rx_clock_c generate
        s_rx_polarity_req <= tx_m_i(lane_idx).control(sideband_rx_polarity_c);
      end generate;

      polarity_crossed: if not local_rx_clock_c generate
        polarity_sync: nsl_clocking.async.async_sampler
          generic map(
            data_width_c => 1
            )
          port map(
            clock_i => s_rx_clock,
            data_i(0) => tx_m_i(lane_idx).control(sideband_rx_polarity_c),
            data_o(0) => s_rx_polarity_req
            );
      end generate;

      s_rx_polarity <= s_rx_sync(16) xor s_rx_polarity_req;

      s_tx_elec_idle <= tx_m_i(lane_idx).control(sideband_tx_elec_idle_c);
      s_tx_detect_rx <= tx_m_i(lane_idx).control(sideband_tx_detect_rx_c) and to_logic(lane_c.receiver_detect);
      s_tx_pd <= std_logic_vector(tx_m_i(lane_idx).control(sideband_power_down_lsb_c+1 downto sideband_power_down_lsb_c));
      s_rx_pd <= std_logic_vector(tx_m_i(lane_idx).control(sideband_power_down_lsb_c+1 downto sideband_power_down_lsb_c));
      s_loopback <= std_logic_vector(tx_m_i(lane_idx).control(sideband_loopback_lsb_c+2 downto sideband_loopback_lsb_c))
                    when tx_m_i(lane_idx).control(sideband_loopback_lsb_c+2 downto sideband_loopback_lsb_c) /= "000"
                    else s_loopback_reg;
      s_tx_bypass(3 downto 0) <= std_logic_vector(tx_m_i(lane_idx).control(sideband_tx_bypass_lsb_c+3 downto sideband_tx_bypass_lsb_c));
      s_tx_postcursor <= std_logic_vector(tx_m_i(lane_idx).control(sideband_tx_postcursor_lsb_c+4 downto sideband_tx_postcursor_lsb_c))
                         when tx_m_i(lane_idx).control(sideband_tx_postcursor_override_c) = '1'
                         else s_tx_postcursor_reg;
      s_rx_buf_reset <= tx_m_i(lane_idx).control(sideband_rx_buf_reset_c);

      -- The reset of the receiver, for its sequence on the stable clock.
      rx_reset_req_sync: nsl_clocking.async.async_sampler
        generic map(
          data_width_c => 1
          )
        port map(
          clock_i => s_stable_clock,
          data_i(0) => tx_m_i(lane_idx).control(sideband_rx_reset_c),
          data_o(0) => s_rx_reset_req
          );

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
      s_rx_polarity <= s_rx_sync(16);
      s_tx_elec_idle <= '0';
      s_tx_detect_rx <= '0';
      s_tx_pd <= "00";
      s_rx_pd <= "00";
      s_loopback <= s_loopback_reg;
      s_tx_bypass(3 downto 0) <= "0000";
      s_tx_postcursor <= s_tx_postcursor_reg;
      s_rx_buf_reset <= '0';
      s_rx_reset_req <= '0';
      rx_m_o(lane_idx).status <= (others => '0');
      rx_m_o(lane_idx).elec_idle <= '0';
    end generate;

    s_tx_bypass(7 downto 4) <= "0000";

    -- Status ---------------------------------------------------------

    s_report <= "00" & std_ulogic_vector(s_rx_monitor)
                & std_ulogic_vector(s_tx_buf_status)
                & std_ulogic_vector(s_rx_buf_status)
                & s_eyescan_error & "0";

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
    -- [6:4] RXBUFSTATUS, [9:8] TXBUFSTATUS, bit 2 being the quad PLL's.
    s_lane_status(lane_idx) <= "000000"
                               & s_report_sync(6 downto 5)
                               & "0" & s_report_sync(4 downto 2)
                               & s_report_sync(1) & "0"
                               & s_rx_done & s_tx_done;
    s_lane_monitor(lane_idx) <= s_report_sync(13 downto 7);

    -- Data path ------------------------------------------------------

    s_tx_data(63 downto 32) <= (others => '0');
    tx_bytes: for i in 0 to 3 generate
      s_tx_data(8*i+7 downto 8*i) <= std_logic_vector(tx_m_i(lane_idx).data(i));
      rx_m_o(lane_idx).data(i) <= std_ulogic_vector(s_rx_data(8*i+7 downto 8*i));
    end generate;

    coded_bytes: if coded_c generate
      flags: for i in 0 to 3 generate
        s_tx_charisk(i) <= tx_m_i(lane_idx).aux(i)(0);
        -- A bypassed byte is a code group whose two upper bits come in
        -- the disparity controls; any other byte has its disparity
        -- forced only when aux bit 1 asks for it.
        s_tx_disp_mode(i) <= tx_m_i(lane_idx).aux(i)(1);
        s_tx_disp_val(i) <= tx_m_i(lane_idx).aux(i)(2)
                            when s_tx_bypass(i) = '1'
                            else tx_m_i(lane_idx).aux(i)(1) and tx_m_i(lane_idx).aux(i)(2);

        rx_m_o(lane_idx).aux(i)(0) <= s_rx_charisk(i);
        rx_m_o(lane_idx).aux(i)(1) <= s_rx_not_in_table(i);
        rx_m_o(lane_idx).aux(i)(2) <= s_rx_disp_err(i);
        -- The decoder does not tell the running disparity.
        rx_m_o(lane_idx).aux(i)(aux_t'left downto 3) <= (others => '-');
      end generate;

      rx_m_o(lane_idx).pcs_aligned <= s_rx_byte_aligned;
      rx_m_o(lane_idx).clock_corrected <= '1' when s_rx_clk_cor_cnt /= "00" else '0';
    end generate;

    uncoded_bytes: if not coded_c generate
      s_tx_charisk(3 downto 0) <= "0000";
      s_tx_disp_mode(3 downto 0) <= "0000";
      s_tx_disp_val(3 downto 0) <= "0000";

      rx_aux: for i in 0 to 3 generate
        rx_m_o(lane_idx).aux(i) <= (others => '-');
      end generate;

      -- Raw words have no alignment to find.
      rx_m_o(lane_idx).pcs_aligned <= s_rx_reset_done;
      rx_m_o(lane_idx).clock_corrected <= '0';
    end generate;

    s_tx_charisk(7 downto 4) <= "0000";
    s_tx_disp_mode(7 downto 4) <= "0000";
    s_tx_disp_val(7 downto 4) <= "0000";

    unused_bytes: for i in 4 to max_data_byte_count_c-1 generate
      rx_m_o(lane_idx).data(i) <= (others => '-');
      rx_m_o(lane_idx).aux(i) <= (others => '-');
    end generate;

    -- The channel takes and gives a word every cycle of its user
    -- clocks, its buffers absorbing the phase differences.
    tx_s_o(lane_idx).ready <= '1';
    tx_s_o(lane_idx).pll_lock <= s_qpll_lock;

    rx_m_o(lane_idx).valid <= '1';
    rx_m_o(lane_idx).pma_lock <= s_rx_reset_done;

    -- Test pattern ---------------------------------------------------
    -- The channel's checker reports the words it could not predict,
    -- never whether it found the pattern: that is counted up from the
    -- reports.

    rx_m_o(lane_idx).prbs_error <= s_rx_prbs_error;
    rx_m_o(lane_idx).prbs_locked <= s_rx_prbs_locked;

    prbs_lock: nsl_transceiver.prbs.prbs_lock_detector
      port map(
        clock_i => s_rx_clock,
        reset_n_i => s_rx_reset_done,
        checking_i => nsl_transceiver.prbs.is_active(rx_s_i(lane_idx).prbs_select),
        restart_i => rx_s_i(lane_idx).prbs_error_reset,
        error_i => s_rx_prbs_error,
        locked_o => s_rx_prbs_locked
        );

    -- Channel --------------------------------------------------------

    gtxe2_channel_i: GTXE2_CHANNEL
      generic map(
        ALIGN_COMMA_DOUBLE => "FALSE",
        ALIGN_COMMA_ENABLE => "0001111111",
        ALIGN_COMMA_WORD => 1,
        ALIGN_MCOMMA_DET => "TRUE",
        ALIGN_MCOMMA_VALUE => "1010000011",
        ALIGN_PCOMMA_DET => "TRUE",
        ALIGN_PCOMMA_VALUE => "0101111100",
        CBCC_DATA_SOURCE_SEL => "DECODED",
        CHAN_BOND_KEEP_ALIGN => "FALSE",
        CHAN_BOND_MAX_SKEW => 7,
        CHAN_BOND_SEQ_1_1 => "0101111100",
        CHAN_BOND_SEQ_1_2 => "0100000000",
        CHAN_BOND_SEQ_1_3 => "0100000000",
        CHAN_BOND_SEQ_1_4 => "0100000000",
        CHAN_BOND_SEQ_1_ENABLE => "1111",
        CHAN_BOND_SEQ_2_1 => "0100000000",
        CHAN_BOND_SEQ_2_2 => "0100000000",
        CHAN_BOND_SEQ_2_3 => "0100000000",
        CHAN_BOND_SEQ_2_4 => "0100000000",
        CHAN_BOND_SEQ_2_ENABLE => "1111",
        CHAN_BOND_SEQ_2_USE => "FALSE",
        CHAN_BOND_SEQ_LEN => 1,
        CLK_CORRECT_USE => attr_bool(local_rx_clock_c),
        CLK_COR_KEEP_IDLE => "FALSE",
        -- Elastic buffer window. With 15 to 19 (the wizard values), a 4-byte
        -- lane receiving a spread-spectrum far end (USB 3, down to
        -- -5000 ppm) ran its buffer empty without reporting below
        -- CLK_COR_MIN_LAT, so it never repeated a clock correction sequence
        -- and underflowed every few hundred words. 24 to 36 is enough on an
        -- idle line, but under traffic the far end sends the SKP ordered
        -- sets owed during a packet back to back after it, and the buffer
        -- was seen to repeat only one sequence per group: it drained and
        -- underflowed several hundred times a second. 48 to 56 leaves room
        -- for that. CLK_COR_MIN_LAT must be a multiple of ALIGN_COMMA_WORD
        -- (UG476 table 4-45).
        CLK_COR_MAX_LAT => 56,
        CLK_COR_MIN_LAT => 48,
        CLK_COR_PRECEDENCE => "TRUE",
        CLK_COR_REPEAT_WAIT => 0,
        CLK_COR_SEQ_1_1 => lane_clk_cor_seq(lane_c, 0),
        CLK_COR_SEQ_1_2 => lane_clk_cor_seq(lane_c, 1),
        CLK_COR_SEQ_1_3 => lane_clk_cor_seq(lane_c, 2),
        CLK_COR_SEQ_1_4 => lane_clk_cor_seq(lane_c, 3),
        CLK_COR_SEQ_1_ENABLE => "1111",
        CLK_COR_SEQ_2_1 => "0100000000",
        CLK_COR_SEQ_2_2 => "0100000000",
        CLK_COR_SEQ_2_3 => "0100000000",
        CLK_COR_SEQ_2_4 => "0100000000",
        CLK_COR_SEQ_2_ENABLE => "1111",
        CLK_COR_SEQ_2_USE => "FALSE",
        CLK_COR_SEQ_LEN => clk_cor_seq_len(lane_c),
        CPLL_CFG => "101111000000011111011100",
        CPLL_FBDIV => 1,
        CPLL_FBDIV_45 => 4,
        CPLL_INIT_CFG => "000000000000000000011110",
        CPLL_LOCK_CFG => "0000000111000000",
        CPLL_REFCLK_DIV => 1,
        DEC_MCOMMA_DETECT => "FALSE",
        DEC_PCOMMA_DETECT => "FALSE",
        DEC_VALID_COMMA_ONLY => "FALSE",
        DMONITOR_CFG => "000000000000101000000001",
        ES_CONTROL => "000000",
        ES_ERRDET_EN => "FALSE",
        ES_EYE_SCAN_EN => "TRUE",
        ES_HORZ_OFFSET => "000000000000",
        ES_PMA_CFG => "0000000000",
        ES_PRESCALE => "00000",
        ES_QUALIFIER => "00000000000000000000000000000000000000000000000000000000000000000000000000000000",
        ES_QUAL_MASK => "00000000000000000000000000000000000000000000000000000000000000000000000000000000",
        ES_SDATA_MASK => "00000000000000000000000000000000000000000000000000000000000000000000000000000000",
        ES_VERT_OFFSET => "000000000",
        FTS_DESKEW_SEQ_ENABLE => "1111",
        FTS_LANE_DESKEW_CFG => "1111",
        FTS_LANE_DESKEW_EN => "FALSE",
        GEARBOX_MODE => "000",
        OUTREFCLK_SEL_INV => "11",
        PCS_PCIE_EN => "FALSE",
        PCS_RSVD_ATTR => pcs_rsvd_attr_c,
        PD_TRANS_TIME_FROM_P2 => "000000111100",
        PD_TRANS_TIME_NONE_P2 => "00111100",
        PD_TRANS_TIME_TO_P2 => "01100100",
        PMA_RSV => "00000000000111100111000010000000",
        PMA_RSV2 => "0010000001110000",
        PMA_RSV3 => "00",
        RXBUFRESET_TIME => "00001",
        RXBUF_ADDR_MODE => rxbuf_addr_mode(lane_c),
        RXBUF_EIDLE_HI_CNT => "1000",
        RXBUF_EIDLE_LO_CNT => "0000",
        RXBUF_EN => "TRUE",
        RXBUF_RESET_ON_CB_CHANGE => "TRUE",
        RXBUF_RESET_ON_COMMAALIGN => "FALSE",
        RXBUF_RESET_ON_EIDLE => "FALSE",
        RXBUF_RESET_ON_RATE_CHANGE => "TRUE",
        RXBUF_THRESH_OVFLW => 61,
        RXBUF_THRESH_OVRD => "FALSE",
        RXBUF_THRESH_UNDFLW => 4,
        RXCDRFREQRESET_TIME => "00001",
        RXCDRPHRESET_TIME => "00001",
        RXCDR_CFG => rxcdr_cfg_c,
        RXCDR_FR_RESET_ON_EIDLE => '0',
        RXCDR_HOLD_DURING_EIDLE => '0',
        RXCDR_LOCK_CFG => "010101",
        RXCDR_PH_RESET_ON_EIDLE => '0',
        RXDFELPMRESET_TIME => "0001111",
        RXDLY_CFG => "0000000000011111",
        RXDLY_LCFG => "000110000",
        RXDLY_TAP_CFG => "0000000000000000",
        RXGEARBOX_EN => "FALSE",
        RXISCANRESET_TIME => "00001",
        RXLPM_HF_CFG => "00000011110000",
        RXLPM_LF_CFG => "00000011110000",
        RXOOB_CFG => "0000110",
        RXOUT_DIV => out_div_c,
        RXPCSRESET_TIME => "00001",
        RXPHDLY_CFG => "000010000100000000100000",
        RXPH_CFG => "000000000000000000000000",
        RXPH_MONITOR_SEL => "00000",
        RXPMARESET_TIME => "00011",
        RXPRBS_ERR_LOOPBACK => '0',
        RXSLIDE_AUTO_WAIT => 7,
        RXSLIDE_MODE => "OFF",
        RX_BIAS_CFG => "000000000100",
        RX_BUFFER_CFG => "000000",
        RX_CLK25_DIV => clk25_div_c,
        RX_CLKMUX_PD => '1',
        RX_CM_SEL => "11",
        RX_CM_TRIM => "100",
        RX_DATA_WIDTH => data_width(lane_c),
        RX_DDI_SEL => "000000",
        RX_DEBUG_CFG => "000000000000",
        RX_DEFER_RESET_BUF_EN => "TRUE",
        RX_DFE_GAIN_CFG => "00000100000111111101010",
        RX_DFE_H2_CFG => "000000000000",
        RX_DFE_H3_CFG => "000001000000",
        RX_DFE_H4_CFG => "00011110000",
        RX_DFE_H5_CFG => "00011100000",
        RX_DFE_KL_CFG => "0000011111110",
        RX_DFE_KL_CFG2 => "00110000000100001101100100001100",
        RX_DFE_LPM_CFG => "0000100101010100",
        RX_DFE_LPM_HOLD_DURING_EIDLE => '0',
        RX_DFE_UT_CFG => "10001111000000000",
        RX_DFE_VP_CFG => "00011111100000011",
        RX_DFE_XYD_CFG => "0000000000000",
        RX_DISPERR_SEQ_MATCH => "TRUE",
        RX_INT_DATAWIDTH => 1,
        RX_OS_CFG => "0000010000000",
        RX_SIG_VALID_DLY => 10,
        RX_XCLK_SEL => "RXREC",
        SAS_MAX_COM => 64,
        SAS_MIN_COM => 36,
        SATA_BURST_SEQ_LEN => "1111",
        SATA_BURST_VAL => "100",
        SATA_CPLL_CFG => "VCO_3000MHZ",
        SATA_EIDLE_VAL => "100",
        SATA_MAX_BURST => 8,
        SATA_MAX_INIT => 21,
        SATA_MAX_WAKE => 7,
        SATA_MIN_BURST => 4,
        SATA_MIN_INIT => 12,
        SATA_MIN_WAKE => 4,
        SHOW_REALIGN_COMMA => "TRUE",
        TERM_RCAL_CFG => "10000",
        TERM_RCAL_OVRD => '0',
        TRANS_TIME_RATE => "00001110",
        TST_RSV => "00000000000000000000000000000000",
        TXBUF_EN => "TRUE",
        TXBUF_RESET_ON_RATE_CHANGE => "FALSE",
        TXDLY_CFG => "0000000000011111",
        TXDLY_LCFG => "000110000",
        TXDLY_TAP_CFG => "0000000000000000",
        TXGEARBOX_EN => "FALSE",
        TXOUT_DIV => out_div_c,
        TXPCSRESET_TIME => "00001",
        TXPHDLY_CFG => "000010000100000000100000",
        TXPH_CFG => "0000011110000000",
        TXPH_MONITOR_SEL => "00000",
        TXPMARESET_TIME => "00001",
        TX_CLK25_DIV => clk25_div_c,
        TX_CLKMUX_PD => '1',
        TX_DATA_WIDTH => data_width(lane_c),
        TX_DEEMPH0 => "00000",
        TX_DEEMPH1 => "00000",
        TX_DRIVE_MODE => "DIRECT",
        TX_EIDLE_ASSERT_DELAY => "110",
        TX_EIDLE_DEASSERT_DELAY => "100",
        TX_INT_DATAWIDTH => 1,
        TX_LOOPBACK_DRIVE_HIZ => "FALSE",
        TX_MAINCURSOR_SEL => '0',
        TX_MARGIN_FULL_0 => "1001110",
        TX_MARGIN_FULL_1 => "1001001",
        TX_MARGIN_FULL_2 => "1000101",
        TX_MARGIN_FULL_3 => "1000010",
        TX_MARGIN_FULL_4 => "1000000",
        TX_MARGIN_LOW_0 => "1000110",
        TX_MARGIN_LOW_1 => "1000100",
        TX_MARGIN_LOW_2 => "1000010",
        TX_MARGIN_LOW_3 => "1000000",
        TX_MARGIN_LOW_4 => "1000000",
        TX_PREDRIVER_MODE => '0',
        TX_QPI_STATUS_EN => '0',
        TX_RXDETECT_CFG => "01100000110010",
        TX_RXDETECT_REF => "100",
        TX_XCLK_SEL => "TXOUT",
        UCODEER_CLR => '0'
        )
      port map(
        CPLLFBCLKLOST => open,
        CPLLLOCK => open,
        CPLLREFCLKLOST => open,
        DMONITOROUT => open,
        DRPDO => s_lane_drp_do(lane_idx),
        DRPRDY => s_lane_drp_rdy(lane_idx),
        EYESCANDATAERROR => s_eyescan_error,
        GTREFCLKMONITOR => open,
        GTXTXN => lane_tx_o(lane_idx).n,
        GTXTXP => lane_tx_o(lane_idx).p,
        PCSRSVDOUT => open,
        PHYSTATUS => s_phy_status,
        RXBUFSTATUS => s_rx_buf_status,
        RXBYTEISALIGNED => s_rx_byte_aligned,
        RXBYTEREALIGN => open,
        RXCDRLOCK => open,
        RXCHANBONDSEQ => open,
        RXCHANISALIGNED => open,
        RXCHANREALIGN => open,
        RXCHARISCOMMA => open,
        RXCHARISK => s_rx_charisk,
        RXCHBONDO => open,
        RXCLKCORCNT => s_rx_clk_cor_cnt,
        RXCOMINITDET => open,
        RXCOMMADET => open,
        RXCOMSASDET => open,
        RXCOMWAKEDET => open,
        RXDATA => s_rx_data,
        RXDATAVALID => open,
        RXDISPERR => s_rx_disp_err,
        RXDLYSRESETDONE => open,
        RXELECIDLE => s_rx_elec_idle,
        RXHEADER => open,
        RXHEADERVALID => open,
        RXMONITOROUT => s_rx_monitor,
        RXNOTINTABLE => s_rx_not_in_table,
        RXOUTCLK => s_rx_out_clock,
        RXOUTCLKFABRIC => open,
        RXOUTCLKPCS => open,
        RXPHALIGNDONE => open,
        RXPHMONITOR => open,
        RXPHSLIPMONITOR => open,
        RXPRBSERR => s_rx_prbs_error,
        RXQPISENN => open,
        RXQPISENP => open,
        RXRATEDONE => open,
        RXRESETDONE => s_rx_reset_done,
        RXSTARTOFSEQ => open,
        RXSTATUS => s_rx_status,
        RXVALID => s_rx_valid,
        TSTOUT => open,
        TXBUFSTATUS => s_tx_buf_status,
        TXCOMFINISH => open,
        TXDLYSRESETDONE => open,
        TXGEARBOXREADY => open,
        TXOUTCLK => s_tx_out_clock,
        TXOUTCLKFABRIC => open,
        TXOUTCLKPCS => open,
        TXPHALIGNDONE => open,
        TXPHINITDONE => open,
        TXQPISENN => open,
        TXQPISENP => open,
        TXRATEDONE => open,
        TXRESETDONE => s_tx_reset_done,
        CFGRESET => '0',
        -- [0]: the out of band clock of the sideband (pcs_rsvd_attr).
        -- [1] would clock the digital monitor, unused.
        CLKRSVD => s_clk_rsvd,
        CPLLLOCKDETCLK => '0',
        CPLLLOCKEN => '1',
        CPLLPD => '1',
        CPLLREFCLKSEL => "001",
        CPLLRESET => '0',
        DRPADDR => s_drp_addr,
        DRPCLK => s_stable_clock,
        DRPDI => s_drp_di,
        DRPEN => s_drp_en(lane_idx),
        DRPWE => s_drp_we,
        EYESCANMODE => '0',
        EYESCANRESET => s_eyescan_reset,
        EYESCANTRIGGER => '0',
        GTGREFCLK => '0',
        GTNORTHREFCLK0 => '0',
        GTNORTHREFCLK1 => '0',
        GTREFCLK0 => '0',
        GTREFCLK1 => '0',
        GTRESETSEL => '0',
        GTRSVD => (others => '0'),
        GTRXRESET => s_gtrxreset,
        GTSOUTHREFCLK0 => '0',
        GTSOUTHREFCLK1 => '0',
        GTTXRESET => s_gttxreset,
        GTXRXN => lane_rx_i(lane_idx).n,
        GTXRXP => lane_rx_i(lane_idx).p,
        LOOPBACK => s_loopback,
        PCSRSVDIN => (others => '0'),
        PCSRSVDIN2 => (others => '0'),
        PMARSVDIN => (others => '0'),
        PMARSVDIN2 => (others => '0'),
        QPLLCLK => s_qpll_clock,
        QPLLREFCLK => s_qpll_refclock,
        RESETOVRD => '0',
        RX8B10BEN => coded_l_c,
        RXBUFRESET => s_rx_buf_reset,
        RXCDRFREQRESET => '0',
        RXCDRHOLD => s_rx_cdr_hold,
        RXCDROVRDEN => '0',
        RXCDRRESET => '0',
        RXCDRRESETRSV => '0',
        RXCHBONDEN => '0',
        RXCHBONDI => (others => '0'),
        RXCHBONDLEVEL => (others => '0'),
        RXCHBONDMASTER => '0',
        RXCHBONDSLAVE => '0',
        RXCOMMADETEN => coded_l_c,
        RXDDIEN => '0',
        RXDFEAGCHOLD => s_rx_eq(eq_dfe_agc_hold_c),
        RXDFEAGCOVRDEN => s_rx_eq(eq_dfe_agc_ovrden_c),
        RXDFECM1EN => '0',
        RXDFELFHOLD => s_rx_eq(eq_dfe_lf_hold_c),
        RXDFELFOVRDEN => s_rx_eq(eq_dfe_lf_ovrden_c),
        RXDFELPMRESET => s_rx_dfelpm_reset,
        RXDFETAP2HOLD => s_rx_eq(eq_dfe_tap_hold_c),
        RXDFETAP2OVRDEN => s_rx_eq(eq_dfe_tap_ovrden_c),
        RXDFETAP3HOLD => s_rx_eq(eq_dfe_tap_hold_c),
        RXDFETAP3OVRDEN => s_rx_eq(eq_dfe_tap_ovrden_c),
        RXDFETAP4HOLD => s_rx_eq(eq_dfe_tap_hold_c),
        RXDFETAP4OVRDEN => s_rx_eq(eq_dfe_tap_ovrden_c),
        RXDFETAP5HOLD => s_rx_eq(eq_dfe_tap_hold_c),
        RXDFETAP5OVRDEN => s_rx_eq(eq_dfe_tap_ovrden_c),
        RXDFEUTHOLD => s_rx_eq(eq_dfe_ut_hold_c),
        RXDFEUTOVRDEN => s_rx_eq(eq_dfe_ut_ovrden_c),
        RXDFEVPHOLD => s_rx_eq(eq_dfe_vp_hold_c),
        RXDFEVPOVRDEN => s_rx_eq(eq_dfe_vp_ovrden_c),
        RXDFEVSEN => '0',
        RXDFEXYDEN => '1',
        RXDFEXYDHOLD => '0',
        RXDFEXYDOVRDEN => '0',
        RXDLYBYPASS => '1',
        RXDLYEN => '0',
        RXDLYOVRDEN => '0',
        RXDLYSRESET => '0',
        RXELECIDLEMODE => rxelecidlemode_c,
        RXGEARBOXSLIP => '0',
        RXLPMEN => s_rx_lpm_en,
        RXLPMHFHOLD => s_rx_eq(eq_lpm_hf_hold_c),
        RXLPMHFOVRDEN => s_rx_eq(eq_lpm_hf_ovrden_c),
        RXLPMLFHOLD => s_rx_eq(eq_lpm_lf_hold_c),
        RXLPMLFKLOVRDEN => s_rx_eq(eq_lpm_lf_ovrden_c),
        RXMCOMMAALIGNEN => coded_l_c,
        RXMONITORSEL => s_rx_monitor_sel,
        RXOOBRESET => '0',
        RXOSHOLD => s_rx_eq(eq_os_hold_c),
        RXOSOVRDEN => s_rx_eq(eq_os_ovrden_c),
        RXOUTCLKSEL => "010",
        RXPCOMMAALIGNEN => coded_l_c,
        RXPCSRESET => '0',
        RXPD => s_rx_pd,
        RXPHALIGN => '0',
        RXPHALIGNEN => '0',
        RXPHDLYPD => '0',
        RXPHDLYRESET => '0',
        RXPHOVRDEN => '0',
        RXPMARESET => '0',
        RXPOLARITY => s_rx_polarity,
        RXPRBSCNTRESET => rx_s_i(lane_idx).prbs_error_reset,
        RXPRBSSEL => prbs_configure(rx_s_i(lane_idx).prbs_select),
        RXQPIEN => '0',
        RXRATE => (others => '0'),
        RXSLIDE => '0',
        RXSYSCLKSEL => "11",
        RXUSERRDY => s_rx_user_ready,
        RXUSRCLK => s_rx_clock,
        RXUSRCLK2 => s_rx_clock,
        SETERRSTATUS => '0',
        TSTIN => (others => '1'),
        TX8B10BBYPASS => s_tx_bypass,
        TX8B10BEN => coded_l_c,
        TXBUFDIFFCTRL => "100",
        TXCHARDISPMODE => s_tx_disp_mode,
        TXCHARDISPVAL => s_tx_disp_val,
        TXCHARISK => s_tx_charisk,
        TXCOMINIT => '0',
        TXCOMSAS => '0',
        TXCOMWAKE => '0',
        TXDATA => s_tx_data,
        TXDEEMPH => '0',
        TXDETECTRX => s_tx_detect_rx,
        TXDIFFCTRL => s_tx_diff_ctrl,
        TXDIFFPD => '0',
        TXDLYBYPASS => '1',
        TXDLYEN => '0',
        TXDLYHOLD => '0',
        TXDLYOVRDEN => '0',
        TXDLYSRESET => '0',
        TXDLYUPDOWN => '0',
        TXELECIDLE => s_tx_elec_idle,
        TXHEADER => (others => '0'),
        TXINHIBIT => s_tx_inhibit,
        TXMAINCURSOR => (others => '0'),
        TXMARGIN => (others => '0'),
        TXOUTCLKSEL => "010",
        TXPCSRESET => '0',
        TXPD => s_tx_pd,
        TXPDELECIDLEMODE => '0',
        TXPHALIGN => '0',
        TXPHALIGNEN => '0',
        TXPHDLYPD => '0',
        TXPHDLYRESET => '0',
        TXPHDLYTSTCLK => '0',
        TXPHINIT => '0',
        TXPHOVRDEN => '0',
        TXPISOPD => '0',
        TXPMARESET => '0',
        TXPOLARITY => s_tx_polarity,
        TXPOSTCURSOR => s_tx_postcursor,
        TXPOSTCURSORINV => '0',
        TXPRBSFORCEERR => tx_m_i(lane_idx).prbs_force_error,
        TXPRBSSEL => prbs_configure(tx_m_i(lane_idx).prbs_select),
        TXPRECURSOR => s_tx_precursor,
        TXPRECURSORINV => '0',
        TXQPIBIASEN => '0',
        TXQPISTRONGPDOWN => '0',
        TXQPIWEAKPUP => '0',
        TXRATE => (others => '0'),
        TXSEQUENCE => (others => '0'),
        TXSTARTSEQ => '0',
        TXSWING => '0',
        TXSYSCLKSEL => "11",
        TXUSERRDY => s_tx_user_ready,
        TXUSRCLK => s_tx_clock,
        TXUSRCLK2 => s_tx_clock
        );

  end generate;

end architecture;
