library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

library nsl_transceiver, nsl_math, nsl_data;
use nsl_data.bytestream.all;
use nsl_transceiver.lane.all;
use nsl_math.int_ext.all;

-- Divider tables, attributes and field encodings of the UltraScale+
-- GTH transceiver (GTHE4_COMMON, GTHE4_CHANNEL), UG576.
--
-- UG576 gives the dividers and the port encodings, and leaves the
-- attributes of the PLL loops, of the phase interpolators and of the
-- clock recovery to the vendor wizard. The values here come from that
-- wizard (gtwizard_ultrascale 1.7, Vivado 2024.2), which was run over
-- the range of each parameter for an XCAU15P-2: some 180
-- configurations, 9.8 to 16 GHz of quad PLL, 2 to 6.25 GHz of channel
-- PLL, 1.25 to 12.5 Gb/s, both data paths, with and without 8b/10b and
-- spread spectrum. They turn out to depend on a few quantities only,
-- the arguments of the functions below. Between two frequencies the
-- wizard was asked for and answered differently, the exact edge is
-- not known.
package transceiver_config_gthe4 is

  -- Types ------------------------------------------------------------
  -- CPLL multiplier divider types
  -- Refer to UG576 Table 2-9
  subtype M_t is natural range 1 to 2;
  subtype N2_t is natural range 1 to 5;
  subtype N1_t is natural range 4 to 5;
  subtype D_t is natural range 1 to 8;

  type pll_mult_div_t is
  record
    M  : M_t;
    N2 : N2_t;
    N1 : N1_t;
    D  : D_t;
  end record;

  -- GTHE4 data width type
  -- Internal width is internal to the GTHE4_CHANNEL primitive
  -- Interface is fabric-side width
  type data_width_t is
  record
    internal_width  : natural;
    interface_width : natural;
    int_data_width  : natural;
  end record;

  -- Loopback configuration, two bit vector
  subtype loopback_config_t is std_logic_vector(2 downto 0);

  -- Functions ---------------------------------------------------------

  -- Reference clock inputs of a channel or a common block, as named by
  -- nsl_transceiver.target.clock_id: the identifiers of the target
  -- index a vector of all the clock inputs the backend knows. The
  -- last one is the stable clock, which no PLL can take.
  constant refclk_vec_length_c : natural := 7;
  function build_refclk_vec(ids  : integer_vector;
                            clks : std_ulogic_vector)
    return std_ulogic_vector;

  -- CPLLREFCLKSEL or QPLL0REFCLKSEL for a target clock identifier,
  -- UG576 Table 2-7 and 2-8
  function refclk_sel (id : integer)
    return std_logic_vector;

  -- PLL multiplier and divider calculator. pll_vco_mhz is only a hint: the
  -- function picks the D / VCO combination closest to it that is valid for
  -- the line rate and reference clock
  function pll_mult_div_assign (line_rate_mhz : natural;
                                pll_vco_mhz   : natural;
                                ref_clk_mhz   : natural)
    return pll_mult_div_t;

  -- Quad PLL 0 -------------------------------------------------------
  -- A lane runs from the CPLL of its channel, whose VCO spans 2 to
  -- 6.25 GHz, or from QPLL0 of the common block of its quad, whose VCO
  -- spans 9.8 to 16.375 GHz (UG576 Table 2-12). The VCO the
  -- configuration aims for picks the PLL.
  --
  -- Two reasons to prefer the quad PLL: it makes the rates the CPLL
  -- cannot, and AMD only supports the CPLL of an UltraScale+ device
  -- along with the calibration block of its wizard (UG576, CPLL
  -- functional description, p45), which this library does not have.
  constant qpll0_vco_min_mhz_c : natural := 9800;
  constant qpll0_vco_max_mhz_c : natural := 16375;

  function is_qpll0 (target_vco_mhz : natural) return boolean;

  -- QPLL0CLKOUT_RATE is HALF: the PLL gives half its VCO frequency to
  -- the channels, which use both edges, so the line rate is VCO / D.
  type qpll0_config_t is
  record
    -- QPLL0_REFCLK_DIV, 1 to 4
    m : natural;
    -- QPLL0_FBDIV, 16 to 160
    n : natural;
    -- TXOUT_DIV and RXOUT_DIV
    d : D_t;
    vco_mhz : natural;
  end record;

  -- Dividers for a line rate, the VCO the closest to the target. A
  -- reference clock that is not a whole number of MHz is given
  -- rounded (156 for 156.25): the ratio is then the one a reference
  -- within half a MHz explains, provided only one does.
  function qpll0_config (line_rate_mbps : natural;
                         target_vco_mhz : natural;
                         ref_clk_mhz    : natural)
    return qpll0_config_t;

  -- Loop of QPLL0, attributes of GTHE4_COMMON, from its dividers.
  type qpll0_attributes_t is
  record
    cfg0    : std_logic_vector(15 downto 0);
    cfg2    : std_logic_vector(15 downto 0);
    cfg4    : std_logic_vector(15 downto 0);
    lpf     : std_logic_vector(9 downto 0);
    ppf_cfg : std_logic_vector(15 downto 0);
  end record;

  function qpll0_attributes (config : qpll0_config_t)
    return qpll0_attributes_t;

  -- Loop of the CPLL, attributes of GTHE4_CHANNEL.
  type cpll_attributes_t is
  record
    cfg0 : std_logic_vector(15 downto 0);
    cfg1 : std_logic_vector(15 downto 0);
    cfg2 : std_logic_vector(15 downto 0);
  end record;

  function cpll_attributes (vco_mhz : natural)
    return cpll_attributes_t;

  -- Attributes of the channel that follow the frequency of the clock
  -- its PLL gives it, the VCO frequency of the CPLL or half the one of
  -- QPLL0: clock multiplexer, phase interpolators.
  type pll_clock_attributes_t is
  record
    ch_hspmux      : std_logic_vector(15 downto 0);
    rxpi_cfg0      : std_logic_vector(15 downto 0);
    rxpi_cfg1      : std_logic_vector(15 downto 0);
    txpi_cfg       : std_logic_vector(15 downto 0);
    txpi_cfg3      : bit;
    txpi_cfg4      : bit;
    tx_pi_biasset  : natural;
    preiq_freq_bst : natural;
  end record;

  function pll_clock_attributes (clock_mhz : natural)
    return pll_clock_attributes_t;

  -- Receiver clock recovery. coded tells the line carries 8b/10b,
  -- spread_spectrum that the far end spreads its clock down to
  -- -5000 ppm. The references of both ends are taken within 200 ppm
  -- of each other, 600 ppm with spread spectrum, what the protocols
  -- that use it allow.
  type rxcdr_attributes_t is
  record
    cfg2      : std_logic_vector(15 downto 0);
    cfg2_gen2 : std_logic_vector(9 downto 0);
    cfg2_gen3 : std_logic_vector(15 downto 0);
    cfg3      : std_logic_vector(15 downto 0);
    cfg3_gen2 : std_logic_vector(5 downto 0);
    widemode  : std_logic_vector(1 downto 0);
  end record;

  -- The highest rates these settings are known for: the wizard
  -- ignores spread spectrum from 9 Gb/s on.
  constant line_rate_max_mbps_c : natural := 12500;
  constant spread_spectrum_line_rate_max_mbps_c : natural := 8000;

  function rxcdr_attributes (line_rate_mbps  : natural;
                             d               : natural;
                             data_width      : data_width_t;
                             coded           : boolean;
                             spread_spectrum : boolean)
    return rxcdr_attributes_t;

  -- TXPH_CFG, from the output divider and the internal data path.
  function txph_cfg (d          : natural;
                     data_width : data_width_t)
    return std_logic_vector;

  -- RX_CLK25_DIV / TX_CLK25_DIV: the reference clock divided down to
  -- at most 25 MHz.
  function clk25_div (ref_clk_mhz : natural) return natural;

  -- Driver -----------------------------------------------------------

  -- TXDIFFCTRL giving the swing the closest to swing_mv, in mV peak
  -- to peak differential, UG576 Table 3-35.
  function txdiffctrl (swing_mv : natural) return std_ulogic_vector;

  -- TXPOSTCURSOR giving the post-cursor emphasis the closest to
  -- emphasis_db, UG576 Table 3-35.
  function txpostcursor (emphasis_db : natural) return std_ulogic_vector;

  -- Synchronisation --------------------------------------------------

  -- Comma alignment and clock correction of 1000BASE-X, which SGMII
  -- and most 1.25 to 5 Gb/s links share: aligned on K28.5, corrected
  -- on the /I2/ idle ordered set, K28.5 D16.2.
  constant sync_1000base_x_c : sync_t := (
    comma_value => (0 => x"bc", others => x"00"),
    comma_mask => (0 => x"ff", others => x"00"),
    comma_k => "1000",
    comma_byte_count => 1,
    comma_negated => false,
    clock_correction_pattern => (0 => x"bc", 1 => x"50", others => x"00"),
    clock_correction_k => "1000",
    clock_correction_byte_count => 2,
    idle_pattern => (others => x"00"),
    idle_k => "0000",
    idle_byte_count => 0
    );

  -- Synchronisation patterns an 8b/10b lane runs with: its own, or
  -- those of 1000BASE-X when it has none at all (null_sync_c).
  function effective_sync (sync : sync_t) return sync_t;

  -- Whether the channel can be set up for those patterns.
  function sync_supported (sync : sync_t) return boolean;

  -- ALIGN_COMMA_WORD: the comma may come out on any byte, 1, or on
  -- even ones only, 2. The latter is for protocols whose ordered sets
  -- start there, which shows in a clock correction sequence that
  -- starts with the comma, as the one of 1000BASE-X does.
  function align_comma_word (sync : sync_t) return positive;

  -- CLK_COR_SEQ_<seq>_<index+1>, seq 1 or 2, matched after the 8b/10b
  -- decoder: bit 8 tells a control symbol, UG576 Figure 4-44. Bytes
  -- past the sequence, and every byte when there is none, get the
  -- value UG576 asks for while clock correction is disabled (Table
  -- 4-37).
  --
  -- The second sequence only serves 1000BASE-X: during its
  -- auto-negotiation the far end sends configuration ordered sets
  -- instead of idles, and the first half of one, K28.5 D21.5, is
  -- corrected on.
  function clk_cor_seq (sync  : sync_t;
                        seq   : positive;
                        index : natural)
    return std_logic_vector;

  function clk_cor_seq_2_use (sync : sync_t) return boolean;

  -- Elastic buffer of the receiver. With a clock correction sequence
  -- it adds and removes it to stay between cor_min_lat and
  -- cor_max_lat, in bytes; without one it only absorbs the phase
  -- between the recovered clock and the user one.
  type rxbuf_attributes_t is
  record
    -- RXBUF_ADDR_MODE
    addr_mode     : string(1 to 4);
    -- CLK_COR_MIN_LAT, CLK_COR_MAX_LAT
    cor_min_lat   : natural;
    cor_max_lat   : natural;
    -- RXBUF_THRESH_UNDFLW, _OVFLW, and whether they apply (_OVRD)
    thresh_undflw : natural;
    thresh_ovflw  : natural;
    thresh_ovrd   : boolean;
  end record;

  function rxbuf_attributes (data_width      : data_width_t;
                             sync            : sync_t;
                             spread_spectrum : boolean := false)
    return rxbuf_attributes_t;

  -- Ports ------------------------------------------------------------

  -- Loopback configuration function, see Table 2-36 UG576
  function loopback_configure (config : nsl_transceiver.lane.loopback_mode_t)
    return std_logic_vector;

  -- Pattern generator and checker selection for TXPRBSSEL /
  -- RXPRBSSEL, Table 3-25 UG576. PRBS_NONE is the channel's standard
  -- operating mode, where the pattern logic is out of the datapath.
  --
  -- A pattern this channel cannot produce is reported rather than
  -- quietly turned into another one: a lane configured for an order
  -- the primitive does not have would otherwise come up carrying a
  -- different pattern than the far end expects, which looks exactly
  -- like a line with a very high error rate.
  function prbs_configure (mode : nsl_transceiver.lane.prbs_mode_t)
    return std_logic_vector;

  -- Data width calculation, see Table 3-1 UG576. An 8b/10b lane has
  -- ten bits per byte on the internal data path, any other one eight.
  function determine_data_width (byte_count : natural;
                                 coded      : boolean := true)
    return data_width_t;

  -- Whether a lane of four bytes receives through the 2-byte internal
  -- data path of the channel: RXUSRCLK then runs at twice RXUSRCLK2
  -- (UG576 Table 4-48). It is for an 8b/10b lane that corrects its
  -- clock against a spread one.
  --
  -- A protocol that only sends its correction sequences between
  -- packets sends several in a row after a long one. The elastic
  -- buffer can remove them all, but with a 4-byte internal path it
  -- adds one sequence per group only, and the far end being slower,
  -- adding is what a spread clock asks for. USB 3 at -5000 ppm drifts
  -- by 5.3 symbols in a data packet, where a sequence gives two. With
  -- a 2-byte path the buffer adds one for each sequence of a group.
  -- UG576 does not tell; this was measured on the simulation model of
  -- the channel (Vivado 2024.2).
  --
  -- Above rx_half_path_line_rate_max_mbps_c the channel needs its
  -- 4-byte path (UG576 page 318).
  constant rx_half_path_line_rate_max_mbps_c : natural := 8000;

  function rx_half_path (byte_count      : natural;
                         sync            : sync_t;
                         line_rate_mbps  : natural;
                         spread_spectrum : boolean)
    return boolean;

  -- Data width of the receiver, from the one of the lane.
  function rx_data_width (data_width : data_width_t;
                          half_path  : boolean)
    return data_width_t;

  -- Transmit clocks. TXOUTCLK comes from the programmable divider
  -- (TXOUTCLKSEL = "101"), and BUFG_GT buffers, which divide by 1 to 8,
  -- make the clocks of the lane from it. It runs at the clock of the
  -- channel interface, or at twice that, when
  -- - the words of the lane are half the interface, so that both
  --   clocks are needed;
  -- - the receiver needs a clock twice as fast, see rx_half_path;
  -- - the divider has no ratio for the interface clock itself.
  function out_clock_multiple (d            : natural;
                               data_width   : data_width_t;
                               byte_count   : natural;
                               rx_half_path : boolean := false)
    return positive;

  -- TX_PROGDIV_CFG giving a TXOUTCLK of multiple times the interface
  -- clock. Checks the result against the ratios of the divider, UG576
  -- Table 3-30.
  function prog_div_assign (d          : natural;
                            data_width : data_width_t;
                            multiple   : positive)
    return real;

  -- BUFG_GT DIV value (divider - 1) for one of those clocks.
  -- ratio = interface width / width of the words on that clock,
  -- divider = multiple / ratio, 1 to 8
  function bufg_gt_div_assign (ratio    : real;
                               multiple : positive)
    return std_logic_vector;

