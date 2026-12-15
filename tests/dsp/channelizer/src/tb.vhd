library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

library nsl_dsp, nsl_fixed_point, nsl_math, nsl_simulation;
use nsl_math.real_ext.all;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.complex.all;
use nsl_fixed_point.stream.all;
use nsl_simulation.logging.all;
use nsl_dsp.fir_design.all;
use nsl_dsp.fft.all;

-- One channelizer fed tones and noise with random gaps. Channels are
-- compared to the direct computation of the filter bank on the
-- quantized input and coefficients.
entity chain is
  generic(
    channels_l2_c : positive;
    taps_c : positive;
    is_complex_c : boolean;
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

  constant m_c : positive := 2 ** channels_l2_c;
  constant x_c : q_config_t := sq(0, -11);
  constant coef_lsb_c : integer := -14;
  constant coefs_c : real_vector(0 to taps_c - 1)
    := lowpass(taps_c, 0.5 / real(m_c), kaiser_beta(60.0));
  constant filtered_c : q_config_t := sq(1, -15);
  constant y_c : q_config_t := sq(filtered_c.msb + channels_l2_c + 1, -10, Q_ROUND_HALF_EVEN);
  constant parts_c : positive := 1 + boolean'pos(is_complex_c);

  constant in_c : q_stream_config_t := q_stream_config(
    x_c, is_complex => is_complex_c, ready => false);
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

  function h(r : natural) return real
  is
    variable c : q_config_t;
  begin
    if r >= taps_c then
      return 0.0;
    end if;
    c := q_config(real_config(abs(coefs_c(r)), coef_lsb_c).msb + 1, coef_lsb_c,
                  true, Q_ROUND_HALF_EVEN, Q_OVERFLOW_ASSERT);
    return to_real(c, to_q(c, coefs_c(r)));
  end function;

  -- A tone in channel 3 plus a tone between channels 1 and 2, plus
  -- noise, quantized
  function value(n : integer; imaginary : boolean) return real
  is
    variable v, p1, p2 : real;
  begin
    if n < 0 or (imaginary and not is_complex_c) then
      return 0.0;
    end if;
    p1 := MATH_2_PI * 3.0 * real(n) / real(m_c);
    p2 := MATH_2_PI * 1.5 * real(n) / real(m_c);
    if imaginary then
      v := 0.4 * sin(p1) + 0.3 * sin(p2);
    else
      v := 0.4 * cos(p1) + 0.3 * cos(p2);
    end if;
    v := v + real(mix(n, salt_c * 2 + boolean'pos(imaginary)) mod 1024 - 512) / 4096.0;
    return to_real(x_c, to_q(sq(0, -11, Q_ROUND_HALF_EVEN), v));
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

  dut: nsl_dsp.channelizer.polyphase_channelizer
    generic map(in_c => in_c, out_c => out_c, channels_l2_c => channels_l2_c,
                coefs_c => coefs_c, coef_lsb_c => coef_lsb_c, filtered_c => filtered_c)
    port map(clock_i => clock_i, reset_n_i => reset_n_i,
             in_i => in_m, out_o => out_m);

  stim: process
    variable n, cycle : natural := 0;
  begin
    in_m <= idle;
    wait until reset_n_i = '1';
    -- Two more frames flush the last checked one
    while n < (frames_c + 2) * m_c
    loop
      wait until falling_edge(clock_i);
      cycle := cycle + 1;
      if mix(cycle, salt_c + 3) mod 4 = 0 then
        in_m <= idle;
      elsif is_complex_c then
        in_m <= transfer(in_c, to_complex(x_c, value(n, false), value(n, true)));
        n := n + 1;
      else
        in_m <= transfer(in_c, to_q(x_c, value(n, false)));
        n := n + 1;
      end if;
    end loop;
    wait until falling_edge(clock_i);
    in_m <= idle;
    wait;
  end process;

  check: process
    constant q_c : real := 2.0 ** y_c.lsb;
    variable count, f, c, n : natural := 0;
    variable re, im, phase, e, worst, strongest : real := 0.0;
    variable z : q_complex_t;
  begin
    done_o <= '0';
    wait until reset_n_i = '1';
    while count < frames_c * m_c
    loop
      wait until rising_edge(clock_i);
      if is_valid(out_c, out_m) then
        f := count / m_c;
        c := count mod m_c;
        re := 0.0;
        im := 0.0;
        for r in 0 to ((taps_c + m_c - 1) / m_c) * m_c - 1
        loop
          if f * m_c + m_c - 1 >= r then
            n := f * m_c + m_c - 1 - r;
            phase := -MATH_2_PI * real((c * n) mod m_c) / real(m_c);
            re := re + h(r) * (value(n, false) * cos(phase) - value(n, true) * sin(phase));
            im := im + h(r) * (value(n, false) * sin(phase) + value(n, true) * cos(phase));
          end if;
        end loop;
        z := complex_sample(out_c, out_m);
        e := realmax(abs(to_real(y_c, z.re) - re), abs(to_real(y_c, z.im) - im)) / q_c;
        worst := realmax(worst, e);
        if f > 4 and c = 3 then
          strongest := realmax(strongest, sqrt(re * re + im * im));
        end if;
        assert e <= 1.0
          report "frame " & integer'image(f) & " channel " & integer'image(c)
          & ": got " & real'image(to_real(y_c, z.re)) & " + j " & real'image(to_real(y_c, z.im))
          & ", want " & real'image(re) & " + j " & real'image(im)
          severity failure;
        assert is_last(out_c, out_m) = (c = m_c - 1)
          report "frame " & integer'image(f) & ": wrong TLAST"
          severity failure;
        count := count + 1;
      end if;
    end loop;

    log_info("M = " & integer'image(m_c) & ": worst error " & real'image(worst)
             & " LSB, channel 3 magnitude " & real'image(strongest));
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
  signal done_s : std_ulogic_vector(0 to 1);

begin

  complex_bank: entity work.chain
    generic map(channels_l2_c => 3, taps_c => 31, is_complex_c => true,
                frames_c => 40, salt_c => 1)
    port map(clock_s, reset_n_s, done_s(0));

  real_bank: entity work.chain
    generic map(channels_l2_c => 4, taps_c => 63, is_complex_c => false,
                frames_c => 30, salt_c => 2)
    port map(clock_s, reset_n_s, done_s(1));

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
