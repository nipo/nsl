library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

library nsl_dsp, nsl_fixed_point;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;

-- One gaussian filter on steps between plateaus, with random gaps and,
-- when asked, random backpressure.  What a gaussian shaping filter must
-- do is checked: never leave the range spanned by its input, move
-- monotonically on a step, settle back to a plateau exactly, and rise
-- from 10% to 90% of a step within a factor of two of a true gaussian
-- of the same bandwidth-time product: the approximations are slower.
entity chain is
  generic(
    in_c : q_stream_config_t;
    out_c : q_stream_config_t;
    symbol_sample_count_c : positive;
    bt_c : real;
    method_c : string;
    backpressure_c : boolean;
    salt_c : natural
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;
    done_o : out std_ulogic
    );
end entity;

architecture sim of chain is

  constant x_c : q_config_t := in_c.format;
  constant plateau_c : positive := 20 * symbol_sample_count_c;
  type real_vector is array (natural range <>) of real;
  constant levels_c : real_vector(0 to 3) := (
    0.0, max_real(x_c), min_real(x_c), 0.25 * max_real(x_c));
  constant samples_c : positive := levels_c'length * plateau_c;

  -- 10% to 90% rise of a gaussian filter step response, in symbols
  constant rise_c : real := 2.0 * 1.2816 * sqrt(log(2.0)) / (MATH_2_PI * bt_c);

  signal in_m, out_m : master_t;
  signal in_s, out_s : slave_t;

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

  -- Input level of sample i, as quantized
  function level(i : natural) return real
  is
  begin
    return to_real(x_c, to_q(x_c, levels_c(i / plateau_c)));
  end function;

begin

  dut: nsl_dsp.gaussian.gaussian_filter
    generic map(
      in_c => in_c,
      out_c => out_c,
      symbol_sample_count_c => symbol_sample_count_c,
      bt_c => bt_c,
      approximation_method_c => method_c
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_i,
      in_i => in_m,
      in_o => in_s,
      out_o => out_m,
      out_i => out_s
      );

  stim: process
    variable n, gaps : natural := 0;
  begin
    in_m <= transfer_defaults(in_c);
    wait until reset_n_i = '1';
    while n < samples_c
    loop
      wait until falling_edge(clock_i);
      if mix(n + gaps, salt_c + 3) mod 3 = 0 then
        gaps := gaps + 1;
        in_m <= transfer(in_c, zero(x_c), valid => false);
      else
        in_m <= transfer(in_c, to_q(x_c, level(n)));
        loop
          wait until rising_edge(clock_i);
          exit when is_ready(in_c, in_s);
        end loop;
        n := n + 1;
      end if;
    end loop;
    wait until falling_edge(clock_i);
    in_m <= transfer(in_c, zero(x_c), valid => false);
    wait;
  end process;

  sink: process
    variable cycle : natural := 0;
  begin
    out_s <= accept(out_c, false);
    wait until reset_n_i = '1';
    loop
      wait until falling_edge(clock_i);
      out_s <= accept(out_c, not backpressure_c or mix(cycle, salt_c + 11) mod 4 /= 0);
      cycle := cycle + 1;
    end loop;
  end process;

  check: process
    variable results : natural := 0;
    variable y, previous, from, target, lo, hi : real := 0.0;
    variable low_at, high_at : integer;
    variable rise : real;
  begin
    done_o <= '0';
    wait until reset_n_i = '1';
    while results < samples_c
    loop
      wait until rising_edge(clock_i);
      if not backpressure_c then
        assert is_ready(in_c, in_s)
          report "input stalled without backpressure"
          severity failure;
      end if;
      if is_taken(out_c, out_m, out_s) then
        y := to_real(out_c.format, sample(out_c, out_m));
        target := level(results);
        if results mod plateau_c = 0 then
          from := previous;
          low_at := -1;
          high_at := -1;
        end if;
        lo := realmin(from, target);
        hi := realmax(from, target);

        assert y >= lo and y <= hi
          report "result " & integer'image(results) & ": " & real'image(y)
            & " out of [" & real'image(lo) & ", " & real'image(hi) & "]"
          severity failure;
        assert results mod plateau_c = 0 or (target >= from and y >= previous)
          or (target <= from and y <= previous)
          report "result " & integer'image(results) & ": " & real'image(y)
            & " goes back from " & real'image(previous)
          severity failure;

        if from /= target then
          if low_at < 0 and abs(y - from) >= 0.1 * abs(target - from) then
            low_at := results;
          end if;
          if high_at < 0 and abs(y - from) >= 0.9 * abs(target - from) then
            high_at := results;
            rise := real(high_at - low_at) / real(symbol_sample_count_c);
            assert rise > 0.5 * rise_c and rise < 2.0 * rise_c
              report method_c & ": rises in " & real'image(rise)
                & " symbols, a gaussian would in " & real'image(rise_c)
              severity failure;
          end if;
        end if;

        if results mod plateau_c = plateau_c - 1 then
          assert y = target
            report "plateau " & integer'image(results / plateau_c)
              & " settled at " & real'image(y) & " rather than " & real'image(target)
            severity failure;
        end if;

        previous := y;
        results := results + 1;
      end if;
    end loop;

    done_o <= '1';
    wait;
  end process;

