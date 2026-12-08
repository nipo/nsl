library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_math, nsl_fixed_point;
use nsl_math.real_ext.all;
use nsl_fixed_point.fixed_point.all;

-- ROMs: every address of a single and a dual port ROM, a value the
-- cycle after its address.
entity rom_check is
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;
    done_o : out std_ulogic
    );
end entity;

architecture sim of rom_check is

  -- Ties round to even, out of range values saturate
  constant format_c : q_config_t := sq(7, -4, Q_ROUND_HALF_EVEN, Q_OVERFLOW_SATURATE);
  constant values_c : real_vector(0 to 4) := (1.5, -0.03125, 0.09375, 1000.0, -127.9375);
  constant last_c : natural := values_c'length - 1;

  signal address_s, a_address_s, b_address_s : unsigned(2 downto 0);
  signal value_s, a_value_s, b_value_s : q_t;

begin

  rom: nsl_fixed_point.rom.q_rom
    generic map(
      format_c => format_c,
      values_c => values_c
      )
    port map(
      clock_i => clock_i,
      address_i => address_s,
      value_o => value_s
      );

  rom_2p: nsl_fixed_point.rom.q_rom_2p
    generic map(
      format_c => format_c,
      values_c => values_c
      )
    port map(
      clock_i => clock_i,
      a_address_i => a_address_s,
      a_value_o => a_value_s,
      b_address_i => b_address_s,
      b_value_o => b_value_s
      );

  stim: process
    procedure expect(what: string; got: q_t; i: natural) is
    begin
      assert to_suv(format_c, got) = to_suv(format_c, to_q(format_c, values_c(i)))
        report what & " address " & integer'image(i) & ": got "
          & to_string(format_c, got) & ", expected "
          & to_string(format_c, to_q(format_c, values_c(i)))
        severity failure;
    end procedure;
  begin
    done_o <= '0';
    address_s <= (others => '0');
    a_address_s <= (others => '0');
    b_address_s <= (others => '0');
    wait until reset_n_i = '1';

    for i in 0 to last_c
    loop
      wait until falling_edge(clock_i);
      address_s <= to_unsigned(i, 3);
      a_address_s <= to_unsigned(i, 3);
      b_address_s <= to_unsigned(last_c - i, 3);
      wait until falling_edge(clock_i);
      expect("rom", value_s, i);
      expect("rom_2p a", a_value_s, i);
      expect("rom_2p b", b_value_s, last_c - i);
    end loop;

    done_o <= '1';
    wait;
  end process;

end architecture;

library ieee;
use ieee.std_logic_1164.all;

library nsl_simulation;

entity tb is
end entity;

architecture sim of tb is

  signal clock_s : std_ulogic_vector(0 to 0);
  signal reset_n_s : std_ulogic_vector(0 to 0);
  signal done_s : std_ulogic_vector(0 to 0);

begin

  rom: entity work.rom_check
    port map(clock_s(0), reset_n_s(0), done_s(0));

  watchdog: process
  begin
    wait for 1 ms;
    assert false report "timeout" severity failure;
    wait;
  end process;

  simdrv: nsl_simulation.driver.simulation_driver
    generic map(
      clock_count => 1,
      reset_count => 1,
      done_count => done_s'length
      )
    port map(
      clock_period(0) => 10 ns,
      reset_duration => (others => 32 ns),
      clock_o => clock_s,
      reset_n_o => reset_n_s,
      done_i => done_s
      );

end architecture;
