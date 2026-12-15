library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

library nsl_dsp, nsl_fixed_point, nsl_math;
use nsl_math.real_ext.all;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.complex.all;
use nsl_fixed_point.stream.all;
use nsl_dsp.fir_design.all;

-- One decimator fed pseudo-random samples with random gaps. The
-- output format holds results exactly, so a model in reals is
-- compared for equality.
entity chain is
  generic(
    channels_c : positive;
    samples_per_beat_c : positive;
    is_complex_c : boolean;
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
  constant coef_lsb_c : integer := -16;
  constant taps_c : positive := halfband_taps(50.0, 0.15);
  constant coefs_c : real_vector(0 to taps_c - 1) := halfband(taps_c, kaiser_beta(50.0));
  constant y_c : q_config_t := sq(1, x_c.lsb + coef_lsb_c);

  constant in_c : q_stream_config_t := q_stream_config(
    x_c, channels => channels_c, samples_per_beat => samples_per_beat_c,
    is_complex => is_complex_c, ready => false);
  constant out_c : q_stream_config_t := q_stream_config(
    y_c, channels => channels_c, samples_per_beat => (samples_per_beat_c + 1) / 2,
    is_complex => is_complex_c, ready => false);

  constant parts_c : positive := in_c.lanes / (channels_c * samples_per_beat_c);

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

  -- Sample n of filter f, full scale for some
  function value(n : integer; f : natural) return real
  is
    variable k : integer;
  begin
    if n < 0 then
      return 0.0;
    end if;
    k := mix(n, salt_c * 64 + f) mod 4096 - 2048;
    if mix(n, salt_c + f + 99) mod 16 = 0 then
      k := -2048;
    end if;
    return real(k) / 2048.0;
  end function;

  function quantized return real_vector
  is
    variable ret : real_vector(coefs_c'range);
    variable c : q_config_t;
  begin
    for k in ret'range
    loop
      c := q_config(real_config(abs(coefs_c(k)), coef_lsb_c).msb + 1, coef_lsb_c,
                    true, Q_ROUND_HALF_EVEN, Q_OVERFLOW_ASSERT);
      ret(k) := to_real(c, to_q(c, coefs_c(k)));
    end loop;
    return ret;
  end function;

  constant hq_c : real_vector(coefs_c'range) := quantized;

  function want(m : natural; f : natural) return real
  is
    variable acc : real := 0.0;
  begin
    for k in hq_c'range
    loop
      acc := acc + hq_c(k) * value(2 * m + 1 - k, f);
    end loop;
    return acc;
  end function;

  signal in_m, out_m : master_t;

begin

  dut: nsl_dsp.fir.halfband_decimator
    generic map(in_c => in_c, out_c => out_c,
                coefs_c => coefs_c, coef_lsb_c => coef_lsb_c)
    port map(clock_i => clock_i, reset_n_i => reset_n_i,
             in_i => in_m, out_o => out_m);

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
            for p in 0 to parts_c - 1
            loop
              v(lane_index(in_c, ch, s, p = 1)) := to_q(x_c, value(n, ch * parts_c + p));
            end loop;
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
    constant results_c : natural := beats_c * samples_per_beat_c / 2 / out_c.samples_per_beat;
    variable beat : natural := 0;
    variable m : natural;
    variable got : real;
    variable z : q_complex_t;
  begin
    done_o <= '0';
    wait until reset_n_i = '1';
    while beat < results_c
    loop
      wait until rising_edge(clock_i);
      if is_valid(out_c, out_m) then
        for j in 0 to out_c.samples_per_beat - 1
        loop
          m := beat * out_c.samples_per_beat + j;
          for ch in 0 to channels_c - 1
          loop
            for p in 0 to parts_c - 1
            loop
              if is_complex_c then
                z := complex_sample(out_c, out_m, ch, j);
                if p = 0 then
                  got := to_real(y_c, z.re);
                else
                  got := to_real(y_c, z.im);
                end if;
              else
                got := to_real(y_c, sample(out_c, out_m, ch, j));
              end if;
              assert got = want(m, ch * parts_c + p)
                report "result " & integer'image(m) & " of channel " & integer'image(ch)
                & " part " & integer'image(p)
                & ": got " & real'image(got) & ", want " & real'image(want(m, ch * parts_c + p))
                severity failure;
            end loop;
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

library nsl_simulation;

entity tb is
end entity;

architecture sim of tb is

  signal clock_s, reset_n_s : std_ulogic;
  signal done_s : std_ulogic_vector(0 to 3);

begin

  real_single: entity work.chain
    generic map(channels_c => 1, samples_per_beat_c => 1, is_complex_c => false,
                beats_c => 400, salt_c => 1)
    port map(clock_s, reset_n_s, done_s(0));

  real_wide: entity work.chain
    generic map(channels_c => 2, samples_per_beat_c => 4, is_complex_c => false,
                beats_c => 200, salt_c => 2)
    port map(clock_s, reset_n_s, done_s(1));

  complex_pair: entity work.chain
    generic map(channels_c => 1, samples_per_beat_c => 2, is_complex_c => true,
                beats_c => 200, salt_c => 3)
    port map(clock_s, reset_n_s, done_s(2));

  complex_single: entity work.chain
    generic map(channels_c => 2, samples_per_beat_c => 1, is_complex_c => true,
                beats_c => 400, salt_c => 4)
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
