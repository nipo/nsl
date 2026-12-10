library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

library nsl_signal_generator, nsl_fixed_point;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;

-- One sinus implementation on pseudo-random angles, with random gaps
-- and, when asked, random backpressure. Results must be within
-- tolerance_c LSBs of sin(2π (a + lsb / 2)) * scale_c, clamped to the
-- output range: below 1 for rounding to nearest, below 1.5 for
-- truncation. A tolerance of 0 asks for the table's exact result:
-- the magnitude rounded following the output policy, then negated.
entity chain is
  generic(
    in_c : q_stream_config_t;
    out_c : q_stream_config_t;
    scale_c : real;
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

  constant x_c : q_config_t := in_c.format;
  constant y_c : q_config_t := out_c.format;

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

  function angle(i : natural) return q_t
  is
    variable bits : std_ulogic_vector(width(x_c) - 1 downto 0);
  begin
    for b in bits'range
    loop
      if mix(i * 64 + b, salt_c) mod 2 = 1 then
        bits(b) := '1';
      else
        bits(b) := '0';
      end if;
    end loop;
    return from_suv(x_c, bits);
  end function;

  function turns(i : natural) return real
  is
    variable t : real := to_real(x_c, angle(i)) + 2.0 ** (x_c.lsb - 1);
  begin
    return t - floor(t);
  end function;

  function clamp(v : real) return real
  is
  begin
    return realmax(min_real(y_c), realmin(max_real(y_c), v));
  end function;

begin

  dut: nsl_signal_generator.sinus.sinus_stream
    generic map(
      in_c => in_c,
      out_c => out_c,
      scale_c => scale_c,
      implementation_c => implementation_c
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
      if mix(n + gaps, salt_c + 3) mod 4 = 0 then
        gaps := gaps + 1;
        in_m <= transfer(in_c, zero(x_c), valid => false);
      else
        in_m <= transfer(in_c, angle(n));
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
      out_s <= accept(out_c, not backpressure_c or mix(cycle, salt_c + 11) mod 3 /= 0);
      cycle := cycle + 1;
    end loop;
  end process;

  check: process
    constant magnitude_c : q_config_t := q_config(
      y_c.msb - 1, y_c.lsb, false, y_c.round, Q_OVERFLOW_SATURATE);
    variable results : natural := 0;
    variable got, want, ideal, worst : real := 0.0;
    variable t : real;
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
        t := turns(results);
        got := to_real(y_c, sample(out_c, out_m));
        ideal := sin(MATH_2_PI * t) * scale_c;
        if tolerance_c = 0.0 then
          want := to_real(magnitude_c, to_q(magnitude_c, abs(ideal)));
          if t >= 0.5 then
            want := -want;
          end if;
          assert got = want
            report implementation_c & " result " & integer'image(results)
              & " at " & real'image(t) & " turns: got " & real'image(got)
              & ", want " & real'image(want)
            severity failure;
        else
          worst := realmax(worst, abs(got - clamp(ideal)) / epsilon(y_c));
          assert abs(got - clamp(ideal)) <= tolerance_c * epsilon(y_c)
            report implementation_c & " result " & integer'image(results)
              & " at " & real'image(t) & " turns: got " & real'image(got)
              & ", want " & real'image(ideal)
            severity failure;
        end if;
        results := results + 1;
      end if;
    end loop;

    report implementation_c & " worst error " & real'image(worst) & " LSB";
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
  signal done_s : std_ulogic_vector(0 to 6);

begin

  table: entity work.chain
    generic map(
      in_c => q_stream_config(uq(-1, -10)),
      out_c => q_stream_config(sq(0, -11)),
      scale_c => 1.0, implementation_c => "table", tolerance_c => 0.0,
      backpressure_c => true, samples_c => 2000, salt_c => 1)
    port map(clock_s, reset_n_s, done_s(0));

  -- Integer bits of the angle are ignored, the result is scaled up.
  table_wide: entity work.chain
    generic map(
      in_c => q_stream_config(sq(1, -8), ready => false),
      out_c => q_stream_config(sq(3, -6, Q_ROUND_HALF_EVEN), ready => false),
      scale_c => 5.0, implementation_c => "table", tolerance_c => 0.0,
      backpressure_c => false, samples_c => 1000, salt_c => 2)
    port map(clock_s, reset_n_s, done_s(1));

  table_truncate: entity work.chain
    generic map(
      in_c => q_stream_config(uq(-1, -6)),
      out_c => q_stream_config(sq(0, -9, Q_ROUND_TRUNCATE)),
      scale_c => 0.9, implementation_c => "table", tolerance_c => 0.0,
      backpressure_c => true, samples_c => 500, salt_c => 3)
    port map(clock_s, reset_n_s, done_s(2));

  interpolated: entity work.chain
    generic map(
      in_c => q_stream_config(uq(-1, -20)),
      out_c => q_stream_config(sq(0, -15, Q_ROUND_HALF_UP, Q_OVERFLOW_SATURATE)),
      scale_c => 1.0, implementation_c => "table_interpolated", tolerance_c => 1.0,
      backpressure_c => true, samples_c => 2000, salt_c => 4)
    port map(clock_s, reset_n_s, done_s(3));

  -- An angle coarser than the table.
  interpolated_coarse: entity work.chain
    generic map(
      in_c => q_stream_config(sq(0, -8), ready => false),
      out_c => q_stream_config(sq(0, -11), ready => false),
      scale_c => 0.5, implementation_c => "table_interpolated", tolerance_c => 1.5,
      backpressure_c => false, samples_c => 1000, salt_c => 5)
    port map(clock_s, reset_n_s, done_s(4));

  cordic: entity work.chain
    generic map(
      in_c => q_stream_config(uq(-1, -16)),
      out_c => q_stream_config(sq(0, -13, Q_ROUND_HALF_UP)),
      scale_c => 0.75, implementation_c => "cordic", tolerance_c => 1.0,
      backpressure_c => true, samples_c => 1000, salt_c => 6)
    port map(clock_s, reset_n_s, done_s(5));

  cordic_wide: entity work.chain
    generic map(
      in_c => q_stream_config(sq(0, -12), ready => false),
      out_c => q_stream_config(sq(2, -8), ready => false),
      scale_c => 3.0, implementation_c => "cordic", tolerance_c => 1.5,
      backpressure_c => false, samples_c => 1000, salt_c => 7)
    port map(clock_s, reset_n_s, done_s(6));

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
