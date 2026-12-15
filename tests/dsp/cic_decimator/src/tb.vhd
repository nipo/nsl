library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_dsp, nsl_fixed_point;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;
use nsl_dsp.cic.all;

-- One decimator fed pseudo-random samples, with long runs of full
-- scale to wrap integrators, and random gaps when asked. Results are
-- compared to the direct convolution, rounded into the output format.
entity chain is
  generic(
    stages_c : positive;
    decimation_c : positive;
    differential_delay_c : positive;
    channels_c : positive;
    is_complex_c : boolean;
    samples_per_beat_c : positive := 1;
    -- Output format is the input one rather than the exact one
    truncated_c : boolean;
    gaps_c : boolean;
    results_c : positive;
    salt_c : natural
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;
    done_o : out std_ulogic
    );
end entity;

architecture sim of chain is

  constant x_c : q_config_t := sq(0, -9);
  constant growth_c : natural := cic_growth(stages_c, decimation_c, differential_delay_c);

  function out_format return q_config_t is
  begin
    if truncated_c then
      return x_c;
    end if;
    return sq(x_c.msb, x_c.lsb - growth_c);
  end function;

  constant y_c : q_config_t := out_format;
  constant parts_c : positive := 1 + boolean'pos(is_complex_c);
  constant filters_c : positive := channels_c * parts_c;
  constant rm_c : positive := decimation_c * differential_delay_c;
  constant taps_c : positive := stages_c * (rm_c - 1) + 1;

  constant in_c : q_stream_config_t := q_stream_config(
    x_c, channels => channels_c, samples_per_beat => samples_per_beat_c,
    is_complex => is_complex_c, ready => false);
  constant out_c : q_stream_config_t := q_stream_config(
    y_c, channels => channels_c, is_complex => is_complex_c, ready => false);

  type integer_vector is array (natural range <>) of integer;

  -- N moving sums of R * M samples
  function response return integer_vector is
    variable h, next_h : integer_vector(0 to taps_c - 1) := (others => 0);
  begin
    h(0) := 1;
    for s in 1 to stages_c
    loop
      next_h := (others => 0);
      for k in h'range
      loop
        for d in 0 to rm_c - 1
        loop
          if k + d < taps_c then
            next_h(k + d) := next_h(k + d) + h(k);
          end if;
        end loop;
      end loop;
      h := next_h;
    end loop;
    return h;
  end function;

  constant h_c : integer_vector(0 to taps_c - 1) := response;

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

  -- Sample n of filter f as an integer count of LSBs
  function value(n : integer; f : natural) return integer is
  begin
    if n < 0 then
      return 0;
    end if;
    case mix(n / 64, salt_c * 16 + f) mod 4 is
      when 0 => return -512;
      when 1 => return 511;
      when others => return mix(n, salt_c * 16 + f + 7) mod 1024 - 512;
    end case;
  end function;

  function want(m : natural; f : natural) return real
  is
    variable acc : real := 0.0;
  begin
    for k in h_c'range
    loop
      acc := acc + real(h_c(k)) * real(value(decimation_c * m + decimation_c - 1 - k, f));
    end loop;
    return acc * 2.0 ** (x_c.lsb - growth_c);
  end function;

  signal in_m, out_m : master_t;

begin

  dut: nsl_dsp.cic.cic_decimator
    generic map(in_c => in_c, out_c => out_c, stages_c => stages_c,
                decimation_c => decimation_c,
                differential_delay_c => differential_delay_c)
    port map(clock_i => clock_i, reset_n_i => reset_n_i,
             in_i => in_m, out_o => out_m);

  stim: process
    variable n, gaps : natural := 0;
    variable v : q_vector(0 to in_c.lanes - 1);
  begin
    in_m <= transfer_defaults(in_c);
    wait until reset_n_i = '1';
    loop
      wait until falling_edge(clock_i);
      if gaps_c and mix(n + gaps, salt_c + 3) mod 3 = 0 then
        gaps := gaps + 1;
        in_m <= transfer(in_c, v, valid => false);
      else
        for s in 0 to samples_per_beat_c - 1
        loop
          for ch in 0 to channels_c - 1
          loop
            for p in 0 to parts_c - 1
            loop
              v(lane_index(in_c, ch, s, p = 1))
                := to_q(x_c, real(value(n + s, ch * parts_c + p)) * 2.0 ** x_c.lsb);
            end loop;
          end loop;
        end loop;
        in_m <= transfer(in_c, v);
        n := n + samples_per_beat_c;
      end if;
    end loop;
  end process;

  check: process
    variable m : natural := 0;
    variable got, expected : real;
    variable z : q_vector(0 to out_c.lanes - 1);
  begin
    done_o <= '0';
    wait until reset_n_i = '1';
    while m < results_c
    loop
      wait until rising_edge(clock_i);
      if is_valid(out_c, out_m) then
        z := samples(out_c, out_m);
        for ch in 0 to channels_c - 1
        loop
          for p in 0 to parts_c - 1
          loop
            got := to_real(y_c, z(lane_index(out_c, ch, 0, p = 1)));
            expected := to_real(y_c, to_q(y_c, want(m, ch * parts_c + p)));
            assert got = expected
              report "result " & integer'image(m) & " of filter " & integer'image(ch * parts_c + p)
              & ": got " & real'image(got) & ", want " & real'image(expected)
              severity failure;
          end loop;
        end loop;
        m := m + 1;
      end if;
    end loop;

    done_o <= '1';
    wait;
  end process;

