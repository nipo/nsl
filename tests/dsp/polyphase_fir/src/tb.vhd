library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_dsp, nsl_fixed_point, nsl_math;
use nsl_math.real_ext.all;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;

-- One filter fed pseudo-random samples with random gaps. The output
-- format holds results exactly, so a model in reals is compared for
-- equality.
entity chain is
  generic(
    branches_c : positive;
    coef_count_c : positive;
    is_complex_c : boolean;
    ram_min_depth_c : positive;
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

  constant m_c : positive := branches_c;
  constant x_c : q_config_t := sq(0, -11);
  constant coef_lsb_c : integer := -12;
  constant parts_c : positive := 1 + boolean'pos(is_complex_c);
  constant taps_c : positive := (coef_count_c + m_c - 1) / m_c;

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

  function coefficients return real_vector is
    variable ret : real_vector(0 to coef_count_c - 1);
  begin
    for r in ret'range
    loop
      ret(r) := real(mix(r, salt_c + 77) mod 65536 - 32768) / 32768.0 / real(taps_c);
    end loop;
    return ret;
  end function;

  constant coefs_c : real_vector(0 to coef_count_c - 1) := coefficients;

  -- Quantized, padded with zeros
  function h(r : natural) return real
  is
    variable c : q_config_t;
  begin
    if r >= coef_count_c then
      return 0.0;
    end if;
    c := q_config(real_config(abs(coefs_c(r)), coef_lsb_c).msb + 1, coef_lsb_c,
                  true, Q_ROUND_HALF_EVEN, Q_OVERFLOW_ASSERT);
    return to_real(c, to_q(c, coefs_c(r)));
  end function;

  constant y_c : q_config_t := sq(4, x_c.lsb + coef_lsb_c);

  constant in_c : q_stream_config_t := q_stream_config(
    x_c, is_complex => is_complex_c, ready => false, last => true);
  constant out_c : q_stream_config_t := q_stream_config(
    y_c, is_complex => is_complex_c, ready => false, last => true);

  function value(n : integer; p : natural) return real
  is
    variable k : integer;
  begin
    if n < 0 then
      return 0.0;
    end if;
    k := mix(n, salt_c * 64 + p) mod 4096 - 2048;
    if mix(n, salt_c + p + 99) mod 16 = 0 then
      k := -2048;
    end if;
    return real(k) / 2048.0;
  end function;

  function want(n, p : natural) return real
  is
    variable acc : real := 0.0;
  begin
    for k in 0 to taps_c - 1
    loop
      acc := acc + h(k * m_c + m_c - 1 - n mod m_c) * value(n - k * m_c, p);
    end loop;
    return acc;
  end function;

  signal in_m, out_m : master_t;

begin

  dut: nsl_dsp.fir.polyphase_fir
    generic map(in_c => in_c, out_c => out_c, branches_c => m_c, coefs_c => coefs_c,
                coef_lsb_c => coef_lsb_c, ram_min_depth_c => ram_min_depth_c)
    port map(clock_i => clock_i, reset_n_i => reset_n_i,
             in_i => in_m, out_o => out_m);

  stim: process
    variable v : q_vector(0 to in_c.lanes - 1);
    variable n, cycle : natural := 0;
  begin
    in_m <= transfer_defaults(in_c);
    wait until reset_n_i = '1';
    while n < samples_c
    loop
      wait until falling_edge(clock_i);
      cycle := cycle + 1;
      if mix(cycle, salt_c + 3) mod 4 = 0 then
        in_m <= transfer(in_c, v, valid => false);
      else
        for p in 0 to parts_c - 1
        loop
          v(p) := to_q(x_c, value(n, p));
        end loop;
        in_m <= transfer(in_c, v, last => n mod m_c = m_c - 1);
        n := n + 1;
      end if;
    end loop;
    wait until falling_edge(clock_i);
    in_m <= transfer(in_c, v, valid => false);
    wait;
  end process;

  check: process
    variable n : natural := 0;
    variable got : real;
  begin
    done_o <= '0';
    wait until reset_n_i = '1';
    while n < samples_c
    loop
      wait until rising_edge(clock_i);
      if is_valid(out_c, out_m) then
        for p in 0 to parts_c - 1
        loop
          got := to_real(y_c, samples(out_c, out_m)(p));
          assert got = want(n, p)
            report "result " & integer'image(n) & " part " & integer'image(p)
            & ": got " & real'image(got) & ", want " & real'image(want(n, p))
            severity failure;
        end loop;
        assert is_last(out_c, out_m) = (n mod m_c = m_c - 1)
          report "result " & integer'image(n) & ": wrong TLAST"
          severity failure;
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
  signal done_s : std_ulogic_vector(0 to 3);

begin

  small: entity work.chain
    generic map(branches_c => 4, coef_count_c => 12, is_complex_c => false,
                ram_min_depth_c => 16, samples_c => 400, salt_c => 1)
    port map(clock_s, reset_n_s, done_s(0));

  ram_complex: entity work.chain
    generic map(branches_c => 8, coef_count_c => 40, is_complex_c => true,
                ram_min_depth_c => 4, samples_c => 600, salt_c => 2)
    port map(clock_s, reset_n_s, done_s(1));

  plain: entity work.chain
    generic map(branches_c => 1, coef_count_c => 6, is_complex_c => false,
                ram_min_depth_c => 16, samples_c => 300, salt_c => 3)
    port map(clock_s, reset_n_s, done_s(2));

  padded: entity work.chain
    generic map(branches_c => 16, coef_count_c => 37, is_complex_c => true,
                ram_min_depth_c => 16, samples_c => 600, salt_c => 4)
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
