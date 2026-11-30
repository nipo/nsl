library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

library nsl_data;
use nsl_data.text.all;
use work.pll.all;
use work.pll_config_xcusp.all;

-- Realized on the clock manager the config's implementation names:
-- PLLE4_ADV or MMCME4_BASE on Ultrascale+, all
-- fed back through CLKFBOUT, whose multiplier and divider
-- are the feedback and output divisors of the model and whose input
-- divider is the halving switch.
entity pll_multi is
  generic(
    config_c : pll_config_t
    );
  port(
    clock_i : in std_ulogic;
    clock_o : out std_ulogic_vector(0 to config_c.output_count-1);

    reset_n_i : in std_ulogic;
    locked_o : out std_ulogic
    );
end entity;

architecture ultrascaleplus of pll_multi is

  attribute BOX_TYPE : string;

  component PLLE4_ADV
    generic (
      CLKFBOUT_MULT : integer := 5;
      CLKFBOUT_PHASE : real := 0.0;
      CLKIN_PERIOD : real := 0.0;
      CLKOUTPHY_MODE : string := "VCO_2X";
      CLKOUT0_DIVIDE : integer := 1;
      CLKOUT0_DUTY_CYCLE : real := 0.5;
      CLKOUT0_PHASE : real := 0.0;
      CLKOUT1_DIVIDE : integer := 1;
      CLKOUT1_DUTY_CYCLE : real := 0.5;
      CLKOUT1_PHASE : real := 0.0;
      COMPENSATION : string := "AUTO";
      DIVCLK_DIVIDE : integer := 1;
      IS_CLKFBIN_INVERTED : std_ulogic := '0';
      IS_CLKIN_INVERTED : std_ulogic := '0';
      IS_PWRDWN_INVERTED : std_ulogic := '0';
      IS_RST_INVERTED : std_ulogic := '0';
      REF_JITTER : real := 0.010;
      STARTUP_WAIT : string := "FALSE"
      );
    port (
      CLKFBOUT : out std_ulogic := '0';
      CLKOUT0 : out std_ulogic := '0';
      CLKOUT1 : out std_ulogic := '0';
      DO : out std_logic_vector (15 downto 0);
      DRDY : out std_ulogic := '0';
      LOCKED : out std_ulogic := '0';
      CLKFBIN : in std_ulogic;
      CLKIN : in std_ulogic;
      CLKOUTPHYEN : in std_ulogic := '0';
      DADDR : in std_logic_vector(6 downto 0);
      DCLK : in std_ulogic;
      DEN : in std_ulogic;
      DI : in std_logic_vector(15 downto 0);
      DWE : in std_ulogic;
      PWRDWN : in std_ulogic;
      RST : in std_ulogic
      );
  end component;
  attribute BOX_TYPE of
    PLLE4_ADV : component is "PRIMITIVE";

  component MMCME4_BASE
    generic (
      BANDWIDTH : string := "OPTIMIZED";
      CLKFBOUT_MULT_F : real := 5.000;
      CLKFBOUT_PHASE : real := 0.000;
      CLKIN1_PERIOD : real := 0.000;
      CLKOUT0_DIVIDE_F : real := 1.000;
      CLKOUT0_DUTY_CYCLE : real := 0.500;
      CLKOUT0_PHASE : real := 0.000;
      CLKOUT1_DIVIDE : integer := 1;
      CLKOUT1_DUTY_CYCLE : real := 0.500;
      CLKOUT1_PHASE : real := 0.000;
      CLKOUT2_DIVIDE : integer := 1;
      CLKOUT2_DUTY_CYCLE : real := 0.500;
      CLKOUT2_PHASE : real := 0.000;
      CLKOUT3_DIVIDE : integer := 1;
      CLKOUT3_DUTY_CYCLE : real := 0.500;
      CLKOUT3_PHASE : real := 0.000;
      CLKOUT4_CASCADE : boolean := FALSE;
      CLKOUT4_DIVIDE : integer := 1;
      CLKOUT4_DUTY_CYCLE : real := 0.500;
      CLKOUT4_PHASE : real := 0.000;
      CLKOUT5_DIVIDE : integer := 1;
      CLKOUT5_DUTY_CYCLE : real := 0.500;
      CLKOUT5_PHASE : real := 0.000;
      CLKOUT6_DIVIDE : integer := 1;
      CLKOUT6_DUTY_CYCLE : real := 0.500;
      CLKOUT6_PHASE : real := 0.000;
      DIVCLK_DIVIDE : integer := 1;
      IS_CLKFBIN_INVERTED : std_ulogic := '0';
      IS_CLKIN_INVERTED : std_ulogic := '0';
      IS_PWRDWN_INVERTED : std_ulogic := '0';
      IS_RST_INVERTED : std_ulogic := '0';      
      REF_JITTER1 : real := 0.010;
      STARTUP_WAIT : boolean := FALSE
      );
    port (
      CLKFBOUT : out std_ulogic;
      CLKFBOUTB : out std_ulogic;
      CLKOUT0 : out std_ulogic;
      CLKOUT0B : out std_ulogic;
      CLKOUT1 : out std_ulogic;
      CLKOUT1B : out std_ulogic;
      CLKOUT2 : out std_ulogic;
      CLKOUT2B : out std_ulogic;
      CLKOUT3 : out std_ulogic;
      CLKOUT3B : out std_ulogic;
      CLKOUT4 : out std_ulogic;
      CLKOUT5 : out std_ulogic;
      CLKOUT6 : out std_ulogic;
      LOCKED : out std_ulogic;
      CLKFBIN : in std_ulogic;
      CLKIN1 : in std_ulogic;
      PWRDWN : in std_ulogic;
      RST : in std_ulogic
      );
  end component;
  attribute BOX_TYPE of
    MMCME4_BASE : component is "PRIMITIVE";

  constant mapping_c : pll_mapping_t := mapping_checked(work.pll_backend.pll_solve(config_c), config_c);
  constant variant_c : pll_variant := variant_of_id(config_c.implementation);
  constant input_period_ns_c : real := 1.0e9 / real(config_c.input_hz);

  -- Realization parameters of the output carried by one physical
  -- port.  Unused ports divide by one and are left unconnected.
  function port_mapping(p: natural) return pll_output_mapping_t
  is
  begin
    for i in 0 to mapping_c.output_count - 1 loop
      if mapping_c.output(i).enabled
        and mapping_c.output(i).port_index = p then
        return mapping_c.output(i);
      end if;
    end loop;
    return (enabled => false,
            port_index => 0,
            divisor => pll_ratio_one_c,
            hz => 0,
            exact => false,
            phase => pll_ratio_zero_c);
  end function;

  function odiv(p: natural) return integer
  is
    constant m: pll_output_mapping_t := port_mapping(p);
  begin
    assert m.divisor.den = 1
      report "Port " & to_string(p) & " has no fractional divider"
      severity failure;
    return m.divisor.num;
  end function;

  function odiv_f(p: natural) return real
  is
    constant m: pll_output_mapping_t := port_mapping(p);
  begin
    return real(m.divisor.num) / real(m.divisor.den);
  end function;

  -- CLKOUTx_PHASE, in degrees of the output cycle.  The block delays
  -- by whole and eighth VCO cycles and the tools recover that count
  -- by scaling the degrees back by the output divisor; the solver has
  -- already refused anything the grid or the shifter cannot hold.  A
  -- positive value delays, which is what the library promises.
  --
  -- The epsilon covers a PLL truncating where an MMCM rounds: a
  -- degree value binary floating point cannot hold exactly comes out
  -- a hair low and would lose an eighth of a VCO cycle.  It is orders
  -- of magnitude above that error and below the thousandth of a
  -- degree the primitives check against.
  function ophase(p: natural) return real
  is
    constant m: pll_output_mapping_t := port_mapping(p);
  begin
    if m.phase.num = 0 then
      return 0.0;
    end if;
    return 360.0 * real(m.phase.num) / real(m.phase.den) + 1.0e-6;
  end function;

  signal reset_s, feedback_s : std_ulogic;
  signal clkout_s : std_ulogic_vector(0 to 6);

