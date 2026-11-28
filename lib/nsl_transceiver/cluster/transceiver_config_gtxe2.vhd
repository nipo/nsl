library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_transceiver, nsl_math;
use nsl_transceiver.lane.all;
use nsl_math.int_ext.all;

-- Divider tables and field encodings of the 7 series GTX transceiver
-- (GTXE2_COMMON, GTXE2_CHANNEL), UG476.
--
-- Lanes run from the quad PLL of the common block. Its VCO runs at
-- the reference clock times N / M, in one of two bands, and a lane's
-- line rate is the VCO frequency divided by the output divider D of
-- the channel.
--
-- Only the output dividers of 1 and 2 are supported: the receiver CDR
-- setting depends on the divider and on the rate, and the values here
-- are those the vendor configures for them, 3.75 to 6.25 Gb/s with a
-- divider of 2 and 5.93 to 12.5 Gb/s with a divider of 1, depending on
-- the speed grade.
package transceiver_config_gtxe2 is

  -- Quad PLL settings, see UG476, table 2-16 and 2-17.
  type qpll_config_t is
  record
    -- Feedback divider, as a ratio and as programmed
    n : natural;
    fbdiv : bit_vector(9 downto 0);
    fbdiv_ratio : bit;
    -- Reference divider
    m : natural;
    -- Output divider of the channels
    d : natural;
    -- QPLL_CFG, whose bit 6 selects the VCO band
    cfg : bit_vector(26 downto 0);
    vco_mhz : natural;
  end record;

  -- Settings giving line_rate_mbps exactly from ref_clock_mhz, the
  -- VCO the closest to target_vco_mhz, any when zero. A rate the
  -- dividers cannot reach is an elaboration failure.
  function qpll_config(line_rate_mbps : natural;
                       ref_clock_mhz : natural;
                       target_vco_mhz : natural)
    return qpll_config_t;

  -- RXCDR_CFG for an output divider, UG476 table 4-15.
  function rxcdr_cfg(d : natural) return bit_vector;

  -- RX_CLK25_DIV / TX_CLK25_DIV: the reference clock divided down to
  -- 25 MHz or less.
  function clk25_div(ref_clock_mhz : natural) return natural;

  -- Reference clock inputs of the common block, as named by
  -- nsl_transceiver.target.clock_id: the identifiers of the target
  -- index a vector of all the clock inputs the backend knows.
  constant refclk_vec_length_c : natural := 8;
  function build_refclk_vec(ids : integer_vector;
                            clks : std_ulogic_vector)
    return std_ulogic_vector;

  -- QPLLREFCLKSEL for a target clock identifier.
  function qpll_refclk_sel(id : integer) return std_logic_vector;

  -- LOOPBACK port, UG476 table 2-37.
  function loopback_configure(config : loopback_mode_t)
    return std_ulogic_vector;

  -- TXPRBSSEL / RXPRBSSEL, UG476 tables 3-27 and 4-30. The channel has
  -- no order 9 pattern: selecting it is reported in simulation and
  -- leaves the pattern logic out of the datapath, as PRBS_NONE does.
  function prbs_configure(mode : prbs_mode_t)
    return std_logic_vector;

end package;

