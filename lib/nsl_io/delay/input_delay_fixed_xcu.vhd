library ieee;
use ieee.std_logic_1164.all;

-- Fixed input delay on UltraScale / UltraScale+, in TIME mode.
--
-- One IDELAYE3 goes up to 1100 ps on UltraScale+ (UG571 table 2-12,
-- Vivado DRC AVAL-176).  Longer delays cascade it into the ODELAYE3 of
-- the same bitslice, which gives up to twice that (UG571 figure 2-18):
-- the IDELAYE3 is the MASTER, its CASC_OUT feeds the CASC_IN of the
-- ODELAYE3 SLAVE_END, and the ODELAYE3 DATAOUT comes back through the
-- IDELAYE3 CASC_RETURN to its DATAOUT.  The pin's output delay is used
-- up, so this only works on an input-only pin.
--
-- Both halves get the same DELAY_VALUE: they share a bitslice, and in
-- TIME mode the IDELAYE3 and ODELAYE3 of one bitslice must have equal
-- values (UG571, CASCADE attribute; Vivado DRC PDRC-184).  An odd
-- delay_ps_c loses a picosecond, well under one tap.
--
-- DATAOUT may only feed the input logic or the fabric: an IDELAYE3
-- cannot drive a global clock buffer (UG571, IDELAYE3; Vivado DRC
-- REQP-1741 "DATAOUT pin may not drive a BUFG").  Delay a clock with an
-- MMCM or PLL output phase instead.
--
-- TIME mode calibrates DELAY_VALUE, plus an Align_Delay of 45 to 65
-- taps the IDELAYE3 adds by itself (UG571, DELAY_FORMAT attribute); the
-- insertion delay of the primitives comes on top and is not
-- calibrated.  It needs an IDELAYCTRL in the nibble (delay_reference),
-- whose calibration also uses bitslice 0 of the nibble.
entity input_delay_fixed is
  generic(
    delay_ps_c: integer;
    is_ddr_c: boolean := true
    );
  port(
    data_i : in std_ulogic;
    data_o : out std_ulogic
    );
end entity;

architecture xcu of input_delay_fixed is

  attribute BOX_TYPE : string;

  component IDELAYE3
    generic (
      CASCADE : string := "NONE";
      DELAY_FORMAT : string := "TIME";
      DELAY_SRC : string := "IDATAIN";
      DELAY_TYPE : string := "FIXED";
      DELAY_VALUE : integer := 0;
      IS_CLK_INVERTED : bit := '0';
      IS_RST_INVERTED : bit := '0';
      REFCLK_FREQUENCY : real := 300.0;
      SIM_DEVICE : string := "ULTRASCALE";
      UPDATE_MODE : string := "ASYNC"
      );
    port (
      CASC_OUT : out std_ulogic;
      CNTVALUEOUT : out std_logic_vector(8 downto 0);
      DATAOUT : out std_ulogic;
      CASC_IN : in std_ulogic;
      CASC_RETURN : in std_ulogic;
      CE : in std_ulogic;
      CLK : in std_ulogic;
      CNTVALUEIN : in std_logic_vector(8 downto 0);
      DATAIN : in std_ulogic;
      EN_VTC : in std_ulogic;
      IDATAIN : in std_ulogic;
      INC : in std_ulogic;
      LOAD : in std_ulogic;
      RST : in std_ulogic
      );
  end component;
  attribute BOX_TYPE of
    IDELAYE3 : component is "PRIMITIVE";

  component ODELAYE3
    generic (
      CASCADE : string := "NONE";
      DELAY_FORMAT : string := "TIME";
      DELAY_TYPE : string := "FIXED";
      DELAY_VALUE : integer := 0;
      IS_CLK_INVERTED : bit := '0';
      IS_RST_INVERTED : bit := '0';
      REFCLK_FREQUENCY : real := 300.0;
      SIM_DEVICE : string := "ULTRASCALE";
      UPDATE_MODE : string := "ASYNC"
      );
    port (
      CASC_OUT : out std_ulogic;
      CNTVALUEOUT : out std_logic_vector(8 downto 0);
      DATAOUT : out std_ulogic;
      CASC_IN : in std_ulogic;
      CASC_RETURN : in std_ulogic;
      CE : in std_ulogic;
      CLK : in std_ulogic;
      CNTVALUEIN : in std_logic_vector(8 downto 0);
      EN_VTC : in std_ulogic;
      INC : in std_ulogic;
      LOAD : in std_ulogic;
      ODATAIN : in std_ulogic;
      RST : in std_ulogic
      );
  end component;
  attribute BOX_TYPE of
    ODELAYE3 : component is "PRIMITIVE";

  constant sim_device_c : string := "ULTRASCALE_PLUS";
  -- Clock of the IDELAYCTRL, see delay_reference
  constant refclk_mhz_c : real := 300.0;
  -- UltraScale+ TIME mode range (UG571 table 2-12), 1250 is UltraScale
  constant line_max_ps_c : integer := 1100;

  constant cascaded_c : boolean := delay_ps_c > line_max_ps_c;
  -- Each half of a cascade, see above
  constant half_ps_c : integer := delay_ps_c / 2;