begin


  assert false
    report "Ultrascale+ PLL: " & to_string(mapping_c)
    severity note;

  reset_s <= not reset_n_i;

  use_usppll: if variant_c = USP_PLL generate
    inst: plle4_adv
      generic map (
        divclk_divide => mapping_c.refdiv,
        clkfbout_mult => mapping_c.fbdiv.num,
        clkout0_divide => odiv(0),
        clkout1_divide => odiv(1),
        clkout0_phase => ophase(0),
        clkout1_phase => ophase(1),
        clkin_period => input_period_ns_c
        )
      port map (
        rst => reset_s,
        clkin => clock_i,
        clkout0 => clkout_s(0),
        clkout1 => clkout_s(1),
        locked => locked_o,
        daddr => "0000000",
        dclk => '0',
        den => '0',
        di => x"0000",
        dwe => '0',
        pwrdwn => '0',
        clkfbin => feedback_s,
        clkfbout => feedback_s
        );
  end generate;

  use_uspmmcm: if variant_c = USP_MMCM generate
    inst: mmcme4_base
      generic map (
        divclk_divide => mapping_c.refdiv,
        clkfbout_mult_f => real(mapping_c.fbdiv.num),
        clkout0_divide_f => odiv_f(0),
        clkout1_divide => odiv(1),
        clkout2_divide => odiv(2),
        clkout3_divide => odiv(3),
        clkout4_divide => odiv(4),
        clkout5_divide => odiv(5),
        clkout6_divide => odiv(6),
        clkout0_phase => ophase(0),
        clkout1_phase => ophase(1),
        clkout2_phase => ophase(2),
        clkout3_phase => ophase(3),
        clkout4_phase => ophase(4),
        clkout5_phase => ophase(5),
        clkout6_phase => ophase(6),
        clkin1_period => input_period_ns_c
        )
      port map (
        rst => reset_s,
        pwrdwn => '0',
        clkin1 => clock_i,
        clkout0 => clkout_s(0),
        clkout1 => clkout_s(1),
        clkout2 => clkout_s(2),
        clkout3 => clkout_s(3),
        clkout4 => clkout_s(4),
        clkout5 => clkout_s(5),
        clkout6 => clkout_s(6),
        locked => locked_o,
        clkfbin => feedback_s,
        clkfbout => feedback_s
        );
  end generate;

  outputs: for i in 0 to config_c.output_count - 1 generate
    clock_o(i) <= clkout_s(mapping_c.output(i).port_index);
  end generate;

end architecture ultrascaleplus;
