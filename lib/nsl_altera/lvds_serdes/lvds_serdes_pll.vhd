library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_altera;
use nsl_altera.lvds_serdes.all;
use nsl_altera.lvds_serdes_atoms.all;

entity lvds_serdes_pll is
  generic(
    reference_hz_c : natural;
    bit_rate_c : natural;
    fabric_divisor_c : natural := 0
    );
  port(
    reset_n_i : in std_ulogic;
    reference_i : in std_ulogic;

    clocks_o : out lvds_serdes_clocks_t;
    core_clock_o : out std_ulogic;
    fabric_clock_o : out std_ulogic;
    locked_o : out std_ulogic
    );
end entity;

-- Counters follow what the LVDS SERDES IP generator chooses for J=4
-- with the VCO at the bit rate: the PLL feeds the byte its VCO
-- phases and two periphery clocks, the fast one at the VCO rate and
-- the sync one at a sixteenth of it, both shifted by half a VCO
-- period.  The clock generator derives the core clock from them and
-- phase-aligns it through its own feedback.  The fabric clock, when
-- used, comes from the next counter, which the generator leaves
-- unused.
architecture agilex5 of lvds_serdes_pll is

  constant m_c : natural := bit_rate_c / reference_hz_c;
  constant sync_div_c : natural := 16;
  -- Half a VCO period, in ps, as 4 shifts of an eighth of a period.
  constant half_period_ps_c : natural := 500000000 / (bit_rate_c / 1000);

  function hz36(hz: natural) return std_logic_vector
  is
  begin
    return std_logic_vector(to_unsigned(hz, 36));
  end function;

  function fabric_en return string
  is
  begin
    if fabric_divisor_c = 0 then
      return "false";
    end if;
    return "true";
  end function;

  function fabric_div return natural
  is
  begin
    if fabric_divisor_c = 0 then
      return 1;
    end if;
    return fabric_divisor_c;
  end function;

  -- A 50% duty cycle as the generator states it, C over 2C, except
  -- that a bypassed counter is stated as 2 over 4.
  function duty_num(div: natural) return natural
  is
  begin
    if div = 1 then
      return 2;
    end if;
    return div;
  end function;

  function hz32(hz: natural) return std_logic_vector
  is
  begin
    return std_logic_vector(to_unsigned(hz, 32));
  end function;

  signal lock_s, cpa_lock_s, core_clock_s : std_logic;
  signal phy_s, sync_s, vco_periph_s : std_logic;
  signal vco_s : std_logic_vector(7 downto 0);
  signal out_s : std_logic_vector(6 downto 0);
  signal reset_s : std_logic;

begin

  assert m_c * reference_hz_c = bit_rate_c
    report "Bit rate must be an integer multiple of the reference"
    severity failure;

  reset_s <= not reset_n_i;

  pll: tennm_ph2_iopll
    generic map(
      fb_clk_m_div => m_c,
      out_clk_0_c_div => 1,
      out_clk_0_freq => hz36(bit_rate_c),
      out_clk_0_phase_ps => half_period_ps_c,
      out_clk_1_c_div => sync_div_c,
      out_clk_1_dutycycle_den => 2 * sync_div_c,
      out_clk_1_dutycycle_num => sync_div_c,
      out_clk_1_freq => hz36(bit_rate_c / sync_div_c),
      out_clk_1_phase_ps => half_period_ps_c,
      out_clk_2_c_div => fabric_div,
      out_clk_2_core_en => fabric_en,
      out_clk_2_dutycycle_den => 2 * duty_num(fabric_div),
      out_clk_2_dutycycle_num => duty_num(fabric_div),
      out_clk_2_freq => hz36(bit_rate_c / fabric_div),
      out_clk_3_freq => hz36(bit_rate_c),
      out_clk_4_freq => hz36(bit_rate_c),
      out_clk_5_freq => hz36(bit_rate_c),
      out_clk_6_freq => hz36(bit_rate_c),
      pfd_clk_freq => hz32(reference_hz_c),
      ref_clk_0_freq => hz32(reference_hz_c),
      ref_clk_n_div => 1,
      vco_clk_freq => hz36(bit_rate_c)
      )
    port map(
      ref_clk0 => reference_i,
      reset => reset_s,
      lock => lock_s,
      out_clk_periph0 => phy_s,
      out_clk_periph1 => sync_s,
      vco_clk_periph => vco_periph_s,
      vco_clk => vco_s,
      out_clk => out_s
      );

  clkgen: tennm_clkgen
    generic map(
      vco_clk_freq => hz36(bit_rate_c)
      )
    port map(
      i_core_clk_in => core_clock_s,
      i_phyclk => phy_s,
      i_phyclk_sync => sync_s,
      i_vco8ph => vco_s,
      i_pll_lock => lock_s,
      o_core_clk_out => core_clock_s,
      o_lock => cpa_lock_s
      );

  clocks_o.phy <= phy_s;
  clocks_o.sync <= sync_s;
  clocks_o.vco_periph <= vco_periph_s;
  clocks_o.vco <= std_ulogic_vector(vco_s);
  clocks_o.lock <= lock_s;
  core_clock_o <= core_clock_s;
  fabric_clock_o <= out_s(2);
  locked_o <= lock_s and cpa_lock_s and reset_n_i;

end architecture;
