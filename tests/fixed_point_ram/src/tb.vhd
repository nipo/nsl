library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_fixed_point;
use nsl_fixed_point.fixed_point.all;

-- RAM: every address written, then read back, with the output
-- latency the configuration states.
entity ram_check is
  generic(
    registered_output_c : boolean
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;
    done_o : out std_ulogic
    );
end entity;

architecture sim of ram_check is

  constant format_c : q_config_t := uq(9, -3);
  constant latency_c : positive := 1 + boolean'pos(registered_output_c);

  signal write_address_s, read_address_s : unsigned(3 downto 0);
  signal write_en_s : std_ulogic;
  signal write_value_s, read_value_s : q_t;

  function stored(i : natural) return q_t is
  begin
    return to_q(format_c, real((i * 389 + 77) mod 8192) * 0.125);
  end function;

begin

  ram: nsl_fixed_point.ram.q_ram
    generic map(
      format_c => format_c,
      addr_size_c => 4,
      registered_output_c => registered_output_c
      )
    port map(
      clock_i => clock_i,
      write_address_i => write_address_s,
      write_en_i => write_en_s,
      write_value_i => write_value_s,
      read_address_i => read_address_s,
      read_value_o => read_value_s
      );

  stim: process
  begin
    done_o <= '0';
    write_en_s <= '0';
    write_address_s <= (others => '0');
    write_value_s <= zero(format_c);
    read_address_s <= (others => '0');
    wait until reset_n_i = '1';

    for i in 0 to 15
    loop
      wait until falling_edge(clock_i);
      write_en_s <= '1';
      write_address_s <= to_unsigned(i, 4);
      write_value_s <= stored(i);
    end loop;
    wait until falling_edge(clock_i);
    write_en_s <= '0';

    for i in 0 to 15
    loop
      read_address_s <= to_unsigned(15 - i, 4);
      for l in 1 to latency_c
      loop
        wait until falling_edge(clock_i);
      end loop;
      assert to_suv(format_c, read_value_s) = to_suv(format_c, stored(15 - i))
        report "ram address " & integer'image(15 - i) & ": got "
          & to_string(format_c, read_value_s) & ", expected "
          & to_string(format_c, stored(15 - i))
        severity failure;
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
  signal done_s : std_ulogic_vector(0 to 1);

begin

  ram: entity work.ram_check
    generic map(registered_output_c => false)
    port map(clock_s(0), reset_n_s(0), done_s(0));

  ram_registered: entity work.ram_check
    generic map(registered_output_c => true)
    port map(clock_s(0), reset_n_s(0), done_s(1));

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