package body transceiver_config_gtxe2 is

  type natural_vector is array (natural range <>) of natural;
  constant fbdiv_ratios_c : natural_vector := (16, 20, 32, 40, 64, 66, 80, 100);

  function fbdiv_encoding(n : natural) return bit_vector
  is
  begin
    case n is
      when 16 => return "0000100000";
      when 20 => return "0000110000";
      when 32 => return "0001100000";
      when 40 => return "0010000000";
      when 64 => return "0011100000";
      when 66 => return "0101000000";
      when 80 => return "0100100000";
      when others => return "0101110000";
    end case;
  end function;

  -- Lower band 5.93 to 8.0 GHz, upper band 9.8 to 12.5 GHz.
  function vco_in_band(vco_mhz : natural) return boolean
  is
  begin
    return (vco_mhz >= 5930 and vco_mhz <= 8000)
      or (vco_mhz >= 9800 and vco_mhz <= 12500);
  end function;

  function qpll_config(line_rate_mbps : natural;
                       ref_clock_mhz : natural;
                       target_vco_mhz : natural)
    return qpll_config_t
  is
    variable ret : qpll_config_t;
    variable found : boolean := false;
    variable vco_v, best_distance_v, distance_v : natural;
  begin
    ret.n := 80;
    ret.m := 1;
    ret.d := 1;
    ret.vco_mhz := 0;
    best_distance_v := natural'high;

    for d in 1 to 2 loop
      for m in 1 to 4 loop
        for i in fbdiv_ratios_c'range loop
          -- The VCO runs at line_rate_mbps * d, which has to be the
          -- reference times N / M exactly.
          vco_v := line_rate_mbps * d;
          if ref_clock_mhz * fbdiv_ratios_c(i) = vco_v * m
            and vco_in_band(vco_v) then
            if target_vco_mhz = 0 then
              distance_v := 0;
            elsif vco_v > target_vco_mhz then
              distance_v := vco_v - target_vco_mhz;
            else
              distance_v := target_vco_mhz - vco_v;
            end if;
            if not found or distance_v < best_distance_v then
              found := true;
              best_distance_v := distance_v;
              ret.n := fbdiv_ratios_c(i);
              ret.m := m;
              ret.d := d;
              ret.vco_mhz := vco_v;
            end if;
          end if;
        end loop;
      end loop;
    end loop;

    assert found
      report "transceiver_config_gtxe2: no quad PLL setting gives "
      & integer'image(line_rate_mbps) & " Mb/s from "
      & integer'image(ref_clock_mhz) & " MHz with an output divider of 1 or 2"
      severity failure;

    ret.fbdiv := fbdiv_encoding(ret.n);
    if ret.n = 66 then
      ret.fbdiv_ratio := '0';
    else
      ret.fbdiv_ratio := '1';
    end if;
    if ret.vco_mhz <= 8000 then
      ret.cfg := "000011010000000000111000001";
    else
      ret.cfg := "000011010000000000110000001";
    end if;
    return ret;
  end function;

  function rxcdr_cfg(d : natural) return bit_vector
  is
  begin
    case d is
      when 1 => return x"0B800023FF10200020";
      when 2 => return x"03800023FF40200020";
      when others =>
        assert false
          report "transceiver_config_gtxe2: no receiver CDR setting for an"
          & " output divider of " & integer'image(d)
          severity failure;
        return x"03800023FF40200020";
    end case;
  end function;

  function clk25_div(ref_clock_mhz : natural) return natural
  is
  begin
    return (ref_clock_mhz + 24) / 25;
  end function;

  function build_refclk_vec(ids : integer_vector;
                            clks : std_ulogic_vector)
    return std_ulogic_vector
  is
    alias xclks : std_ulogic_vector(0 to clks'length-1) is clks;
    variable v : std_ulogic_vector(0 to refclk_vec_length_c-1) := (others => '0');
  begin
    for i in ids'range loop
      v(ids(i)) := xclks(i - ids'low);
    end loop;
    return v;
  end function;

  function qpll_refclk_sel(id : integer) return std_logic_vector
  is
  begin
    -- Identifiers of target_gtxe2: gtrefclk0, gtrefclk1, gtnorthrefclk0,
    -- gtnorthrefclk1, gtsouthrefclk0, gtsouthrefclk1 from 0 to 5, which
    -- QPLLREFCLKSEL selects with 1 to 6.
    assert id >= 0 and id <= 5
      report "transceiver_config_gtxe2: the quad PLL takes a gtrefclk,"
      & " gtnorthrefclk or gtsouthrefclk input"
      severity failure;
    return std_logic_vector(to_unsigned(id + 1, 3));
  end function;

  function loopback_configure(config : loopback_mode_t)
    return std_ulogic_vector
  is
  begin
    case config is
      when LOOPBACK_NONE => return "000";
      when LOOPBACK_NEAR_END_PCS => return "001";
      when LOOPBACK_NEAR_END_PMA => return "010";
      when LOOPBACK_FAR_END_PMA => return "100";
      when LOOPBACK_FAR_END_PCS => return "110";
    end case;
  end function;

  function prbs_configure(mode : prbs_mode_t)
    return std_logic_vector
  is
  begin
    case mode is
      when PRBS_NONE => return "000";
      when PRBS_7 => return "001";
      when PRBS_9 =>
        assert false
          report "transceiver_config_gtxe2: the channel has no order 9"
          & " pattern; the orders it offers are 7, 15, 23 and 31"
          severity warning;
        return "000";
      when PRBS_15 => return "010";
      when PRBS_23 => return "011";
      when PRBS_31 => return "100";
    end case;
  end function;

end package body;