begin

  assert delay_ps_c >= 0 and delay_ps_c <= 2 * line_max_ps_c
    report "input_delay_fixed: delay out of the 0 to 2200 ps range"
    severity failure;

  assert not cascaded_c or delay_ps_c mod 2 = 0
    report "input_delay_fixed: odd cascaded delay, each half gets "
    & integer'image(half_ps_c) & " ps"
    severity note;

  no_delay: if delay_ps_c = 0
  generate
    data_o <= data_i;
  end generate;

  single: if delay_ps_c > 0 and not cascaded_c
  generate
    inst: idelaye3
      generic map(
        cascade => "NONE",
        delay_format => "TIME",
        delay_src => "IDATAIN",
        delay_type => "FIXED",
        delay_value => delay_ps_c,
        refclk_frequency => refclk_mhz_c,
        sim_device => sim_device_c
        )
      port map(
        casc_out => open,
        cntvalueout => open,
        dataout => data_o,
        casc_in => '0',
        casc_return => '0',
        ce => '0',
        clk => '0',
        cntvaluein => (others => '0'),
        datain => '0',
        en_vtc => '1',
        idatain => data_i,
        inc => '0',
        load => '0',
        rst => '0'
        );
  end generate;

  cascaded: if cascaded_c
  generate
    signal to_slave_s, from_slave_s : std_ulogic;
  begin
    master: idelaye3
      generic map(
        cascade => "MASTER",
        delay_format => "TIME",
        delay_src => "IDATAIN",
        delay_type => "FIXED",
        delay_value => half_ps_c,
        refclk_frequency => refclk_mhz_c,
        sim_device => sim_device_c
        )
      port map(
        casc_out => to_slave_s,
        cntvalueout => open,
        dataout => data_o,
        casc_in => '0',
        casc_return => from_slave_s,
        ce => '0',
        clk => '0',
        cntvaluein => (others => '0'),
        datain => '0',
        en_vtc => '1',
        idatain => data_i,
        inc => '0',
        load => '0',
        rst => '0'
        );

    slave: odelaye3
      generic map(
        cascade => "SLAVE_END",
        delay_format => "TIME",
        delay_type => "FIXED",
        delay_value => half_ps_c,
        refclk_frequency => refclk_mhz_c,
        sim_device => sim_device_c
        )
      port map(
        casc_out => open,
        cntvalueout => open,
        dataout => from_slave_s,
        casc_in => to_slave_s,
        casc_return => '0',
        ce => '0',
        clk => '0',
        cntvaluein => (others => '0'),
        en_vtc => '1',
        inc => '0',
        load => '0',
        odatain => '0',
        rst => '0'
        );
  end generate;

end architecture;
