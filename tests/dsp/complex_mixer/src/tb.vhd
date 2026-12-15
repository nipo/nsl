library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_dsp, nsl_fixed_point;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.complex.all;
use nsl_fixed_point.stream.all;

-- One mixer fed a signal and an oscillator stream merged as channels,
-- with random gaps. Results are compared to the exact product rounded
-- into the output format.
entity chain is
  generic(
    channels_c : positive;
    samples_per_beat_c : positive;
    conjugate_c : boolean;
    multipliers_c : positive;
    exact_c : boolean;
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

  function out_format return q_config_t is
  begin
    if exact_c then
      return complex_mul_config(x_c, neg_config(x_c));
    end if;
    return sq(0, -6, Q_ROUND_HALF_EVEN, Q_OVERFLOW_SATURATE);
  end function;

  constant y_c : q_config_t := out_format;

  constant half_c : q_stream_config_t := q_stream_config(
    x_c, channels => channels_c, samples_per_beat => samples_per_beat_c,
    is_complex => true, ready => false);
  constant in_c : q_stream_config_t := q_stream_config(
    x_c, channels => 2 * channels_c, samples_per_beat => samples_per_beat_c,
    is_complex => true, ready => false);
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

  -- Part k of sample n of channel ch of stream i, full scale for some
  function value(i, n, ch, k : natural) return real
  is
    variable v : integer;
    constant salt : natural := salt_c * 64 + i * 16 + ch * 2 + k;
  begin
    v := mix(n, salt) mod 256 - 128;
    if mix(n, salt + 999) mod 8 = 0 then
      v := -128;
    end if;
    return real(v) / 128.0;
  end function;

  signal sig_m, lo_m, in_m, out_m : master_t;

begin

  in_m <= merge_channels(half_c, master_vector'(sig_m, lo_m), in_c);

  dut: nsl_dsp.mixer.complex_mixer
    generic map(in_c => in_c, out_c => out_c, conjugate_c => conjugate_c,
                impl_c => q_impl(complex_multipliers => multipliers_c))
    port map(clock_i => clock_i, reset_n_i => reset_n_i,
             in_i => in_m, out_o => out_m);

  stim: process
    variable b, gaps, n : natural := 0;
    variable sig, lo : q_complex_vector(0 to channels_c * samples_per_beat_c - 1);
  begin
    sig_m <= transfer_defaults(half_c);
    lo_m <= transfer_defaults(half_c);
    wait until reset_n_i = '1';
    while b < beats_c
    loop
      wait until falling_edge(clock_i);
      if mix(b + gaps, salt_c + 3) mod 4 = 0 then
        gaps := gaps + 1;
        sig_m <= transfer(half_c, sig, valid => false);
        lo_m <= transfer(half_c, lo, valid => false);
      else
        for s in 0 to samples_per_beat_c - 1
        loop
          n := b * samples_per_beat_c + s;
          for ch in 0 to channels_c - 1
          loop
            sig(s * channels_c + ch) := to_complex(x_c, value(0, n, ch, 0), value(0, n, ch, 1));
            lo(s * channels_c + ch) := to_complex(x_c, value(1, n, ch, 0), value(1, n, ch, 1));
          end loop;
        end loop;
        sig_m <= transfer(half_c, sig);
        lo_m <= transfer(half_c, lo);
        b := b + 1;
      end if;
    end loop;
    wait until falling_edge(clock_i);
    sig_m <= transfer(half_c, sig, valid => false);
    lo_m <= transfer(half_c, lo, valid => false);
    wait;
  end process;

  check: process
    variable beat, n : natural := 0;
    variable ar, ai, br, bi, wr, wi : real;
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
            ar := value(0, n, ch, 0);
            ai := value(0, n, ch, 1);
            br := value(1, n, ch, 0);
            bi := value(1, n, ch, 1);
            if conjugate_c then
              bi := -bi;
            end if;
            wr := to_real(y_c, to_q(y_c, ar * br - ai * bi));
            wi := to_real(y_c, to_q(y_c, ar * bi + ai * br));
            z := complex_sample(out_c, out_m, ch, s);
            assert to_real(y_c, z.re) = wr and to_real(y_c, z.im) = wi
              report "sample " & integer'image(n) & " of channel " & integer'image(ch)
              & ": got " & real'image(to_real(y_c, z.re)) & " + j " & real'image(to_real(y_c, z.im))
              & ", want " & real'image(wr) & " + j " & real'image(wi)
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

library nsl_simulation;

entity tb is
end entity;

architecture sim of tb is

  signal clock_s, reset_n_s : std_ulogic;
  signal done_s : std_ulogic_vector(0 to 3);

begin

  plain: entity work.chain
    generic map(channels_c => 1, samples_per_beat_c => 1, conjugate_c => false,
                multipliers_c => 4, exact_c => true, beats_c => 300, salt_c => 1)
    port map(clock_s, reset_n_s, done_s(0));

  conjugated: entity work.chain
    generic map(channels_c => 2, samples_per_beat_c => 2, conjugate_c => true,
                multipliers_c => 3, exact_c => true, beats_c => 300, salt_c => 2)
    port map(clock_s, reset_n_s, done_s(1));

  rounded: entity work.chain
    generic map(channels_c => 1, samples_per_beat_c => 3, conjugate_c => false,
                multipliers_c => 3, exact_c => false, beats_c => 300, salt_c => 3)
    port map(clock_s, reset_n_s, done_s(2));

  conjugated_rounded: entity work.chain
    generic map(channels_c => 3, samples_per_beat_c => 1, conjugate_c => true,
                multipliers_c => 4, exact_c => false, beats_c => 300, salt_c => 4)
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
