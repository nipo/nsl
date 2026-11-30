library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_clocking;

-- IDELAYE3 in COUNT mode, walked one tap longer per shift.  The line
-- carries 512 uncalibrated taps, at least 1100 ps in all on
-- UltraScale+ (UG571, "IDELAYE3"), and wraps back to the shortest
-- past the longest, as a 9-bit counter does.
--
-- COUNT mode needs no IDELAYCTRL.  Taps are not compensated for
-- voltage and temperature, so the line drifts slightly as the die
-- warms up; a link that trains again on errors follows it.
--
-- The primitive's control inputs must be on the clock of the
-- ISERDESE3 it feeds (UG571 Table 2-11, CLK), hence line_clock_i.
-- The tap requested is counted on clock_i, where shift_i and mark_o
-- live, and that count crosses to line_clock_i gray-coded: it only
-- ever moves by one per clock_i cycle.  On the line side, CE is
-- pulsed, one tap per line_clock_i cycle, until the tap applied
-- catches up with the tap requested.  As line_clock_i is at least as
-- fast as clock_i, the line lags the request by the crossing latency
-- and the three cycles a tap change takes, never more.
entity input_delay_variable is
  port(
    clock_i : in std_ulogic;
    line_clock_i : in std_ulogic := '0';
    reset_n_i : in std_ulogic;
    mark_o : out std_ulogic;
    shift_i : in std_ulogic;

    data_i : in std_ulogic;
    data_o : out std_ulogic
    );
end entity;

architecture xcu of input_delay_variable is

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

  constant tap_width_c : integer := 9;
  subtype tap_t is unsigned(tap_width_c - 1 downto 0);

  type line_regs_t is
  record
    applied : tap_t;
    ce : std_ulogic;
  end record;

  signal requested_s, requested_line_s : tap_t;
  signal l, lin : line_regs_t;
  signal line_reset_n_s, line_reset_s : std_ulogic;

begin

  request: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      if shift_i = '1' then
        requested_s <= requested_s + 1;
      end if;
    end if;

    if reset_n_i = '0' then
      requested_s <= (others => '0');
    end if;
  end process;

  mark_o <= '1' when requested_s = 0 else '0';

  line_reset: nsl_clocking.async.async_multi_reset
    generic map(
      domain_count_c => 1
      )
    port map(
      clock_i(0) => line_clock_i,
      master_i => reset_n_i,
      slave_o(0) => line_reset_n_s
      );

  line_reset_s <= not line_reset_n_s;

  crossing: nsl_clocking.interdomain.interdomain_counter
    generic map(
      data_width_c => tap_width_c
      )
    port map(
      clock_in_i => clock_i,
      clock_out_i => line_clock_i,
      data_i => requested_s,
      data_o => requested_line_s
      );

  line_regs: process(line_clock_i, line_reset_n_s) is
  begin
    if rising_edge(line_clock_i) then
      l <= lin;
    end if;

    if line_reset_n_s = '0' then
      l.applied <= (others => '0');
      l.ce <= '0';
    end if;
  end process;

  line_transition: process(l, requested_line_s) is
  begin
    lin <= l;
    lin.ce <= '0';

    if l.applied /= requested_line_s then
      lin.applied <= l.applied + 1;
      lin.ce <= '1';
    end if;
  end process;

  inst: idelaye3
    generic map(
      cascade => "NONE",
      delay_format => "COUNT",
      delay_src => "IDATAIN",
      delay_type => "VARIABLE",
      delay_value => 0,
      sim_device => "ULTRASCALE_PLUS",
      update_mode => "ASYNC"
      )
    port map(
      casc_out => open,
      cntvalueout => open,
      dataout => data_o,
      casc_in => '0',
      casc_return => '0',
      ce => l.ce,
      clk => line_clock_i,
      cntvaluein => (others => '0'),
      datain => '0',
      -- COUNT mode: no VT compensation, updates need EN_VTC low.
      en_vtc => '0',
      idatain => data_i,
      inc => '1',
      load => '0',
      rst => line_reset_s
      );

end architecture;
