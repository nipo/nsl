library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

library nsl_math, nsl_dsp;
use nsl_math.fixed.all;
use nsl_math.real_ext.all;

-- One filter on pseudo-random samples with random gaps, against a model
-- computed in real arithmetic, which is exact at these widths: every
-- result must come out on its cycle with the model's value.
entity chain is
  generic(
    coefs_c : real_vector;
    coef_right_c : integer;
    decimation_c : positive;
    in_left_c, in_right_c, out_left_c, out_right_c : integer;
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

  constant taps_c : positive := coefs_c'length;
  constant in_w_c : positive := in_left_c - in_right_c + 1;

  signal valid_s, out_valid_s : std_ulogic;
  signal in_s : sfixed(in_left_c downto in_right_c);
  signal out_s : sfixed(out_left_c downto out_right_c);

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

  -- Raw sample value i, over the whole input range: extremes included.
  function sample(i : natural) return integer
  is
    constant span_c : natural := 2 ** in_w_c;
  begin
    case mix(i, salt_c + 7) mod 16 is
      when 0 => return 2 ** (in_w_c - 1) - 1;
      when 1 => return -2 ** (in_w_c - 1);
      when others => return mix(i, salt_c) mod span_c - 2 ** (in_w_c - 1);
    end case;
  end function;

  function rounded(h : real) return real is
    variable v : real := h * 2.0 ** (-coef_right_c);
  begin
    if v >= 0.0 then
      return floor(v + 0.5);
    end if;
    return -floor(-v + 0.5);
  end function;

  -- The result completing at sample n, as a raw out_s value.
  function expected(n : natural) return integer
  is
    variable acc : real := 0.0;
    variable k : natural := 0;
    variable y : real;
    constant max_c : real := 2.0 ** (out_left_c - out_right_c) - 1.0;
    constant min_c : real := -2.0 ** (out_left_c - out_right_c);
  begin
    for i in coefs_c'range
    loop
      if n >= k then
        acc := acc + rounded(coefs_c(i)) * real(sample(n - k));
      end if;
      k := k + 1;
    end loop;
    y := floor(acc * 2.0 ** (in_right_c + coef_right_c - out_right_c));
    if y > max_c then
      return integer(max_c);
    elsif y < min_c then
      return integer(min_c);
    end if;
    return integer(y);
  end function;

begin

  dut: nsl_dsp.fir.fir_decimator_sfixed
    generic map(
      coefs_c => coefs_c,
      coef_right_c => coef_right_c,
      decimation_c => decimation_c
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_i,
      valid_i => valid_s,
      in_i => in_s,
      valid_o => out_valid_s,
      out_o => out_s
      );

  stim: process
    variable n, gaps : natural := 0;
  begin
    valid_s <= '0';
    in_s <= (others => '0');
    done_o <= '0';
    wait until reset_n_i = '1';
    wait until falling_edge(clock_i);
    while n < samples_c
    loop
      if mix(n + gaps, salt_c + 3) mod 3 = 0 then
        gaps := gaps + 1;
        valid_s <= '0';
      else
        valid_s <= '1';
        in_s <= to_sfixed(to_signed(sample(n), in_w_c));
        n := n + 1;
      end if;
      wait until falling_edge(clock_i);
    end loop;
    valid_s <= '0';
    wait for 100 ns;
    done_o <= '1';
    wait;
  end process;

  check: process
    variable n, results : natural := 0;
    variable pending : boolean := false;
    variable want : integer;
  begin
    wait until reset_n_i = '1';
    loop
      wait until rising_edge(clock_i);
      -- The result of a sample taken at this edge shows the cycle after.
      assert (out_valid_s = '1') = pending
        report "result " & integer'image(results) & " off its cycle"
        severity failure;
      if pending then
        assert to_integer(to_signed(out_s)) = want
          report "result " & integer'image(results) & ": got "
            & integer'image(to_integer(to_signed(out_s))) & ", want "
            & integer'image(want)
          severity failure;
        results := results + 1;
      end if;
      pending := false;
      if valid_s = '1' then
        if n mod decimation_c = decimation_c - 1 then
          pending := true;
          want := expected(n);
        end if;
        n := n + 1;
      end if;
    end loop;
  end process;

end architecture;

library ieee;
use ieee.std_logic_1164.all;

library nsl_math, nsl_simulation;
use nsl_math.real_ext.all;

entity tb is
end entity;

architecture sim of tb is

  signal clock_s, reset_n_s : std_ulogic;
  signal done_s : std_ulogic_vector(0 to 4);

begin

  -- A single tap: a gain, wrapped to the output range.
  single: entity work.chain
    generic map(
      coefs_c => (0 => 0.75), coef_right_c => -2, decimation_c => 1,
      in_left_c => 0, in_right_c => -7, out_left_c => 0, out_right_c => -7,
      samples_c => 300, salt_c => 1)
    port map(clock_s, reset_n_s, done_s(0));

  -- Halves round away from zero, gains over one saturate.
  rounding: entity work.chain
    generic map(
      coefs_c => (-0.375, 0.625, 1.25, -0.125, 0.875),
      coef_right_c => -2, decimation_c => 3,
      in_left_c => 0, in_right_c => -15, out_left_c => 0, out_right_c => -15,
      samples_c => 900, salt_c => 2)
    port map(clock_s, reset_n_s, done_s(1));

  -- A coarser output: truncation towards minus infinity.
  coarse: entity work.chain
    generic map(
      coefs_c => (0.01, -0.03, 0.08, 0.2, 0.3, 0.2, 0.08, -0.03, 0.01,
                  0.004, -0.002, 0.001, 0.0005, -0.0003, 0.0001, 0.00005),
      coef_right_c => -15, decimation_c => 4,
      in_left_c => 0, in_right_c => -15, out_left_c => 3, out_right_c => -8,
      samples_c => 1200, salt_c => 3)
    port map(clock_s, reset_n_s, done_s(2));

  -- A finer output: the sum shifted up.
  fine: entity work.chain
    generic map(
      coefs_c => (0.5, 0.25, -0.5),
      coef_right_c => -1, decimation_c => 2,
      in_left_c => 3, in_right_c => 0, out_left_c => 6, out_right_c => -3,
      samples_c => 600, salt_c => 4)
    port map(clock_s, reset_n_s, done_s(3));

  -- Coefficients given right to left still apply from the left.
  downto_coefs: entity work.chain
    generic map(
      coefs_c => real_vector'(3 => 0.5, 2 => -0.25, 1 => 0.125, 0 => 1.0),
      coef_right_c => -3, decimation_c => 1,
      in_left_c => 0, in_right_c => -11, out_left_c => 1, out_right_c => -11,
      samples_c => 400, salt_c => 5)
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