end package;

package body transceiver_config_gthe4 is

  function build_refclk_vec(ids  : integer_vector;
                            clks : std_ulogic_vector)
    return std_ulogic_vector
  is
    variable v : std_ulogic_vector(0 to refclk_vec_length_c-1) := (others => '0');
  begin
    -- The two vectors match by position: a positional aggregate of
    -- integer_vector starts at integer'low.
    for i in 0 to ids'length-1 loop
      v(ids(ids'low + i)) := clks(clks'low + i);
    end loop;
    return v;
  end function;

  function refclk_sel(id : integer)
    return std_logic_vector
  is
  begin
    assert id >= 0 and id <= 5
      report "transceiver_cluster/gthe4: the PLL takes a gtrefclk, gtnorthrefclk or gtsouthrefclk"
      severity failure;
    return std_logic_vector(to_unsigned(id + 1, 3));
  end function;

  function pll_mult_div_assign (line_rate_mhz : natural;
                                pll_vco_mhz   : natural;
                                ref_clk_mhz   : natural)
    return pll_mult_div_t
  is
    variable ratio      : real;
    variable pll_config : pll_mult_div_t;

    variable cand_d     : natural;
    variable cand_vco   : real;
    variable cand_ratio : real;
    variable best_d     : natural := 0;
    variable best_ratio : real    := 0.0;
    variable best_diff  : real    := 1.0e12;

    -- Returns the matching entry of the valid VCO to reference clock ratios
    -- (UG576 Table 2-9), or 0.0 if the ratio is not achievable
    function snap_ratio (r : real) return real is
      type real_array_t is array (natural range <>) of real;
      constant valid_c : real_array_t := (2.0, 2.5, 4.0, 5.0, 6.0, 7.5, 8.0, 10.0, 12.0, 12.5, 15.0, 16.0, 20.0, 25.0);
    begin
      for i in valid_c'range loop
        if abs(r - valid_c(i)) < 0.0001 then
          return valid_c(i);
        end if;
      end loop;
      return 0.0;
    end function;
  begin  -- function pll_mult_div_assign
    -- pll_vco_mhz is only a hint. line rate = 2 * VCO / D, so every D in
    -- 1, 2, 4, 8 gives a candidate VCO of line_rate * D / 2. A candidate is
    -- usable if it is within the CPLL range (2.0GHz to 6.25GHz) and is an
    -- achievable multiple of the reference clock. Of the usable candidates,
    -- the one closest to the hint is chosen (the lowest D on a tie).
    for i in 0 to 3 loop
      cand_d     := 2 ** i;
      cand_vco   := real(line_rate_mhz) * real(cand_d) / 2.0;
      cand_ratio := snap_ratio(cand_vco / real(ref_clk_mhz));

      if cand_vco >= 2000.0 and cand_vco <= 6250.0 and cand_ratio /= 0.0 then
        if abs(cand_vco - real(pll_vco_mhz)) < best_diff then
          best_diff  := abs(cand_vco - real(pll_vco_mhz));
          best_d     := cand_d;
          best_ratio := cand_ratio;
        end if;
      end if;
    end loop;

    assert best_d /= 0
      report "transceiver_cluster/gthe4: No valid CPLL configuration for line rate " & integer'image(line_rate_mhz)
             & " Mbps with reference clock " & integer'image(ref_clk_mhz)
             & " MHz: need line_rate * D / 2 (D = 1, 2, 4 or 8) within 2000 to 6250 MHz and equal to ref_clk * 2, 2.5, 4, 5, 6, 7.5, 8, 10, 12, 12.5, 15, 16, 20 or 25"
      severity failure;

    pll_config.D := best_d;
    ratio        := best_ratio;

    -- Assign M, N2, and N1
    if ratio = 2.0 then
      pll_config.M  := 2;
      pll_config.N2 := 1;
      pll_config.N1 := 4;

    elsif ratio = 2.5 then
      pll_config.M  := 2;
      pll_config.N2 := 1;
      pll_config.N1 := 5;

    elsif ratio = 4.0 then
      pll_config.M  := 1;
      pll_config.N2 := 1;
      pll_config.N1 := 4;

    elsif ratio = 5.0 then
      pll_config.M  := 1;
      pll_config.N2 := 1;
      pll_config.N1 := 5;

    elsif ratio = 6.0 then
      pll_config.M  := 2;
      pll_config.N2 := 3;
      pll_config.N1 := 4;

    elsif ratio = 7.5 then
      pll_config.M  := 2;
      pll_config.N2 := 3;
      pll_config.N1 := 5;

    elsif ratio = 8.0 then
      pll_config.M  := 1;
      pll_config.N2 := 2;
      pll_config.N1 := 4;

    elsif ratio = 10.0 then
      pll_config.M  := 1;
      pll_config.N2 := 2;
      pll_config.N1 := 5;

    elsif ratio = 12.0 then
      pll_config.M  := 1;
      pll_config.N2 := 3;
      pll_config.N1 := 4;

    elsif ratio = 12.5 then
      pll_config.M  := 2;
      pll_config.N2 := 5;
      pll_config.N1 := 5;

    elsif ratio = 15.0 then
      pll_config.M  := 1;
      pll_config.N2 := 3;
      pll_config.N1 := 5;

    elsif ratio = 16.0 then
      pll_config.M  := 1;
      pll_config.N2 := 4;
      pll_config.N1 := 4;

    elsif ratio = 20.0 then
      pll_config.M  := 1;
      pll_config.N2 := 5;
      pll_config.N1 := 4;

    elsif ratio = 25.0 then
      pll_config.M  := 1;
      pll_config.N2 := 5;
      pll_config.N1 := 5;

    end if;

    return pll_config;
  end function;

  function is_qpll0 (target_vco_mhz : natural) return boolean
  is
  begin
    return target_vco_mhz >= qpll0_vco_min_mhz_c;
  end function;

  function qpll0_config (line_rate_mbps : natural;
                         target_vco_mhz : natural;
                         ref_clk_mhz    : natural)
    return qpll0_config_t
  is
    variable best  : qpll0_config_t := (m => 1, n => 16, d => 1, vco_mhz => 0);
    variable found : boolean := false;
    variable d_v, vco_v, n_v, error_v : natural;
    variable distance_v, best_distance_v, best_error_v : natural := 0;
  begin
    for d_l2 in 0 to 3 loop
      d_v := 2 ** d_l2;
      vco_v := line_rate_mbps * d_v;

      if vco_v >= qpll0_vco_min_mhz_c and vco_v <= qpll0_vco_max_mhz_c then
        for m in 1 to 4 loop
          n_v := (vco_v * m + ref_clk_mhz / 2) / ref_clk_mhz;
          -- How far N / M is from the ratio asked for, as an error of
          -- the reference clock: this many 1/N of a MHz.
          error_v := abs(vco_v * m - n_v * ref_clk_mhz);
          distance_v := abs(vco_v - target_vco_mhz);

          -- Past N = reference, the next value of N stands for a
          -- reference less than 1 MHz away: a rounded one cannot tell
          -- which of the two is right.
          if n_v >= 16 and n_v <= 160
            and (error_v = 0 or (2 * error_v <= n_v and n_v < ref_clk_mhz))
            and (not found
                 or distance_v < best_distance_v
                 or (distance_v = best_distance_v and error_v = 0 and best_error_v /= 0)) then
            best := (m => m, n => n_v, d => d_v, vco_mhz => vco_v);
            best_distance_v := distance_v;
            best_error_v := error_v;
            found := true;
          end if;
        end loop;
      end if;
    end loop;

    assert found
      report "transceiver_cluster/gthe4: QPLL0 cannot make " & natural'image(line_rate_mbps)
             & " Mbps from " & natural'image(ref_clk_mhz) & " MHz: need line_rate * D"
             & " (D = 1, 2, 4 or 8) within 9800 to 16375 MHz and equal to ref_clk * N / M,"
             & " N from 16 to 160, M from 1 to 4"
      severity failure;

    return best;
  end function;

  function qpll0_attributes (config : qpll0_config_t)
    return qpll0_attributes_t
  is
    variable ret : qpll0_attributes_t;
  begin
    ret.cfg0 := x"331c";

    if config.vco_mhz < 11000 then
      ret.cfg4 := x"0003";
      ret.ppf_cfg := x"0600";
    elsif config.vco_mhz < 13000 then
      ret.cfg4 := x"0004";
      ret.ppf_cfg := x"0800";
    elsif config.vco_mhz < 15000 then
      ret.cfg4 := x"0004";
      ret.ppf_cfg := x"0900";
    else
      ret.cfg4 := x"0045";
      ret.ppf_cfg := x"0f00";
    end if;

    -- The loop filter follows the feedback divider as well.
    if config.vco_mhz < 11000 then
      if config.n < 32 then
        ret.cfg2 := x"87c1";
        ret.lpf := "1001111111";
      elsif config.n <= 50 then
        ret.cfg2 := x"87c1";
        ret.lpf := "1101111111";
      elsif config.n <= 64 then
        ret.cfg2 := x"87c0";
        ret.lpf := "1000111111";
      elsif config.n <= 84 then
        ret.cfg2 := x"87c3";
        ret.lpf := "1000011111";
      else
        ret.cfg2 := x"87c0";
        ret.lpf := "1000011111";
      end if;
    elsif config.vco_mhz <= 14000 then
      if config.n <= 50 then
        ret.cfg2 := x"87c1";
        ret.lpf := "1101111111";
      elsif config.n <= 64 then
        ret.cfg2 := x"87c1";
        ret.lpf := "1100111111";
      else
        ret.cfg2 := x"87c3";
        ret.lpf := "1000011111";
      end if;
    elsif config.vco_mhz >= 15000 and config.n <= 64 then
      ret.cfg0 := x"333c";
      ret.cfg2 := x"87c0";
      ret.lpf := "1100011101";
    else
      ret.cfg2 := x"87c1";
      ret.lpf := "1101111111";
    end if;

    return ret;
  end function;

  function cpll_attributes (vco_mhz : natural)
    return cpll_attributes_t
  is
  begin
    if vco_mhz <= 3000 then
      return (cfg0 => x"01fa", cfg1 => x"0023", cfg2 => x"0002");
    elsif vco_mhz <= 4000 then
      return (cfg0 => x"0ffa", cfg1 => x"0021", cfg2 => x"0202");
    else
      return (cfg0 => x"03fe", cfg1 => x"0021", cfg2 => x"0203");
    end if;
  end function;

  function pll_clock_attributes (clock_mhz : natural)
    return pll_clock_attributes_t
  is
    variable ret : pll_clock_attributes_t;
  begin
    if clock_mhz < 3500 then
      ret.ch_hspmux := x"3c3c";
      ret.rxpi_cfg1 := x"00fd";
      ret.txpi_cfg := x"03df";
      ret.txpi_cfg3 := '1';
      ret.tx_pi_biasset := 0;
      ret.preiq_freq_bst := 0;
      if clock_mhz < 2500 then
        ret.rxpi_cfg0 := x"3300";
        ret.txpi_cfg4 := '1';
      elsif clock_mhz < 3000 then
        ret.rxpi_cfg0 := x"1300";
        ret.txpi_cfg4 := '1';
      else
        ret.rxpi_cfg0 := x"0200";
        ret.txpi_cfg4 := '0';
      end if;

    elsif clock_mhz < 5500 then
      ret.ch_hspmux := x"2424";
      ret.txpi_cfg := x"0054";
      ret.tx_pi_biasset := 1;
      ret.preiq_freq_bst := 0;
      if clock_mhz < 4000 then
        ret.rxpi_cfg0 := x"2202";
        ret.rxpi_cfg1 := x"0045";
        ret.txpi_cfg3 := '1';
        ret.txpi_cfg4 := '0';
      elsif clock_mhz < 4500 then
        ret.rxpi_cfg0 := x"2102";
        ret.rxpi_cfg1 := x"0045";
        ret.txpi_cfg3 := '0';
        ret.txpi_cfg4 := '1';
      elsif clock_mhz <= 5000 then
        ret.rxpi_cfg0 := x"0102";
        ret.rxpi_cfg1 := x"0015";
        ret.txpi_cfg3 := '0';
        ret.txpi_cfg4 := '1';
      else
        ret.rxpi_cfg0 := x"0002";
        ret.rxpi_cfg1 := x"0015";
        ret.txpi_cfg3 := '0';
        ret.txpi_cfg4 := '0';
      end if;

    else
      ret.ch_hspmux := x"4444";
      ret.rxpi_cfg1 := x"0000";
      ret.txpi_cfg := x"0000";
      ret.tx_pi_biasset := 2;
      ret.preiq_freq_bst := 1;
      if clock_mhz < 6500 then
        ret.rxpi_cfg0 := x"2004";
        ret.txpi_cfg3 := '1';
        ret.txpi_cfg4 := '0';
        if clock_mhz < 6000 then
          ret.preiq_freq_bst := 0;
        end if;
      elsif clock_mhz <= 7000 then
        ret.rxpi_cfg0 := x"0104";
        ret.txpi_cfg3 := '0';
        ret.txpi_cfg4 := '1';
      else
        ret.rxpi_cfg0 := x"0004";
        ret.txpi_cfg3 := '0';
        ret.txpi_cfg4 := '0';
        if clock_mhz >= 7500 then
          ret.ch_hspmux := x"6868";
          ret.tx_pi_biasset := 3;
        end if;
      end if;
    end if;

    return ret;
  end function;

  function rxcdr_attributes (line_rate_mbps  : natural;
                             d               : natural;
                             data_width      : data_width_t;
                             coded           : boolean;
                             spread_spectrum : boolean)
    return rxcdr_attributes_t
  is
    variable ret : rxcdr_attributes_t;
    variable cfg2_v, first_v : unsigned(15 downto 0);
    variable d_l2_v : natural range 0 to 3;
  begin
    assert line_rate_mbps <= line_rate_max_mbps_c
      report "transceiver_cluster/gthe4: no receiver clock recovery setting known for "
             & natural'image(line_rate_mbps) & " Mbps"
      severity failure;
    assert not spread_spectrum or line_rate_mbps <= spread_spectrum_line_rate_max_mbps_c
      report "transceiver_cluster/gthe4: no receiver clock recovery setting known for "
             & natural'image(line_rate_mbps) & " Mbps with spread spectrum"
      severity failure;

    case d is
      when 1 => d_l2_v := 0;
      when 2 => d_l2_v := 1;
      when 4 => d_l2_v := 2;
      when others => d_l2_v := 3;
    end case;

    if spread_spectrum and data_width.int_data_width = 0 then
      -- The 16 and 20-bit data path has values of its own to track a
      -- spread clock. Only the first of the three fields is in use
      -- out of PCI Express.
      case d_l2_v is
        when 0 =>
          first_v := x"01c4";
          cfg2_v := x"0244";
        when 1 =>
          first_v := x"01b4";
          cfg2_v := x"0234";
        when 2 =>
          first_v := x"01a3";
          cfg2_v := x"0223";
        when others =>
          first_v := x"0193";
          cfg2_v := x"0213";
      end case;
    else
      -- Bits 7 downto 4 go one step down per doubling of the output
      -- divider, and two more for a spread clock. One less in the
      -- last digit is for references 600 ppm apart.
      if coded and data_width.int_data_width /= 0 then
        cfg2_v := x"0265";
      else
        cfg2_v := x"0269";
      end if;
      cfg2_v := cfg2_v - shift_left(to_unsigned(d_l2_v, 16), 4);
      if spread_spectrum then
        cfg2_v := cfg2_v - 16#21#;
      end if;
      first_v := cfg2_v;
    end if;

    ret.cfg2 := std_logic_vector(first_v);
    ret.cfg2_gen2 := std_logic_vector(cfg2_v(9 downto 0));
    ret.cfg2_gen3 := std_logic_vector(cfg2_v);

    ret.cfg3 := x"0012";
    ret.widemode := "00";
    if line_rate_mbps > 10000 then
      ret.widemode := "01";
      if coded then
        ret.cfg3 := x"0018";
      else
        ret.cfg3 := x"0010";
      end if;
    end if;
    ret.cfg3_gen2 := ret.cfg3(5 downto 0);

    return ret;
  end function;

  function txph_cfg (d          : natural;
                     data_width : data_width_t)
    return std_logic_vector
  is
    constant fast_c : std_logic_vector(15 downto 0) := x"0323";
    constant slow_c : std_logic_vector(15 downto 0) := x"0723";
  begin
    -- The internal data path takes 40 bits per cycle, or 20: the fast
    -- setting is for what one of 20 bits moves at a divider of 2.
    if data_width.int_data_width = 0 then
      if d <= 2 then
        return fast_c;
      end if;
    elsif d = 1 then
      return fast_c;
    end if;
    return slow_c;
  end function;

  function clk25_div (ref_clk_mhz : natural) return natural
  is
  begin
    return (ref_clk_mhz + 24) / 25;
  end function;

  type millivolt_vector is array (natural range <>) of natural;
  type real_vector_t is array (natural range <>) of real;

  function txdiffctrl (swing_mv : natural) return std_ulogic_vector
  is
    -- TXDIFFCTRL[4:1], UG576 Table 3-35; bit 0 has no effect.
    constant swings_c : millivolt_vector(0 to 15) := (
      134, 199, 265, 330, 396, 460, 523, 587,
      647, 707, 765, 822, 873, 921, 963, 1000);
    variable best_v : natural range 0 to 15 := 0;
  begin
    for i in swings_c'range loop
      if abs(swings_c(i) - swing_mv) < abs(swings_c(best_v) - swing_mv) then
        best_v := i;
      end if;
    end loop;
    return std_ulogic_vector(to_unsigned(best_v * 2, 5));
  end function;

  function txpostcursor (emphasis_db : natural) return std_ulogic_vector
  is
    -- UG576 Table 3-35.
    constant emphasis_c : real_vector_t(0 to 31) := (
       0.00,  0.22,  0.45,  0.68,  0.92,  1.16,  1.41,  1.67,
       1.94,  2.21,  2.50,  2.79,  3.10,  3.41,  3.74,  4.08,
       4.44,  4.81,  5.19,  5.60,  6.02,  6.47,  6.94,  7.43,
       7.96,  8.52,  9.12,  9.76, 10.46, 11.21, 12.04, 12.96);
    variable best_v : natural range 0 to 31 := 0;
  begin
    for i in emphasis_c'range loop
      if abs(emphasis_c(i) - real(emphasis_db)) < abs(emphasis_c(best_v) - real(emphasis_db)) then
        best_v := i;
      end if;
    end loop;
    return std_ulogic_vector(to_unsigned(best_v, 5));
  end function;

  function effective_sync (sync : sync_t) return sync_t
  is
  begin
    if sync.comma_byte_count = 0 and sync.clock_correction_byte_count = 0 then
      return sync_1000base_x_c;
    end if;
    return sync;
  end function;

  function sync_supported (sync : sync_t) return boolean
  is
    constant sync_c : sync_t := effective_sync(sync);
  begin
    -- The channel compares the ten bits of one K28.5.
    return sync_c.comma_byte_count = 1
      and sync_c.comma_k(0) = '1'
      and sync_c.comma_value(0) = x"bc"
      and not sync_c.comma_negated
      and (sync_c.clock_correction_byte_count = 0
           or sync_c.clock_correction_byte_count = 1
           or sync_c.clock_correction_byte_count = 2
           or sync_c.clock_correction_byte_count = 4)
      and sync_c.idle_byte_count = 0;
  end function;

  function align_comma_word (sync : sync_t) return positive
  is
  begin
    if sync.clock_correction_byte_count >= 2
      and sync.clock_correction_k(0) = '1'
      and sync.clock_correction_pattern(0) = sync.comma_value(0) then
      return 2;
    end if;
    return 1;
  end function;

  function clk_cor_seq_2_use (sync : sync_t) return boolean
  is
  begin
    return sync.clock_correction_byte_count = 2
      and sync.clock_correction_pattern(0) = x"bc"
      and sync.clock_correction_pattern(1) = x"50"
      and sync.clock_correction_k(0 to 1) = "10";
  end function;

  function clk_cor_seq (sync  : sync_t;
                        seq   : positive;
                        index : natural)
    return std_logic_vector
  is
    variable ret : std_logic_vector(9 downto 0) := "0100000000";
  begin
    if seq = 1 then
      if index < sync.clock_correction_byte_count then
        ret(9) := '0';
        ret(8) := sync.clock_correction_k(index);
        ret(7 downto 0) := std_logic_vector(sync.clock_correction_pattern(index));
      end if;
    elsif clk_cor_seq_2_use(sync) then
      case index is
        when 0 => ret := "0110111100";
        when 1 => ret := "0010110101";
        when others => null;
      end case;
    end if;
    return ret;
  end function;

  function rxbuf_attributes (data_width      : data_width_t;
                             sync            : sync_t;
                             spread_spectrum : boolean := false)
    return rxbuf_attributes_t
  is
    variable ret : rxbuf_attributes_t;
    -- Bytes per cycle of the internal data path.
    variable bytes_v : natural;
  begin
    if data_width.int_data_width = 0 then
      bytes_v := 2;
    else
      bytes_v := 4;
    end if;

    if sync.clock_correction_byte_count = 0 then
      ret.addr_mode := "FAST";
      ret.thresh_ovrd := true;
      if bytes_v = 2 then
        ret.cor_min_lat := 4;
        ret.cor_max_lat := 6;
        ret.thresh_undflw := 1;
        ret.thresh_ovflw := 61;
      else
        ret.cor_min_lat := 8;
        ret.cor_max_lat := 12;
        ret.thresh_undflw := 3;
        ret.thresh_ovflw := 57;
      end if;
    else
      ret.addr_mode := "FULL";
      ret.thresh_ovrd := false;
      ret.thresh_undflw := 4;
      ret.thresh_ovflw := 0;
      -- A multiple of ALIGN_COMMA_WORD.
      ret.cor_min_lat := 6 * bytes_v - 1;
      if align_comma_word(sync) /= 1 then
        ret.cor_min_lat := 6 * bytes_v;
      end if;
      ret.cor_max_lat := ret.cor_min_lat + sync.clock_correction_byte_count + bytes_v - 1;

      if spread_spectrum and bytes_v = 2 then
        -- Not the 11 to 15 of the wizard, nor the 13 to 16 AMD has in
        -- its own USB 3 PHY: the buffer ran empty at -5000 ppm during
        -- a train of packets of 1056 symbols on the simulation model,
        -- with the sequences only between packets.
        -- 16 to 20 still lost one packet in a hundred at -5250 ppm.
        ret.cor_min_lat := 18;
        ret.cor_max_lat := 22;
      end if;
    end if;

    return ret;
  end function;

  function loopback_configure (config : nsl_transceiver.lane.loopback_mode_t)
    return std_logic_vector
  is
    variable return_val : std_logic_vector(2 downto 0) := (others => '0');
  begin
    case config is
      when nsl_transceiver.lane.LOOPBACK_NONE         => return_val := "000";
      when nsl_transceiver.lane.LOOPBACK_NEAR_END_PMA => return_val := "010";
      when nsl_transceiver.lane.LOOPBACK_NEAR_END_PCS => return_val := "001";
      when nsl_transceiver.lane.LOOPBACK_FAR_END_PMA  => return_val := "100";
      when nsl_transceiver.lane.LOOPBACK_FAR_END_PCS  => return_val := "110";
    end case;
    return return_val;
  end function;

  function prbs_configure (mode : nsl_transceiver.lane.prbs_mode_t)
    return std_logic_vector
  is
    variable return_val : std_logic_vector(3 downto 0) := (others => '0');
  begin
    case mode is
      when nsl_transceiver.lane.PRBS_NONE => return_val := "0000";
      when nsl_transceiver.lane.PRBS_7    => return_val := "0001";
      when nsl_transceiver.lane.PRBS_9    => return_val := "0010";
      when nsl_transceiver.lane.PRBS_15   => return_val := "0011";
      when nsl_transceiver.lane.PRBS_23   => return_val := "0100";
      when nsl_transceiver.lane.PRBS_31   => return_val := "0101";
    end case;
    return return_val;
  end function;

  function determine_data_width (byte_count : natural;
                                 coded      : boolean := true)
    return data_width_t
  is
    variable return_val : data_width_t;
  begin
    if byte_count <= 2 then
      return_val.interface_width := 16;
      return_val.int_data_width  := 0;
    elsif byte_count <= 4 then
      return_val.interface_width := 32;
      return_val.int_data_width  := 1;
    elsif byte_count <= 8 then
      return_val.interface_width := 64;
      return_val.int_data_width  := 1;
    end if;

    if coded then
      return_val.internal_width := return_val.interface_width / 8 * 10;
    else
      return_val.internal_width := return_val.interface_width;
    end if;
    return return_val;
  end function;

  function rx_half_path (byte_count      : natural;
                         sync            : sync_t;
                         line_rate_mbps  : natural;
                         spread_spectrum : boolean)
    return boolean
  is
  begin
    return spread_spectrum
      and byte_count = 4
      and sync.clock_correction_byte_count /= 0
      and line_rate_mbps <= rx_half_path_line_rate_max_mbps_c;
  end function;

  function rx_data_width (data_width : data_width_t;
                          half_path  : boolean)
    return data_width_t
  is
    variable ret : data_width_t := data_width;
  begin
    if half_path then
      ret.int_data_width := 0;
    end if;
    return ret;
  end function;

  -- The clock of the PLL runs at line_rate * d / 2, the one of the
  -- interface at line_rate / internal_width.
  function prog_div_ratio (d          : natural;
                           data_width : data_width_t;
                           multiple   : positive)
    return real
  is
  begin
    return real(d * data_width.internal_width) / real(2 * multiple);
  end function;

  function prog_div_is_legal (ratio : real) return boolean
  is
    type real_array_t is array (natural range <>) of real;
    constant valid_c : real_array_t := (4.0, 5.0, 8.0, 10.0, 16.0, 16.5, 20.0, 32.0, 33.0, 40.0, 64.0, 66.0, 80.0, 100.0);
  begin
    for i in valid_c'range loop
      if abs(ratio - valid_c(i)) < 0.001 then
        return true;
      end if;
    end loop;
    return false;
  end function;

  function out_clock_multiple (d            : natural;
                               data_width   : data_width_t;
                               byte_count   : natural;
                               rx_half_path : boolean := false)
    return positive
  is
  begin
    if byte_count * 8 < data_width.interface_width
      or rx_half_path
      or not prog_div_is_legal(prog_div_ratio(d, data_width, 1)) then
      return 2;
    end if;
    return 1;
  end function;

  function prog_div_assign (d          : natural;
                            data_width : data_width_t;
                            multiple   : positive)
    return real
  is
    constant prog_div_c : real := prog_div_ratio(d, data_width, multiple);
  begin
    assert prog_div_is_legal(prog_div_c)
      report "transceiver_cluster/gthe4: Invalid PROGDIV value " & real'image(prog_div_c)
             & ", valid values are 4, 5, 8, 10, 16, 16.5, 20, 32, 33, 40, 64, 66, 80, or 100"
      severity failure;

    return prog_div_c;
  end function;

  function bufg_gt_div_assign (ratio    : real;
                               multiple : positive)
    return std_logic_vector
  is
    constant div_c : real := real(multiple) / ratio;
    variable div_i : integer;
  begin
    div_i := integer(div_c);

    assert abs(div_c - real(div_i)) < 0.001 and div_i >= 1 and div_i <= 8
      report "transceiver_cluster/gthe4: Interface to user width ratio " & real'image(ratio)
             & " requires BUFG_GT divider " & real'image(div_c) & ", must be an integer from 1 to 8"
      severity failure;

    -- BUFG_GT DIV encodes divider - 1
    return std_logic_vector(to_unsigned(div_i - 1, 3));
  end function;

end package body;
