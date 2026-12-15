library ieee, nsl_math;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;
use nsl_math.real_ext.all;

library nsl_signal_generator, nsl_fixed_point;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.complex.all;
use nsl_fixed_point.stream.all;

-- One rectangular coordinates implementation on pseudo-random angles,
-- with random gaps and, when asked, random backpressure. Both parts
-- must be within tolerance_c LSBs of (cos, sin)(2π (a + lsb / 2)) *
-- scale_c, clamped to the output range. A tolerance of 0 asks for the
-- table's exact result: magnitudes rounded following the output
-- policy, then negated.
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
  signal scale_s : q_t;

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

  use_table: if implementation_c = "table"
  generate
    dut: nsl_signal_generator.trigonometry.rect_table
      generic map(
        in_c => in_c,
        out_c => out_c,
        scale_c => scale_c
        )
      port map(
        clock_i => clock_i,
        reset_n_i => reset_n_i,
        in_i => in_m,
        in_o => in_s,
        out_o => out_m,
        out_i => out_s
        );
  end generate;

  use_cordic: if implementation_c = "cordic"
  generate
    scale_s <= nsl_signal_generator.trigonometry.rect_cordic_scale(y_c, scale_c);

    dut: nsl_signal_generator.trigonometry.rect_cordic
      generic map(
        in_c => in_c,
        out_c => out_c
        )
      port map(
        clock_i => clock_i,
        reset_n_i => reset_n_i,
        scale_i => scale_s,
        in_i => in_m,
        in_o => in_s,
        out_o => out_m,
        out_i => out_s
        );
  end generate;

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
    variable got, ideal : real_vector(0 to 1);
    variable want, worst : real := 0.0;
    variable t : real;
    variable z : q_complex_t;
  begin
    done_o <= '0';
    wait until reset_n_i = '1';
    while results < samples_c
    loop
      wait until rising_edge(clock_i);
      if not backpressure_c and implementation_c = "table" then
        assert is_ready(in_c, in_s)
          report "input stalled without backpressure"
          severity failure;
      end if;
      if is_taken(out_c, out_m, out_s) then
        t := turns(results);
        z := complex_sample(out_c, out_m);
        got := (to_real(y_c, z.re), to_real(y_c, z.im));
        ideal := (cos(MATH_2_PI * t) * scale_c, sin(MATH_2_PI * t) * scale_c);
        for p in 0 to 1
        loop
          if tolerance_c = 0.0 then
            want := to_real(magnitude_c, to_q(magnitude_c, abs(ideal(p))));
            if ideal(p) < 0.0 then
              want := -want;
            end if;
            assert got(p) = want
              report implementation_c & " result " & integer'image(results)
                & " part " & integer'image(p)
                & " at " & real'image(t) & " turns: got " & real'image(got(p))
                & ", want " & real'image(want)
              severity failure;
          else
            worst := realmax(worst, abs(got(p) - clamp(ideal(p))) / epsilon(y_c));
            assert abs(got(p) - clamp(ideal(p))) <= tolerance_c * epsilon(y_c)
              report implementation_c & " result " & integer'image(results)
                & " part " & integer'image(p)
                & " at " & real'image(t) & " turns: got " & real'image(got(p))
                & ", want " & real'image(ideal(p))
              severity failure;
          end if;
        end loop;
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
  signal done_s : std_ulogic_vector(0 to 4);

begin

  table: entity work.chain
    generic map(
      in_c => q_stream_config(uq(-1, -10)),
      out_c => q_stream_config(sq(0, -11), is_complex => true),
      scale_c => 1.0, implementation_c => "table", tolerance_c => 0.0,
      backpressure_c => true, samples_c => 2000, salt_c => 1)
    port map(clock_s, reset_n_s, done_s(0));

  -- Integer bits of the angle are ignored, the result is scaled up.
  table_wide: entity work.chain
    generic map(
      in_c => q_stream_config(sq(1, -7), ready => false),
      out_c => q_stream_config(sq(3, -6, Q_ROUND_HALF_EVEN), is_complex => true, ready => false),
      scale_c => 5.0, implementation_c => "table", tolerance_c => 0.0,
      backpressure_c => false, samples_c => 1000, salt_c => 2)
    port map(clock_s, reset_n_s, done_s(1));

  table_truncate: entity work.chain
    generic map(
      in_c => q_stream_config(uq(-1, -5)),
      out_c => q_stream_config(sq(0, -9, Q_ROUND_TRUNCATE), is_complex => true),
      scale_c => 0.9, implementation_c => "table", tolerance_c => 0.0,
      backpressure_c => true, samples_c => 300, salt_c => 3)
    port map(clock_s, reset_n_s, done_s(2));

  cordic: entity work.chain
    generic map(
      in_c => q_stream_config(uq(-1, -16)),
      out_c => q_stream_config(sq(0, -13, Q_ROUND_HALF_UP), is_complex => true),
      scale_c => 0.75, implementation_c => "cordic", tolerance_c => 1.0,
      backpressure_c => true, samples_c => 300, salt_c => 4)
    port map(clock_s, reset_n_s, done_s(3));

  cordic_wide: entity work.chain
    generic map(
      in_c => q_stream_config(sq(0, -12)),
      out_c => q_stream_config(sq(2, -8), is_complex => true, ready => false),
      scale_c => 3.0, implementation_c => "cordic", tolerance_c => 1.5,
      backpressure_c => false, samples_c => 300, salt_c => 5)
    port map(clock_s, reset_n_s, done_s(4));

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
