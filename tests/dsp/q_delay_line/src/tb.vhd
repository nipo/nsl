library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_dsp, nsl_fixed_point;
use nsl_fixed_point.fixed_point.all;

-- One delay line pushed numbered values with random gaps, its output
-- checked at every push. Midway, it is reset and numbering restarts.
entity chain is
  generic(
    depth_c : positive;
    ram_min_depth_c : positive;
    pushes_c : positive;
    salt_c : natural
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;
    done_o : out std_ulogic
    );
end entity;

architecture sim of chain is

  constant x_c : q_config_t := sq(9, 0);

  function mix(a, b : natural) return natural
  is
    variable x : unsigned(31 downto 0);
  begin
    x := to_unsigned(a, 32) xor rotate_left(to_unsigned(b + 16#5bd1#, 32), 16);
    x := resize(x * to_unsigned(16#045d9f3b#, 32), 32);
    x := x xor shift_right(x, 16);
    x := resize(x * to_unsigned(16#045d9f3b#, 32), 32);
    x := x xor shift_right(x, 16);
    return to_integer(x(30 downto 0));
  end function;

  -- Lane l of push n, zero before the first one
  function value(n : integer; l : natural) return real is
  begin
    if n < 0 then
      return 0.0;
    end if;
    return real((n * 3 + l * 101 + salt_c) mod 1000 - 500);
  end function;

  signal push_s, local_reset_n_s, reset_n_s : std_ulogic;
  signal in_s, out_s : q_vector(0 to 1);

begin

  dut: nsl_dsp.delay_line.q_delay_line
    generic map(format_c => x_c, lanes_c => 2, depth_c => depth_c,
                ram_min_depth_c => ram_min_depth_c)
    port map(clock_i => clock_i, reset_n_i => reset_n_s,
             push_i => push_s, value_i => in_s, value_o => out_s);

  reset_n_s <= reset_n_i and local_reset_n_s;

  stim: process
    variable n, cycle : natural := 0;
    variable restarted : boolean := false;
  begin
    done_o <= '0';
    local_reset_n_s <= '1';
    push_s <= '0';
    in_s <= (others => zero(x_c));
    wait until reset_n_i = '1';
    while n < pushes_c
    loop
      wait until falling_edge(clock_i);
      cycle := cycle + 1;
      if mix(cycle, salt_c) mod 3 = 0 then
        push_s <= '0';
      else
        push_s <= '1';
        in_s <= (to_q(x_c, value(n, 0)), to_q(x_c, value(n, 1)));
        wait until rising_edge(clock_i);
        for l in 0 to 1
        loop
          assert to_real(x_c, out_s(l)) = value(n - depth_c, l)
            report "push " & integer'image(n) & " lane " & integer'image(l)
            & ": got " & real'image(to_real(x_c, out_s(l)))
            & ", want " & real'image(value(n - depth_c, l))
            severity failure;
        end loop;
        n := n + 1;
        if n = pushes_c / 2 and not restarted then
          restarted := true;
          n := 0;
          wait until falling_edge(clock_i);
          push_s <= '0';
          local_reset_n_s <= '0';
          wait until falling_edge(clock_i);
          local_reset_n_s <= '1';
        end if;
      end if;
    end loop;
    wait until falling_edge(clock_i);
    push_s <= '0';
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

  signal clock_s, reset_n_s : std_ulogic;
  signal done_s : std_ulogic_vector(0 to 4);

begin

  single: entity work.chain
    generic map(depth_c => 1, ram_min_depth_c => 16, pushes_c => 200, salt_c => 1)
    port map(clock_s, reset_n_s, done_s(0));

  registers: entity work.chain
    generic map(depth_c => 5, ram_min_depth_c => 16, pushes_c => 200, salt_c => 2)
    port map(clock_s, reset_n_s, done_s(1));

  ram_pair: entity work.chain
    generic map(depth_c => 2, ram_min_depth_c => 2, pushes_c => 200, salt_c => 3)
    port map(clock_s, reset_n_s, done_s(2));

  ram_power: entity work.chain
    generic map(depth_c => 16, ram_min_depth_c => 16, pushes_c => 300, salt_c => 4)
    port map(clock_s, reset_n_s, done_s(3));

  ram_odd: entity work.chain
    generic map(depth_c => 37, ram_min_depth_c => 16, pushes_c => 400, salt_c => 5)
    port map(clock_s, reset_n_s, done_s(4));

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
      clock_o(0) => clock_s,
      reset_n_o(0) => reset_n_s,
      done_i => done_s
      );

end architecture;
