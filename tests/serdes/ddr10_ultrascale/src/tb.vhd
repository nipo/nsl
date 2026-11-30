library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_simulation;

-- UltraScale / UltraScale+ serdes_ddr10_output / _input fabric logic
-- (gearboxes, clock crossing fifos, word alignment), with behavioral
-- OSERDESE3 / ISERDESE3 models (src/models.vhd) in place of the
-- primitives, analysed into this bench's library so the wrappers'
-- local component declarations bind to them. Clocks as an MMCM makes
-- them: 625 MHz bit clock, gearbox clock /4, word clock /5, edge
-- aligned. A 10-bit counter goes out; the line must keep toggling (a
-- starved serializer sends zeros), and on the receive side bitslip is
-- stepped until 20 consecutive words follow the count, then 300 must.
entity tb is
end entity;

architecture beh of tb is

  signal clock625, clock156, clock125 : std_ulogic := '1';
  signal reset_n : std_ulogic := '0';
  signal tx_word, rx_word : std_ulogic_vector(0 to 9);
  signal line : std_ulogic;
  signal bitslip, mark : std_ulogic := '0';
  signal transitions : natural := 0;
  signal done : boolean := false;

begin

  clock625 <= not clock625 after 0.8 ns when not done;
  clock156 <= not clock156 after 3.2 ns when not done;
  clock125 <= not clock125 after 4 ns when not done;
  reset_n <= '1' after 100 ns;

  source: process(clock125)
    variable count : unsigned(9 downto 0) := (others => '0');
  begin
    if rising_edge(clock125) then
      tx_word <= std_ulogic_vector(count);
      count := count + 1;
    end if;
  end process;

  ser: entity work.serdes_ddr10_output
    port map(
      bit_clock_i => clock625,
      word_clock_i => clock125,
      gearbox_clock_i => clock156,
      reset_n_i => reset_n,
      parallel_i => tx_word,
      serial_o => line
      );

  activity: process(line)
  begin
    if line'event then
      transitions <= transitions + 1;
    end if;
  end process;

  des: entity work.serdes_ddr10_input
    port map(
      bit_clock_i => clock625,
      word_clock_i => clock125,
      gearbox_clock_i => clock156,
      reset_n_i => reset_n,
      serial_i => line,
      parallel_o => rx_word,
      bitslip_i => bitslip,
      mark_o => mark
      );

  check: process
    variable previous : unsigned(9 downto 0);
    variable run, slips : natural := 0;
  begin
    wait until reset_n = '1';
    for i in 0 to 99
    loop
      wait until rising_edge(clock125);
    end loop;

    assert transitions > 100
      report "serial line stuck: " & integer'image(transitions) & " transitions"
      severity failure;

    previous := unsigned(rx_word);
    while run < 300
    loop
      wait until rising_edge(clock125);
      if unsigned(rx_word) = previous + 1 then
        run := run + 1;
      else
        assert run < 20
          report "lost word lock after " & integer'image(run) & " words"
          severity failure;
        run := 0;
        -- Not aligned: one slip, then let it settle
        wait until falling_edge(clock125);
        bitslip <= '1';
        wait until falling_edge(clock125);
        bitslip <= '0';
        slips := slips + 1;
        assert slips < 40
          report "no word alignment after 40 slips"
          severity failure;
        for i in 0 to 7
        loop
          wait until rising_edge(clock125);
        end loop;
      end if;
      previous := unsigned(rx_word);
    end loop;

    report "aligned after " & integer'image(slips) & " slips, "
      & integer'image(run) & " words in sequence";
    done <= true;
    nsl_simulation.control.terminate(0);
    wait;
  end process;

end architecture;
