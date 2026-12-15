library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_dsp, nsl_fixed_point, nsl_math;
use nsl_math.real_ext.all;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;

-- One filter fed pseudo-random samples, beats coming spacing_c cycles
-- apart or more. The output format holds results exactly, so a model
-- in reals is compared for equality.
entity chain is
  generic(
    channels_c : positive;
    is_complex_c : boolean;
    taps_c : positive;
    spacing_c : positive;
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
  constant coef_lsb_c : integer := -12;
  constant parts_c : positive := 1 + boolean'pos(is_complex_c);
  constant filters_c : positive := channels_c * parts_c;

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

  -- Coefficients in (-1, 1) with a few bits below coef_lsb_c
  function coefficients return real_vector is
    variable ret : real_vector(0 to taps_c - 1);
  begin
    for k in ret'range
    loop
      ret(k) := real(mix(k, salt_c + 77) mod 65536 - 32768) / 32768.0;
    end loop;
    return ret;
  end function;

  constant coefs_c : real_vector(0 to taps_c - 1) := coefficients;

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

  function growth return natural is
    variable sum : real := 0.0;
    variable bits : natural := 0;
  begin
    for k in hq_c'range
    loop
      sum := sum + abs(hq_c(k));
    end loop;
    while 2.0 ** bits < sum
    loop
      bits := bits + 1;
    end loop;
    return bits;
  end function;

  constant y_c : q_config_t := sq(growth, x_c.lsb + coef_lsb_c);

  constant in_c : q_stream_config_t := q_stream_config(
    x_c, channels => channels_c, is_complex => is_complex_c, ready => false);
  constant out_c : q_stream_config_t := q_stream_config(
    y_c, channels => channels_c, is_complex => is_complex_c, ready => false);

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

  function want(n, f : natural) return real
  is
    variable acc : real := 0.0;
  begin
    for k in hq_c'range
    loop
      acc := acc + hq_c(k) * value(n - k, f);
    end loop;
    return acc;
  end function;

  signal in_m, out_m : master_t;

begin

  dut: nsl_dsp.fir.fir_multiplexed
    generic map(in_c => in_c, out_c => out_c, coefs_c => coefs_c,
                coef_lsb_c => coef_lsb_c, spacing_c => spacing_c)
    port map(clock_i => clock_i, reset_n_i => reset_n_i,
             in_i => in_m, out_o => out_m);

  stim: process
    variable v : q_vector(0 to in_c.lanes - 1);
  begin
    in_m <= transfer_defaults(in_c);
    wait until reset_n_i = '1';
    for n in 0 to beats_c - 1
    loop
      -- Extra gaps on some beats
      for i in 1 to mix(n, salt_c + 5) mod 3 - 1
      loop
        wait until falling_edge(clock_i);
        in_m <= transfer(in_c, v, valid => false);
      end loop;
      wait until falling_edge(clock_i);
      for ch in 0 to channels_c - 1
      loop
        for p in 0 to parts_c - 1
        loop
          v(lane_index(in_c, ch, 0, p = 1)) := to_q(x_c, value(n, ch * parts_c + p));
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
    variable n : natural := 0;
    variable got : real;
    variable z : q_vector(0 to out_c.lanes - 1);
  begin
    done_o <= '0';
    wait until reset_n_i = '1';
    while n < beats_c
    loop
      wait until rising_edge(clock_i);
      if is_valid(out_c, out_m) then
        z := samples(out_c, out_m);
        for ch in 0 to channels_c - 1
        loop
          for p in 0 to parts_c - 1
          loop
            got := to_real(y_c, z(lane_index(out_c, ch, 0, p = 1)));
            assert got = want(n, ch * parts_c + p)
              report "result " & integer'image(n) & " of filter " & integer'image(ch * parts_c + p)
              & ": got " & real'image(got) & ", want " & real'image(want(n, ch * parts_c + p))
              severity failure;
          end loop;
        end loop;
        n := n + 1;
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
  signal done_s : std_ulogic_vector(0 to 4);

begin

  groups: entity work.chain
    generic map(channels_c => 4, is_complex_c => false, taps_c => 7,
                spacing_c => 4, beats_c => 150, salt_c => 1)
    port map(clock_s, reset_n_s, done_s(0));

  uneven: entity work.chain
    generic map(channels_c => 3, is_complex_c => true, taps_c => 16,
                spacing_c => 5, beats_c => 150, salt_c => 2)
    port map(clock_s, reset_n_s, done_s(1));

  parallel: entity work.chain
    generic map(channels_c => 2, is_complex_c => false, taps_c => 5,
                spacing_c => 1, beats_c => 300, salt_c => 3)
    port map(clock_s, reset_n_s, done_s(2));

  single_multiplier: entity work.chain
    generic map(channels_c => 2, is_complex_c => false, taps_c => 5,
                spacing_c => 12, beats_c => 100, salt_c => 4)
    port map(clock_s, reset_n_s, done_s(3));

  segments: entity work.chain
    generic map(channels_c => 1, is_complex_c => true, taps_c => 11,
                spacing_c => 7, beats_c => 150, salt_c => 5)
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
