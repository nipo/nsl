library ieee;
use ieee.std_logic_1164.all;

-- Fault injection on the NTDP line, driven from the controller
-- domain.  line_o is combinational from line_i: the receiver samples
-- it asynchronously anyway.
--
-- cut_i holds the line low, invert_i inverts it (BMC does not care),
-- glitch_i holds it low for glitch_cycles_c cycles of clock_i.  A
-- glitch shorter than half a bit may fall between the receiver's
-- sample points; holding the line for a few bits always corrupts
-- the frame in flight.
entity selftest_line_fault is
  generic(
    glitch_cycles_c : positive
    );
  port(
    clock_i   : in std_ulogic;
    reset_n_i : in std_ulogic;

    cut_i    : in std_ulogic;
    invert_i : in std_ulogic;
    glitch_i : in std_ulogic;

    line_i : in std_ulogic;
    line_o : out std_ulogic
    );
end entity;

architecture beh of selftest_line_fault is

  signal cut, invert, glitch : std_ulogic;
  signal glitch_left : natural range 0 to glitch_cycles_c;

begin

  regs : process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      cut <= cut_i;
      invert <= invert_i;
      glitch <= '0';
      if glitch_i = '1' then
        glitch_left <= glitch_cycles_c;
      elsif glitch_left /= 0 then
        glitch <= '1';
        glitch_left <= glitch_left - 1;
      end if;
    end if;
    if reset_n_i = '0' then
      cut <= '0';
      invert <= '0';
      glitch <= '0';
      glitch_left <= 0;
    end if;
  end process;

  line_o <= '0' when cut = '1' or glitch = '1' else line_i xor invert;

end architecture;
