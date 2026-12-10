library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

library nsl_signal_generator, nsl_fixed_point;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;

-- One NCO with a constant increment and, when asked, random
-- backpressure. Sample n must be the sinus of n increments, modulo 1,
-- with trimmed bits truncated, taken in the middle of its LSB: exactly
-- as the table rounds it when tolerance_c is 0, within tolerance_c
-- LSBs otherwise.
entity chain is
  generic(
    increment_c : q_config_t;
    increment_turns_c : real;
    out_c : q_stream_config_t;
    scale_c : real;
    trim_bits_c : natural;
    implementation_c : string;
    tolerance_c : real;
    backpressure_c : boolean;
    samples_c : positive;
    salt_c : natural
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;
    done_o : out std_ulogic
    );
end entity;

architecture sim of chain is

  constant y_c : q_config_t := out_c.format;
  constant angle_lsb_c : integer := increment_c.lsb + trim_bits_c;
  constant increment_v_c : q_t := to_q(increment_c, increment_turns_c);

  signal out_m : master_t;
  signal out_s : slave_t;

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

  -- Angle of sample n, in the middle of its LSB
  function turns(n : natural) return real
  is
    constant step : real := to_real(increment_c, increment_v_c) * 2.0 ** (-increment_c.lsb);
    variable phase : real;
  begin
    -- Phase in increment LSBs, exact in a real for these sizes
    phase := step * real(n);
    phase := phase - floor(phase / 2.0 ** (-increment_c.lsb)) * 2.0 ** (-increment_c.lsb);
    phase := floor(phase / 2.0 ** trim_bits_c) * 2.0 ** angle_lsb_c;
    return phase + 2.0 ** (angle_lsb_c - 1);
  end function;

  function clamp(v : real) return real
  is
  begin
    return realmax(min_real(y_c), realmin(max_real(y_c), v));
  end function;

begin

  dut: nsl_signal_generator.nco.nco_sinus
    generic map(
      increment_c => increment_c,
      out_c => out_c,
      scale_c => scale_c,
      trim_bits_c => trim_bits_c,
      implementation_c => implementation_c
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_i,
      angle_increment_i => increment_v_c,
      out_o => out_m,
      out_i => out_s
      );

  sink: process
    variable cycle : natural := 0;
  begin
    out_s <= accept(out_c, false);
    wait until reset_n_i = '1';
    loop
      wait until falling_edge(clock_i);
      out_s <= accept(out_c, not backpressure_c or mix(cycle, salt_c) mod 3 /= 0);
      cycle := cycle + 1;
    end loop;
  end process;

  check: process
    constant magnitude_c : q_config_t := q_config(
      y_c.msb - 1, y_c.lsb, false, y_c.round, Q_OVERFLOW_SATURATE);
    variable results : natural := 0;
    variable got, want, ideal, t : real;
  begin
    done_o <= '0';
    wait until reset_n_i = '1';
    while results < samples_c
    loop
      wait until rising_edge(clock_i);
      if is_taken(out_c, out_m, out_s) then
        t := turns(results);
        got := to_real(y_c, sample(out_c, out_m));
        ideal := sin(MATH_2_PI * t) * scale_c;
        if tolerance_c = 0.0 then
          want := to_real(magnitude_c, to_q(magnitude_c, abs(ideal)));
          if t >= 0.5 then
            want := -want;
          end if;
          assert got = want
            report "sample " & integer'image(results) & " at " & real'image(t)
              & " turns: got " & real'image(got) & ", want " & real'image(want)
            severity failure;
        else
          assert abs(got - clamp(ideal)) <= tolerance_c * epsilon(y_c)
            report "sample " & integer'image(results) & " at " & real'image(t)
              & " turns: got " & real'image(got) & ", want " & real'image(ideal)
            severity failure;
        end if;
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
  signal done_s : std_ulogic_vector(0 to 2);

begin

  table: entity work.chain
    generic map(
      increment_c => uq(-1, -20), increment_turns_c => 0.0123456,
      out_c => q_stream_config(sq(0, -11)),
      scale_c => 1.0, trim_bits_c => 10, implementation_c => "table",
      tolerance_c => 0.0, backpressure_c => true, samples_c => 3000, salt_c => 1)
    port map(clock_s, reset_n_s, done_s(0));

  -- Running backwards
  table_backwards: entity work.chain
    generic map(
      increment_c => sq(-2, -16), increment_turns_c => -0.0371,
      out_c => q_stream_config(sq(0, -9, Q_ROUND_HALF_UP), ready => false),
      scale_c => 0.8, trim_bits_c => 4, implementation_c => "table",
      tolerance_c => 0.0, backpressure_c => false, samples_c => 3000, salt_c => 2)
    port map(clock_s, reset_n_s, done_s(1));

  cordic: entity work.chain
    generic map(
      increment_c => uq(-3, -18), increment_turns_c => 0.1003,
      out_c => q_stream_config(sq(0, -12, Q_ROUND_HALF_UP)),
      scale_c => 0.9, trim_bits_c => 2, implementation_c => "cordic",
      tolerance_c => 1.0, backpressure_c => true, samples_c => 1000, salt_c => 3)
    port map(clock_s, reset_n_s, done_s(2));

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
