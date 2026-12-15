library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

library nsl_signal_generator, nsl_fixed_point, nsl_simulation;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.complex.all;
use nsl_fixed_point.stream.all;
use nsl_simulation.logging.all;

-- One converter fed pseudo-random samples and corner cases, beats
-- coming spacing_c cycles apart or more. Results are compared to the
-- exact polar coordinates of the quantized input. Angles are only
-- checked for samples of a magnitude of a quarter of full scale or
-- more, where the CORDIC precision does not depend on the magnitude.
entity chain is
  generic(
    channels_c : positive;
    samples_per_beat_c : positive;
    magnitude_format_c : q_config_t;
    angle_format_c : q_config_t;
    scale_c : real;
    spacing_c : positive;
    -- Tolerances, in LSBs
    magnitude_tolerance_c : real;
    angle_tolerance_c : real;
    beats_c : positive;
    salt_c : natural
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;
    done_o : out std_ulogic
    );
end entity;

architecture sim of chain is

  constant x_c : q_config_t := sq(0, -11);

  constant in_c : q_stream_config_t := q_stream_config(
    x_c, channels => channels_c, samples_per_beat => samples_per_beat_c,
    is_complex => true, ready => false);
  constant magnitude_c : q_stream_config_t := q_stream_config(
    magnitude_format_c, channels => channels_c, samples_per_beat => samples_per_beat_c,
    ready => false);
  constant angle_c : q_stream_config_t := q_stream_config(
    angle_format_c, channels => channels_c, samples_per_beat => samples_per_beat_c,
    ready => false);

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

  type corner_t is array (natural range <>) of integer;
  -- Pairs of re, im in LSBs
  constant corners_c : corner_t := (
    -2048, 0,     -2048, -2048,  2047, 2047,   0, 2047,
    0, -2048,     2047, 0,       2047, -1,     -2048, 1,
    -2048, -1,    1, 0,          0, 0,         -1, -1,
    1500, -1500,  -700, 1900,    -2048, 2047,  3, -2);

  -- Sample n of channel ch, re or im, in LSBs
  function value(n, ch : natural; imaginary : boolean) return integer is
  begin
    if n < corners_c'length / 2 then
      return corners_c(2 * n + boolean'pos(imaginary));
    end if;
    return mix(n, salt_c * 64 + ch * 2 + boolean'pos(imaginary)) mod 4096 - 2048;
  end function;

  signal in_m, magnitude_m, angle_m : master_t;

begin

  dut: nsl_signal_generator.trigonometry.polar_cordic
    generic map(in_c => in_c, magnitude_c => magnitude_c, angle_c => angle_c,
                scale_c => scale_c, spacing_c => spacing_c)
    port map(clock_i => clock_i, reset_n_i => reset_n_i,
             in_i => in_m, magnitude_o => magnitude_m, angle_o => angle_m);

  stim: process
    variable v : q_complex_vector(0 to channels_c * samples_per_beat_c - 1);
    variable n : natural;
  begin
    in_m <= transfer_defaults(in_c);
    wait until reset_n_i = '1';
    for b in 0 to beats_c - 1
    loop
      for i in 1 to mix(b, salt_c + 5) mod 3 - 1
      loop
        wait until falling_edge(clock_i);
        in_m <= transfer(in_c, v, valid => false);
      end loop;
      wait until falling_edge(clock_i);
      for s in 0 to samples_per_beat_c - 1
      loop
        n := b * samples_per_beat_c + s;
        for ch in 0 to channels_c - 1
        loop
          v(s * channels_c + ch) := to_complex(x_c,
                                               real(value(n, ch, false)) * 2.0 ** x_c.lsb,
                                               real(value(n, ch, true)) * 2.0 ** x_c.lsb);
        end loop;
      end loop;
      in_m <= transfer(in_c, v);
      for i in 1 to spacing_c - 1
      loop
        wait until falling_edge(clock_i);
        in_m <= transfer(in_c, v, valid => false);
      end loop;
      if spacing_c = 1 then
        wait until rising_edge(clock_i);
      end if;
    end loop;
    wait until falling_edge(clock_i);
    in_m <= transfer(in_c, v, valid => false);
    wait;
  end process;

  check: process
    constant mq_c : real := 2.0 ** magnitude_format_c.lsb;
    constant aq_c : real := 2.0 ** angle_format_c.lsb;
    variable beat, n : natural := 0;
    variable re, im, m, a, got, e : real;
    variable worst_m, worst_a : real := 0.0;
  begin
    done_o <= '0';
    wait until reset_n_i = '1';
    while beat < beats_c
    loop
      wait until rising_edge(clock_i);
      assert is_valid(magnitude_c, magnitude_m) = is_valid(angle_c, angle_m)
        report "outputs are not valid together"
        severity failure;
      if is_valid(magnitude_c, magnitude_m) then
        for s in 0 to samples_per_beat_c - 1
        loop
          n := beat * samples_per_beat_c + s;
          for ch in 0 to channels_c - 1
          loop
            re := real(value(n, ch, false)) * 2.0 ** x_c.lsb;
            im := real(value(n, ch, true)) * 2.0 ** x_c.lsb;
            m := sqrt(re * re + im * im);

            got := to_real(magnitude_format_c, sample(magnitude_c, magnitude_m, ch, s));
            e := abs(got - scale_c * m) / mq_c;
            worst_m := realmax(worst_m, e);
            assert e <= magnitude_tolerance_c
              report "sample " & integer'image(n) & " of channel " & integer'image(ch)
              & ": magnitude " & real'image(got) & ", want " & real'image(scale_c * m)
              severity failure;

            if m >= 0.25 then
              a := arctan(im, re) / MATH_2_PI;
              got := to_real(angle_format_c, sample(angle_c, angle_m, ch, s));
              -- Circular distance in turns
              e := got - a;
              e := e - floor(e + 0.5);
              e := abs(e) / aq_c;
              worst_a := realmax(worst_a, e);
              assert e <= angle_tolerance_c
                report "sample " & integer'image(n) & " of channel " & integer'image(ch)
                & ": angle " & real'image(got) & ", want " & real'image(a)
                severity failure;
            end if;
          end loop;
        end loop;
        beat := beat + 1;
      end if;
    end loop;

    log_info("worst magnitude error " & real'image(worst_m)
             & " LSB, angle " & real'image(worst_a) & " LSB");
    done_o <= '1';
    wait;
  end process;

end architecture;

library ieee;
use ieee.std_logic_1164.all;

library nsl_simulation, nsl_fixed_point;
use nsl_fixed_point.fixed_point.all;

entity tb is
end entity;

architecture sim of tb is

  signal clock_s, reset_n_s : std_ulogic;
  signal done_s : std_ulogic_vector(0 to 3);

begin

  pipeline: entity work.chain
    generic map(channels_c => 1, samples_per_beat_c => 1,
                magnitude_format_c => uq(0, -12, Q_ROUND_HALF_UP),
                angle_format_c => uq(-1, -14, Q_ROUND_HALF_UP),
                scale_c => 0.7, spacing_c => 1,
                magnitude_tolerance_c => 0.75, angle_tolerance_c => 0.75,
                beats_c => 1000, salt_c => 1)
    port map(clock_s, reset_n_s, done_s(0));

  iterative: entity work.chain
    generic map(channels_c => 2, samples_per_beat_c => 1,
                magnitude_format_c => uq(1, -11, Q_ROUND_HALF_UP),
                angle_format_c => sq(-1, -12, Q_ROUND_HALF_UP),
                scale_c => 1.0, spacing_c => 20,
                magnitude_tolerance_c => 0.75, angle_tolerance_c => 0.75,
                beats_c => 300, salt_c => 2)
    port map(clock_s, reset_n_s, done_s(1));

  several_units: entity work.chain
    generic map(channels_c => 1, samples_per_beat_c => 2,
                magnitude_format_c => sq(1, -12, Q_ROUND_HALF_UP),
                angle_format_c => uq(-1, -16, Q_ROUND_HALF_UP),
                scale_c => 1.0, spacing_c => 4,
                magnitude_tolerance_c => 0.75, angle_tolerance_c => 0.75,
                beats_c => 500, salt_c => 3)
    port map(clock_s, reset_n_s, done_s(2));

  truncated: entity work.chain
    generic map(channels_c => 1, samples_per_beat_c => 1,
                magnitude_format_c => uq(0, -8),
                angle_format_c => uq(-1, -10),
                scale_c => 0.5, spacing_c => 3,
                magnitude_tolerance_c => 1.25, angle_tolerance_c => 1.25,
                beats_c => 500, salt_c => 4)
    port map(clock_s, reset_n_s, done_s(3));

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