end architecture;

library ieee;
use ieee.std_logic_1164.all;

library nsl_simulation, nsl_dsp;
use nsl_dsp.cic.all;

entity tb is
end entity;

architecture sim of tb is

  signal clock_s, reset_n_s : std_ulogic;
  signal done_s : std_ulogic_vector(0 to 7);

begin

  b: process
  begin
    assert cic_growth(3, 8) = 9 and cic_growth(4, 5, 2) = 14 and cic_growth(1, 1, 3) = 2
      report "cic_growth" severity failure;
    assert cic_dc_gain(3, 8) = 1.0 and cic_dc_gain(4, 5, 2) = 10000.0 / 16384.0
      report "cic_dc_gain" severity failure;
    wait;
  end process;

  power_of_two: entity work.chain
    generic map(stages_c => 3, decimation_c => 8, differential_delay_c => 1,
                channels_c => 1, is_complex_c => false, truncated_c => false,
                gaps_c => true, results_c => 300, salt_c => 1)
    port map(clock_s, reset_n_s, done_s(0));

  complex_delay: entity work.chain
    generic map(stages_c => 4, decimation_c => 5, differential_delay_c => 2,
                channels_c => 2, is_complex_c => true, truncated_c => false,
                gaps_c => true, results_c => 300, salt_c => 2)
    port map(clock_s, reset_n_s, done_s(1));

  truncated: entity work.chain
    generic map(stages_c => 2, decimation_c => 4, differential_delay_c => 1,
                channels_c => 1, is_complex_c => false, truncated_c => true,
                gaps_c => true, results_c => 300, salt_c => 3)
    port map(clock_s, reset_n_s, done_s(2));

  full_rate: entity work.chain
    generic map(stages_c => 5, decimation_c => 2, differential_delay_c => 1,
                channels_c => 1, is_complex_c => true, truncated_c => false,
                gaps_c => false, results_c => 500, salt_c => 4)
    port map(clock_s, reset_n_s, done_s(3));

  moving_sum: entity work.chain
    generic map(stages_c => 1, decimation_c => 1, differential_delay_c => 3,
                channels_c => 3, is_complex_c => false, truncated_c => false,
                gaps_c => false, results_c => 500, salt_c => 5)
    port map(clock_s, reset_n_s, done_s(4));

  pair_even: entity work.chain
    generic map(stages_c => 4, decimation_c => 8, differential_delay_c => 1,
                channels_c => 1, is_complex_c => false, samples_per_beat_c => 2,
                truncated_c => false, gaps_c => true, results_c => 300, salt_c => 6)
    port map(clock_s, reset_n_s, done_s(5));

  pair_odd: entity work.chain
    generic map(stages_c => 3, decimation_c => 5, differential_delay_c => 2,
                channels_c => 2, is_complex_c => true, samples_per_beat_c => 2,
                truncated_c => false, gaps_c => true, results_c => 300, salt_c => 7)
    port map(clock_s, reset_n_s, done_s(6));

  pair_full_rate: entity work.chain
    generic map(stages_c => 5, decimation_c => 2, differential_delay_c => 1,
                channels_c => 1, is_complex_c => false, samples_per_beat_c => 2,
                truncated_c => false, gaps_c => false, results_c => 500, salt_c => 8)
    port map(clock_s, reset_n_s, done_s(7));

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
