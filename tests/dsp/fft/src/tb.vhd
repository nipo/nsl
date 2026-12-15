library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

library nsl_dsp, nsl_fixed_point, nsl_simulation;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.complex.all;
use nsl_fixed_point.stream.all;
use nsl_simulation.logging.all;
use nsl_dsp.fft.all;

-- One transform fed frames of random samples, full scale tones and
-- full scale constants, with random gaps. Bins are compared to the
-- direct transform of the quantized input.
entity chain is
  generic(
    size_l2_c : positive;
    inverse_c : boolean;
    natural_order_c : boolean;
    is_complex_c : boolean;
    -- Output LSBs dropped from the exact format
    dropped_c : natural;
    ram_min_depth_c : positive;
    tolerance_c : real;
    frames_c : positive;
    salt_c : natural
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;
    done_o : out std_ulogic
    );
end entity;

architecture sim of chain is

  constant n_c : positive := 2 ** size_l2_c;
  constant x_c : q_config_t := sq(0, -9);
  constant exact_c : q_config_t := fft_config(x_c, size_l2_c);
  constant y_c : q_config_t := sq(exact_c.msb, exact_c.lsb + dropped_c, Q_ROUND_HALF_EVEN);

  constant in_c : q_stream_config_t := q_stream_config(
    x_c, is_complex => is_complex_c, ready => false, last => true);
  constant out_c : q_stream_config_t := q_stream_config(
    y_c, is_complex => true, ready => false, last => true);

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

  -- Part of sample n, quantized
  function value(n : natural; imaginary : boolean) return real
  is
    constant f : natural := n / n_c;
    constant i : natural := n mod n_c;
    variable v : real;
  begin
    if imaginary and not is_complex_c then
      return 0.0;
    end if;
    case f mod 4 is
      when 0 =>
        v := -1.0;
      when 1 =>
        if imaginary then
          v := sin(MATH_2_PI * real(i * (f mod n_c)) / real(n_c));
        else
          v := cos(MATH_2_PI * real(i * (f mod n_c)) / real(n_c));
        end if;
      when others =>
        v := real(mix(n, salt_c * 2 + boolean'pos(imaginary)) mod 1024 - 512) / 512.0;
    end case;
    return to_real(x_c, to_q(sq(0, -9, Q_ROUND_HALF_EVEN, Q_OVERFLOW_SATURATE), v));
  end function;

  function bit_reversed(i : natural) return natural is
    variable u : unsigned(size_l2_c - 1 downto 0) := to_unsigned(i, size_l2_c);
    variable r : unsigned(size_l2_c - 1 downto 0);
  begin
    for b in 0 to size_l2_c - 1
    loop
      r(b) := u(size_l2_c - 1 - b);
    end loop;
    return to_integer(r);
  end function;

  signal in_m, out_m : master_t;

  function idle return master_t is
  begin
    if is_complex_c then
      return transfer(in_c, to_complex(zero(x_c), zero(x_c)), valid => false);
    end if;
    return transfer(in_c, zero(x_c), valid => false);
  end function;

begin

  dut: nsl_dsp.fft.fft_streaming
    generic map(in_c => in_c, out_c => out_c, size_l2_c => size_l2_c,
                inverse_c => inverse_c, natural_order_c => natural_order_c,
                ram_min_depth_c => ram_min_depth_c)
    port map(clock_i => clock_i, reset_n_i => reset_n_i,
             in_i => in_m, out_o => out_m);

  stim: process
    variable n, cycle : natural := 0;
  begin
    in_m <= transfer_defaults(in_c);
    wait until reset_n_i = '1';
    -- Two more frames flush the last checked one
    while n < (frames_c + 2) * n_c
    loop
      wait until falling_edge(clock_i);
      cycle := cycle + 1;
      if mix(cycle, salt_c + 3) mod 4 = 0 then
        in_m <= idle;
      else
        if is_complex_c then
          in_m <= transfer(in_c, to_complex(x_c, value(n, false), value(n, true)),
                           last => n mod n_c = n_c - 1);
        else
          in_m <= transfer(in_c, to_q(x_c, value(n, false)), last => n mod n_c = n_c - 1);
        end if;
        n := n + 1;
      end if;
    end loop;
    wait until falling_edge(clock_i);
    in_m <= idle;
    wait;
  end process;

  check: process
    constant q_c : real := 2.0 ** y_c.lsb;
    variable count, f, k : natural := 0;
    variable re, im, phase, e, worst : real := 0.0;
    variable z : q_complex_t;
  begin
    done_o <= '0';
    wait until reset_n_i = '1';
    while count < frames_c * n_c
    loop
      wait until rising_edge(clock_i);
      if is_valid(out_c, out_m) then
        f := count / n_c;
        if natural_order_c then
          k := count mod n_c;
        else
          k := bit_reversed(count mod n_c);
        end if;
        re := 0.0;
        im := 0.0;
        for i in 0 to n_c - 1
        loop
          phase := MATH_2_PI * real((i * k) mod n_c) / real(n_c);
          if not inverse_c then
            phase := -phase;
          end if;
          re := re + value(f * n_c + i, false) * cos(phase) - value(f * n_c + i, true) * sin(phase);
          im := im + value(f * n_c + i, false) * sin(phase) + value(f * n_c + i, true) * cos(phase);
        end loop;
        z := complex_sample(out_c, out_m);
        e := realmax(abs(to_real(y_c, z.re) - re), abs(to_real(y_c, z.im) - im)) / q_c;
        worst := realmax(worst, e);
        assert e <= tolerance_c
          report "frame " & integer'image(f) & " bin " & integer'image(k)
          & ": got " & real'image(to_real(y_c, z.re)) & " + j " & real'image(to_real(y_c, z.im))
          & ", want " & real'image(re) & " + j " & real'image(im)
          severity failure;
        assert is_last(out_c, out_m) = (count mod n_c = n_c - 1)
          report "frame " & integer'image(f) & ": wrong TLAST"
          severity failure;
        count := count + 1;
      end if;
    end loop;

    log_info("N = " & integer'image(n_c) & ": worst error " & real'image(worst) & " LSB");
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

  small: entity work.chain
    generic map(size_l2_c => 3, inverse_c => false, natural_order_c => true,
                is_complex_c => true, dropped_c => 0, ram_min_depth_c => 16,
                tolerance_c => 1.0, frames_c => 12, salt_c => 1)
    port map(clock_s, reset_n_s, done_s(0));

  reversed_inverse: entity work.chain
    generic map(size_l2_c => 6, inverse_c => true, natural_order_c => false,
                is_complex_c => true, dropped_c => 0, ram_min_depth_c => 16,
                tolerance_c => 1.0, frames_c => 8, salt_c => 2)
    port map(clock_s, reset_n_s, done_s(1));

  large_scaled: entity work.chain
    generic map(size_l2_c => 8, inverse_c => false, natural_order_c => true,
                is_complex_c => true, dropped_c => 8, ram_min_depth_c => 16,
                tolerance_c => 1.0, frames_c => 6, salt_c => 3)
    port map(clock_s, reset_n_s, done_s(2));

  real_input: entity work.chain
    generic map(size_l2_c => 4, inverse_c => false, natural_order_c => false,
                is_complex_c => false, dropped_c => 2, ram_min_depth_c => 2,
                tolerance_c => 1.0, frames_c => 12, salt_c => 4)
    port map(clock_s, reset_n_s, done_s(3));

  pair: entity work.chain
    generic map(size_l2_c => 1, inverse_c => false, natural_order_c => true,
                is_complex_c => true, dropped_c => 0, ram_min_depth_c => 16,
                tolerance_c => 1.0, frames_c => 40, salt_c => 5)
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
