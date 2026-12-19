library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_data, nsl_video, work;
use nsl_data.text.all;
use nsl_video.terminal.all;
use work.selftest.all;
use work.screen.all;

-- Composes the self-test status as the text and colors of the label
-- screen described by screen_labels_c:
--
--   # SYN* LCK*  NTDP SELFTEST    heart on the receiver second, sync
--                                 and lock as filled or hollow dots
--   TX 0000002A  RX 0000002A      both seconds
--   SKEW +00000007 ns             receiver PPS lead, from the probes
--   LAT  +0000002F C+0000         probe latency, coarse skew
--   OFFS +0000000A ns             last per-tick offset
--   FREQ +000DA3 ppb              servo correction
--   TICK 1A2B  GAP  0004          timed ticks, sequence gaps
--   ERR  0002  STEP 0003          frame errors, steps
--   LOSS 0005  RST  0001/0001     sync losses, sender/receiver resets
--   PLL TX* RX*  I2C*             PLL locks, SI5351 initialized
--
-- Values are hexadecimal, signed ones as sign and magnitude.
entity screen_text is
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;

    status_i : in status_t;
    tx_pll_locked_i : in std_ulogic;
    rx_pll_locked_i : in std_ulogic;
    si5351_done_i : in std_ulogic;

    text_o : out string(1 to screen_text_length_c);
    colors_o : out label_color_vector(0 to screen_color_count_c-1)
    );
end entity;

architecture beh of screen_text is

  -- Indices in the palette of the top level
  constant color_black_c : label_color_t := x"00";
  constant color_red_c : label_color_t := x"01";
  constant color_green_c : label_color_t := x"02";
  constant color_yellow_c : label_color_t := x"04";
  constant color_cyan_c : label_color_t := x"05";
  constant color_white_c : label_color_t := x"07";

  constant glyph_heart_c : natural := 16#03#;
  constant glyph_dot_c : natural := 16#07#;
  constant glyph_ring_c : natural := 16#09#;

  function glyph(code : natural) return string
  is
    variable ret : string(1 to 1);
  begin
    ret(1) := character'val(code);
    return ret;
  end function;

  function flag(v : std_ulogic) return string
  is
  begin
    if v = '1' then
      return glyph(glyph_dot_c);
    end if;
    return glyph(glyph_ring_c);
  end function;

  function row(s : string) return string
  is
    alias sa : string(1 to s'length) is s;
    variable ret : string(1 to screen_columns_c) := (others => ' ');
  begin
    assert s'length <= screen_columns_c
      report "Row text does not fit"
      severity failure;
    ret(1 to s'length) := sa;
    return ret;
  end function;

  function signed_hex(v : signed) return string
  is
    variable magnitude : unsigned(v'length-1 downto 0);
    variable sign : character;
  begin
    if v < 0 then
      sign := '-';
      magnitude := unsigned(-v);
    else
      sign := '+';
      magnitude := unsigned(v);
    end if;
    return sign & to_hex_string(std_ulogic_vector(magnitude));
  end function;

  function hex(v : unsigned) return string
  is
  begin
    return to_hex_string(std_ulogic_vector(v));
  end function;

  -- Green within 100 ns, yellow within a microsecond, red beyond.
  function offset_color(v : signed) return label_color_t
  is
    variable magnitude : signed(v'length downto 0);
  begin
    magnitude := abs(resize(v, v'length + 1));
    if magnitude < 100 then
      return color_green_c;
    elsif magnitude < 1000 then
      return color_yellow_c;
    end if;
    return color_red_c;
  end function;

  signal skew_s, latency_s : signed(31 downto 0);

begin

  -- Receiver lead and probe latency from the two cross probes.
  halves : process(clock_i) is
    variable rx, tx : signed(32 downto 0);
  begin
    if rising_edge(clock_i) then
      rx := resize(status_i.probe_rx, 33);
      tx := resize(status_i.probe_tx, 33);
      skew_s <= resize(shift_right(rx - tx, 1), 32);
      latency_s <= resize(shift_right(rx + tx, 1), 32);
    end if;
  end process;

  text_o <= if_else(status_i.rx_second(0) = '1', glyph(glyph_heart_c), " ")
            & "SYN" & flag(status_i.rx_synced)
            & "LCK" & flag(status_i.rx_locked)
            & " NTDP SELFTEST"
            & row("TX " & hex(status_i.tx_second) & "  RX " & hex(status_i.rx_second))
            & row("SKEW " & signed_hex(skew_s) & " ns")
            & row("LAT  " & signed_hex(latency_s) & " C" & signed_hex(status_i.coarse_skew(15 downto 0)))
            & row("OFFS " & signed_hex(status_i.rx_sample) & " ns")
            & row("FREQ " & signed_hex(status_i.rx_ppb) & " ppb")
            & row("TICK " & hex(status_i.timed_ticks) & "  GAP  " & hex(status_i.seq_gaps))
            & row("ERR  " & hex(status_i.frame_errors) & "  STEP " & hex(status_i.steps))
            & row("LOSS " & hex(status_i.sync_losses) & "  RST  "
                  & hex(status_i.tx_resets) & "/" & hex(status_i.rx_resets))
            & row("PLL TX" & flag(tx_pll_locked_i) & " RX" & flag(rx_pll_locked_i)
                  & "  I2C" & flag(si5351_done_i));

  colors_o(screen_color_background_c) <= color_black_c;
  colors_o(screen_color_value_c) <= color_cyan_c;
  colors_o(screen_color_heart_c) <= color_white_c;
  colors_o(screen_color_sync_c) <= color_green_c when status_i.rx_synced = '1' else color_red_c;
  colors_o(screen_color_lock_c) <= color_green_c when status_i.rx_locked = '1' else color_red_c;
  colors_o(screen_color_title_c) <= color_white_c;
  colors_o(screen_color_time_c) <= color_white_c when status_i.tx_second = status_i.rx_second
                                   else color_yellow_c;
  colors_o(screen_color_skew_c) <= offset_color(skew_s);
  colors_o(screen_color_offset_c) <= offset_color(status_i.rx_sample) when status_i.rx_locked = '1'
                                     else color_red_c;

end architecture;
