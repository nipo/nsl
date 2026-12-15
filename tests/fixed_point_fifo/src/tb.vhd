library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_fixed_point, nsl_data;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.serialization.all;
use nsl_fixed_point.stream.all;
use nsl_data.endian.all;

-- Stream FIFO: beats with random gaps and random backpressure must come
-- out in order, samples and sideband unchanged.
entity fifo_check is
  generic(
    clock_count_c : integer range 1 to 2;
    depth_c : positive;
    counters_c : boolean := false;
    beats_c : positive;
    salt_c : natural
    );
  port(
    clock_i : in std_ulogic_vector(0 to clock_count_c - 1);
    reset_n_i : in std_ulogic;
    done_o : out std_ulogic
    );
end entity;

architecture sim of fifo_check is

  constant format_c : q_config_t := sq(11, -6);
  constant config_c : q_stream_config_t := q_stream_config(
    format => format_c, samples_per_beat => 2,
    serial => q_serial(bytes => 3, alignment => Q_ALIGN_LEFT, endian => ENDIAN_BIG),
    user => 3, id => 2, last => true);

  signal in_m, out_m : master_t;
  signal in_s, out_s : slave_t;
  signal in_free_s : integer range 0 to depth_c;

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

  function beat(n : natural; valid : boolean := true) return master_t
  is
    constant s : q_vector(0 to 1) := (
      from_suv(format_c, std_ulogic_vector(to_unsigned(mix(n, salt_c) mod 2 ** 18, 18))),
      from_suv(format_c, std_ulogic_vector(to_unsigned(mix(n, salt_c + 1) mod 2 ** 18, 18))));
  begin
    return transfer(config_c, s,
                    id => std_ulogic_vector(to_unsigned(n mod 4, 2)),
                    user => std_ulogic_vector(to_unsigned(mix(n, salt_c + 2) mod 8, 3)),
                    valid => valid,
                    last => n mod 5 = 4);
  end function;

  function in_clock return natural is
  begin
    return 0;
  end function;

  function out_clock return natural is
  begin
    return clock_count_c - 1;
  end function;

begin

  fifo: nsl_fixed_point.fifo.q_stream_fifo
    generic map(
      config_c => config_c,
      depth_c => depth_c,
      clock_count_c => clock_count_c,
      counters_c => counters_c
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_i,
      in_i => in_m,
      in_o => in_s,
      in_free_o => in_free_s,
      out_o => out_m,
      out_i => out_s
      );

  -- fifo_homogeneous is not ready on the first edge after reset while
  -- in_free_o already reads its capacity.
  counters: if counters_c generate
    process(clock_i(in_clock))
      variable running : boolean := false;
    begin
      if rising_edge(clock_i(in_clock)) then
        if running then
          assert (in_free_s /= 0) = is_ready(config_c, in_s)
            report "in_free_o = " & integer'image(in_free_s)
              & " while ready = " & boolean'image(is_ready(config_c, in_s))
            severity failure;
        end if;
        running := reset_n_i = '1';
      end if;
    end process;
  end generate;

  stim: process
    variable n, gaps : natural := 0;
  begin
    in_m <= transfer_defaults(config_c);
    wait until reset_n_i = '1';
    while n < beats_c
    loop
      wait until falling_edge(clock_i(in_clock));
      if mix(n + gaps, salt_c + 3) mod 3 = 0 then
        gaps := gaps + 1;
        in_m <= beat(n, valid => false);
      else
        in_m <= beat(n);
        loop
          wait until rising_edge(clock_i(in_clock));
          exit when is_ready(config_c, in_s);
        end loop;
        n := n + 1;
      end if;
    end loop;
    wait until falling_edge(clock_i(in_clock));
    in_m <= beat(n, valid => false);
    wait;
  end process;

  sink: process
    variable cycle : natural := 0;
  begin
    out_s <= accept(config_c, false);
    wait until reset_n_i = '1';
    loop
      wait until falling_edge(clock_i(out_clock));
      out_s <= accept(config_c, mix(cycle, salt_c + 11) mod 3 /= 0);
      cycle := cycle + 1;
    end loop;
  end process;

  check: process
    variable n : natural := 0;
    variable want : master_t;
    variable got_s, want_s : q_vector(0 to 1);
  begin
    done_o <= '0';
    wait until reset_n_i = '1';
    while n < beats_c
    loop
      wait until rising_edge(clock_i(out_clock));
      if is_taken(config_c, out_m, out_s) then
        want := beat(n);
        got_s := samples(config_c, out_m);
        want_s := samples(config_c, want);
        for l in got_s'range
        loop
          assert to_suv(format_c, got_s(l)) = to_suv(format_c, want_s(l))
            report "beat " & integer'image(n) & " lane " & integer'image(l)
              & ": got " & to_string(format_c, got_s(l))
              & ", expected " & to_string(format_c, want_s(l))
            severity failure;
        end loop;
        assert id(config_c, out_m) = id(config_c, want)
          and user(config_c, out_m) = user(config_c, want)
          and is_last(config_c, out_m) = is_last(config_c, want)
          report "beat " & integer'image(n) & ": sideband mismatch"
          severity failure;
        n := n + 1;
      end if;
    end loop;

    for i in 0 to 20
    loop
      wait until rising_edge(clock_i(out_clock));
      assert not is_valid(config_c, out_m)
        report "extra beat"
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

  signal clock_s : std_ulogic_vector(0 to 1);
  signal reset_n_s : std_ulogic_vector(0 to 1);
  signal done_s : std_ulogic_vector(0 to 3);

begin

  -- fifo_auto picks LUT RAM, a register slice, block RAM for
  -- counters, block RAM for two clocks.
  fifo_1: entity work.fifo_check
    generic map(clock_count_c => 1, depth_c => 8, beats_c => 400, salt_c => 1)
    port map(clock_s(0 to 0), reset_n_s(0), done_s(0));

  fifo_slice: entity work.fifo_check
    generic map(clock_count_c => 1, depth_c => 2, beats_c => 400, salt_c => 3)
    port map(clock_s(0 to 0), reset_n_s(0), done_s(1));

  fifo_counters: entity work.fifo_check
    generic map(clock_count_c => 1, depth_c => 8, counters_c => true, beats_c => 400, salt_c => 4)
    port map(clock_s(0 to 0), reset_n_s(0), done_s(2));

  fifo_2: entity work.fifo_check
    generic map(clock_count_c => 2, depth_c => 8, beats_c => 400, salt_c => 2)
    port map(clock_s, reset_n_s(0), done_s(3));

  watchdog: process
  begin
    wait for 1 ms;
    assert false report "timeout" severity failure;
    wait;
  end process;

  simdrv: nsl_simulation.driver.simulation_driver
    generic map(
      clock_count => 2,
      reset_count => 2,
      done_count => done_s'length
      )
    port map(
      clock_period(0) => 10 ns,
      clock_period(1) => 7 ns,
      reset_duration => (others => 32 ns),
      clock_o => clock_s,
      reset_n_o => reset_n_s,
      done_i => done_s
      );

end architecture;
