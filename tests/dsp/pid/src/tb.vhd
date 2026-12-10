library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

library nsl_dsp, nsl_fixed_point;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;

-- One controller on a scripted run of measures (constant error,
-- tracking, overshoot, windup and recovery) followed by pseudo-random
-- ones, with random gaps and, when asked, random backpressure. Values
-- and gains are exactly representable, so a model in reals is
-- compared for equality.
entity chain is
  generic(
    kind_c : string;
    ready_c : boolean;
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

  constant x_c : q_config_t := sq(4, -2);
  constant gain_c : q_config_t := sq(1, -4);
  constant in_c : q_stream_config_t := q_stream_config(x_c, ready => ready_c);
  constant out_c : q_stream_config_t := q_stream_config(sq(9, -6), ready => ready_c);

  constant set_point_c : real := 2.0;
  constant kp_c : real := 0.5;
  constant ki_c : real := 0.25;
  constant kd_c : real := 1.0;
  constant kd2_c : real := -0.75;
  constant low_c : real := -1.5;
  constant high_c : real := 2.5;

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

  function measure(n : natural) return real
  is
  begin
    if n < 6 then
      return 0.0;
    elsif n < 12 then
      return 2.0;
    elsif n < 20 then
      return 3.5;
    elsif n < 28 then
      return -2.0;
    elsif n < 34 then
      return 6.0;
    end if;
    return real(mix(n, salt_c) mod 64 - 32) * 0.25;
  end function;

  function window(v, lo, hi : real) return real
  is
  begin
    return realmax(lo, realmin(hi, v));
  end function;

begin

  use_pid: if kind_c /= "pdd2"
  generate
    function ki return real is
    begin
      if kind_c = "p" then
        return 0.0;
      end if;
      return ki_c;
    end function;
  begin
    full: if kind_c = "pid"
    generate
      dut: nsl_dsp.pid.pid_controller
        generic map(in_c => in_c, out_c => out_c,
                    kp_c => gain_c, ki_c => gain_c, kd_c => gain_c)
        port map(
          clock_i => clock_i, reset_n_i => reset_n_i,
          set_point_i => to_q(x_c, set_point_c),
          kp_i => to_q(gain_c, kp_c), ki_i => to_q(gain_c, ki_c), kd_i => to_q(gain_c, kd_c),
          in_i => in_m, in_o => in_s, out_o => out_m, out_i => out_s);
    end generate;

    -- ki and kd left out
    p_only: if kind_c = "p"
    generate
      dut: nsl_dsp.pid.pid_controller
        generic map(in_c => in_c, out_c => out_c, kp_c => gain_c)
        port map(
          clock_i => clock_i, reset_n_i => reset_n_i,
          set_point_i => to_q(x_c, set_point_c),
          kp_i => to_q(gain_c, kp_c),
          in_i => in_m, in_o => in_s, out_o => out_m, out_i => out_s);
    end generate;

    limited: if kind_c = "limited"
    generate
      dut: nsl_dsp.pid.pid_controller
        generic map(in_c => in_c, out_c => out_c,
                    kp_c => gain_c, ki_c => gain_c, kd_c => gain_c)
        port map(
          clock_i => clock_i, reset_n_i => reset_n_i,
          set_point_i => to_q(x_c, set_point_c),
          kp_i => to_q(gain_c, kp_c), ki_i => to_q(gain_c, ki_c), kd_i => to_q(gain_c, kd_c),
          control_min_i => to_q(out_c.format, low_c),
          control_max_i => to_q(out_c.format, high_c),
          in_i => in_m, in_o => in_s, out_o => out_m, out_i => out_s);
    end generate;
  end generate;

  -- Set point left out: regulates the measure to zero
  use_pdd2: if kind_c = "pdd2"
  generate
    dut: nsl_dsp.pid.pdd2_controller
      generic map(in_c => in_c, out_c => out_c,
                  kp_c => gain_c, kd_c => gain_c, kd2_c => gain_c)
      port map(
        clock_i => clock_i, reset_n_i => reset_n_i,
        kp_i => to_q(gain_c, kp_c), kd_i => to_q(gain_c, kd_c), kd2_i => to_q(gain_c, kd2_c),
        in_i => in_m, in_o => in_s, out_o => out_m, out_i => out_s);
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
        in_m <= transfer(in_c, to_q(x_c, measure(n)));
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
    variable results : natural := 0;
    variable lo, hi, e, e_1, e_2, i, want, got : real := 0.0;
  begin
    done_o <= '0';
    if kind_c = "limited" then
      lo := low_c;
      hi := high_c;
    else
      lo := min_real(out_c.format);
      hi := max_real(out_c.format);
    end if;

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
        if kind_c = "pdd2" then
          e := -measure(results);
          want := kp_c * e + kd_c * (e - e_1) + kd2_c * (e - 2.0 * e_1 + e_2);
        else
          e := set_point_c - measure(results);
          if kind_c = "p" then
            want := kp_c * e;
          else
            i := window(i + ki_c * e, lo, hi);
            want := window(kp_c * e + i + kd_c * (e - e_1), lo, hi);
          end if;
        end if;
        e_2 := e_1;
        e_1 := e;

        got := to_real(out_c.format, sample(out_c, out_m));
        assert got = want
          report kind_c & " result " & integer'image(results)
            & ": got " & real'image(got) & ", want " & real'image(want)
          severity failure;
        results := results + 1;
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

  pid: entity work.chain
    generic map(kind_c => "pid", ready_c => true, backpressure_c => true,
                samples_c => 500, salt_c => 1)
    port map(clock_s, reset_n_s, done_s(0));

  pid_no_ready: entity work.chain
    generic map(kind_c => "pid", ready_c => false, backpressure_c => false,
                samples_c => 500, salt_c => 2)
    port map(clock_s, reset_n_s, done_s(1));

  p: entity work.chain
    generic map(kind_c => "p", ready_c => true, backpressure_c => true,
                samples_c => 300, salt_c => 3)
    port map(clock_s, reset_n_s, done_s(2));

  limited: entity work.chain
    generic map(kind_c => "limited", ready_c => true, backpressure_c => true,
                samples_c => 500, salt_c => 4)
    port map(clock_s, reset_n_s, done_s(3));

  pdd2: entity work.chain
    generic map(kind_c => "pdd2", ready_c => true, backpressure_c => true,
                samples_c => 500, salt_c => 5)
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