end architecture;

library ieee;
use ieee.std_logic_1164.all;

library nsl_simulation, nsl_fixed_point;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;

entity tb is
end entity;

architecture sim of tb is

  signal clock_s, reset_n_s : std_ulogic;
  signal done_s : std_ulogic_vector(0 to 5);

begin

  box16: entity work.chain
    generic map(
      in_c => q_stream_config(sq(0, -11)),
      out_c => q_stream_config(sq(0, -11)),
      symbol_sample_count_c => 16, bt_c => 0.5, method_c => "box",
      backpressure_c => true, salt_c => 1)
    port map(clock_s, reset_n_s, done_s(0));

  rc16: entity work.chain
    generic map(
      in_c => q_stream_config(sq(0, -11)),
      out_c => q_stream_config(sq(0, -11)),
      symbol_sample_count_c => 16, bt_c => 0.5, method_c => "rc",
      backpressure_c => true, salt_c => 2)
    port map(clock_s, reset_n_s, done_s(1));

  -- A box chain with holes in its lengths.
  box40: entity work.chain
    generic map(
      in_c => q_stream_config(uq(0, -9), ready => false),
      out_c => q_stream_config(uq(0, -9), ready => false),
      symbol_sample_count_c => 40, bt_c => 0.3, method_c => "box",
      backpressure_c => false, salt_c => 3)
    port map(clock_s, reset_n_s, done_s(2));

  rc40: entity work.chain
    generic map(
      in_c => q_stream_config(uq(0, -9), ready => false),
      out_c => q_stream_config(uq(0, -9), ready => false),
      symbol_sample_count_c => 40, bt_c => 0.3, method_c => "rc",
      backpressure_c => false, salt_c => 4)
    port map(clock_s, reset_n_s, done_s(3));

  -- A finer output.
  box_fine: entity work.chain
    generic map(
      in_c => q_stream_config(sq(0, -7)),
      out_c => q_stream_config(sq(0, -15)),
      symbol_sample_count_c => 8, bt_c => 0.5, method_c => "box",
      backpressure_c => true, salt_c => 5)
    port map(clock_s, reset_n_s, done_s(4));

  rc_fine: entity work.chain
    generic map(
      in_c => q_stream_config(sq(0, -7)),
      out_c => q_stream_config(sq(0, -15)),
      symbol_sample_count_c => 8, bt_c => 0.5, method_c => "rc",
      backpressure_c => true, salt_c => 6)
    port map(clock_s, reset_n_s, done_s(5));

  watchdog: process
  begin
    wait for 2 ms;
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
