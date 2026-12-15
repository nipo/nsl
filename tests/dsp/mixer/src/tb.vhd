library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_dsp, nsl_fixed_point;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.complex.all;
use nsl_fixed_point.stream.all;

-- One block fed pseudo-random samples with random gaps, results
-- compared to a model rounding exact values into the output format.
entity chain is
  generic(
    kind_c : string;
    channels_c : positive;
    samples_per_beat_c : positive;
    in_complex_c : boolean;
    y_c : q_config_t;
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

  constant x_c : q_config_t := sq(0, -7);

  constant in_c : q_stream_config_t := q_stream_config(
    x_c, channels => channels_c, samples_per_beat => samples_per_beat_c,
    is_complex => in_complex_c, ready => false);
  constant out_c : q_stream_config_t := q_stream_config(
    y_c, channels => channels_c, samples_per_beat => samples_per_beat_c,
    is_complex => true, ready => false);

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

  -- Part of sample n of a channel, full scale for some
  function value(n, ch : natural; imaginary : boolean) return real
  is
    variable k : integer;
    variable salt : natural := salt_c * 64 + ch * 2;
  begin
    if imaginary then
      if not in_complex_c then
        return 0.0;
      end if;
      salt := salt + 1;
    end if;
    k := mix(n, salt) mod 256 - 128;
    if mix(n, salt + 999) mod 8 = 0 then
      k := -128;
    end if;
    return real(k) / 128.0;
  end function;

  signal in_m, out_m : master_t;

begin

  up: if kind_c = "up" or kind_c = "down" generate
    dut: nsl_dsp.mixer.quarter_rate_mixer
      generic map(in_c => in_c, out_c => out_c, up_c => kind_c = "up")
      port map(clock_i => clock_i, reset_n_i => reset_n_i,
               in_i => in_m, out_o => out_m);
  end generate;

  conj: if kind_c = "conjugate" generate
    dut: nsl_dsp.mixer.conjugate
      generic map(in_c => in_c, out_c => out_c)
      port map(clock_i => clock_i, reset_n_i => reset_n_i,
               in_i => in_m, out_o => out_m);
  end generate;

  stim: process
    variable b, gaps : natural := 0;
    variable v : q_vector(0 to in_c.lanes - 1);
    variable n : natural;
  begin
    in_m <= transfer_defaults(in_c);
    wait until reset_n_i = '1';
    while b < beats_c
    loop
      wait until falling_edge(clock_i);
      if mix(b + gaps, salt_c + 3) mod 4 = 0 then
        gaps := gaps + 1;
        in_m <= transfer(in_c, v, valid => false);
      else
        for s in 0 to samples_per_beat_c - 1
        loop
          n := b * samples_per_beat_c + s;
          for ch in 0 to channels_c - 1
          loop
            v(lane_index(in_c, ch, s)) := to_q(x_c, value(n, ch, false));
            if in_complex_c then
              v(lane_index(in_c, ch, s, true)) := to_q(x_c, value(n, ch, true));
            end if;
          end loop;
        end loop;
        in_m <= transfer(in_c, v);
        b := b + 1;
      end if;
    end loop;
    wait until falling_edge(clock_i);
    in_m <= transfer(in_c, v, valid => false);
    wait;
  end process;

  check: process
    variable beat, n, rot : natural := 0;
    variable re, im, want_re, want_im : real;
    variable z : q_complex_t;
  begin
    done_o <= '0';
    wait until reset_n_i = '1';
    while beat < beats_c
    loop
      wait until rising_edge(clock_i);
      if is_valid(out_c, out_m) then
        for s in 0 to samples_per_beat_c - 1
        loop
          n := beat * samples_per_beat_c + s;
          for ch in 0 to channels_c - 1
          loop
            re := value(n, ch, false);
            im := value(n, ch, true);
            if kind_c = "conjugate" then
              want_re := re;
              want_im := -im;
            else
              -- Multiply by j ** n or (-j) ** n
              if kind_c = "up" then
                rot := n mod 4;
              else
                rot := (4 - n mod 4) mod 4;
              end if;
              case rot is
                when 0 => want_re := re; want_im := im;
                when 1 => want_re := -im; want_im := re;
                when 2 => want_re := -re; want_im := -im;
                when others => want_re := im; want_im := -re;
              end case;
            end if;

            z := complex_sample(out_c, out_m, ch, s);
            assert to_real(y_c, z.re) = to_real(y_c, to_q(y_c, want_re))
              and to_real(y_c, z.im) = to_real(y_c, to_q(y_c, want_im))
              report kind_c & " sample " & integer'image(n) & " of channel " & integer'image(ch)
              & ": got " & real'image(to_real(y_c, z.re)) & " + j " & real'image(to_real(y_c, z.im))
              & ", want " & real'image(want_re) & " + j " & real'image(want_im)
              severity failure;
          end loop;
        end loop;
        beat := beat + 1;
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

entity tb is
end entity;

architecture sim of tb is

  signal clock_s, reset_n_s : std_ulogic;
  signal done_s : std_ulogic_vector(0 to 5);

begin

  up_real: entity work.chain
    generic map(kind_c => "up", channels_c => 1, samples_per_beat_c => 1, in_complex_c => false,
                y_c => sq(1, -7), beats_c => 200, salt_c => 1)
    port map(clock_s, reset_n_s, done_s(0));

  down_real: entity work.chain
    generic map(kind_c => "down", channels_c => 2, samples_per_beat_c => 3, in_complex_c => false,
                y_c => sq(1, -7), beats_c => 200, salt_c => 2)
    port map(clock_s, reset_n_s, done_s(1));

  up_complex: entity work.chain
    generic map(kind_c => "up", channels_c => 2, samples_per_beat_c => 2, in_complex_c => true,
                y_c => sq(1, -7), beats_c => 200, salt_c => 3)
    port map(clock_s, reset_n_s, done_s(2));

  down_complex_truncated: entity work.chain
    generic map(kind_c => "down", channels_c => 1, samples_per_beat_c => 5, in_complex_c => true,
                y_c => sq(0, -4, Q_ROUND_TRUNCATE, Q_OVERFLOW_SATURATE), beats_c => 200, salt_c => 4)
    port map(clock_s, reset_n_s, done_s(3));

  conjugate: entity work.chain
    generic map(kind_c => "conjugate", channels_c => 3, samples_per_beat_c => 1, in_complex_c => true,
                y_c => sq(1, -7), beats_c => 200, salt_c => 5)
    port map(clock_s, reset_n_s, done_s(4));

  conjugate_truncated: entity work.chain
    generic map(kind_c => "conjugate", channels_c => 1, samples_per_beat_c => 2, in_complex_c => true,
                y_c => sq(0, -4, Q_ROUND_TRUNCATE, Q_OVERFLOW_SATURATE), beats_c => 200, salt_c => 6)
    port map(clock_s, reset_n_s, done_s(5));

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
