library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_fixed_point;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;

-- One merger fed numbered samples on every input. Without ready,
-- inputs follow a timing given by kind_c: "phased" has every input
-- present a beat every inputs_c cycles at its own phase, "jitter" has
-- beat n of every input come at a random cycle among 4 n to 4 n + 3.
-- With ready, inputs have independent random gaps and the output
-- random backpressure.
entity chain is
  generic(
    kind_c : string;
    inputs_c : positive;
    channels_c : positive;
    samples_per_beat_c : positive;
    is_complex_c : boolean;
    lane_user_c : natural;
    depth_c : positive := 2;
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

  constant ready_c : boolean := kind_c = "ready";
  constant x_c : q_config_t := sq(7, 0);
  constant parts_c : positive := 1 + boolean'pos(is_complex_c);

  constant in_c : q_stream_config_t := q_stream_config(
    x_c, channels => channels_c, samples_per_beat => samples_per_beat_c,
    is_complex => is_complex_c, lane_user => lane_user_c, ready => ready_c);
  constant out_c : q_stream_config_t := q_stream_config(
    x_c, channels => channels_c * inputs_c, samples_per_beat => samples_per_beat_c,
    is_complex => is_complex_c, lane_user => lane_user_c, ready => ready_c);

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

  -- Part k of sample n of channel ch of input i
  function value(i, n, ch, k : natural) return real is
  begin
    return real((n * 5 + ch * 37 + i * 71 + k * 13 + salt_c) mod 256 - 128);
  end function;

  function sideband(i, n, ch, k : natural) return std_ulogic_vector is
  begin
    return std_ulogic_vector(to_unsigned((n + ch + 3 * i + k) mod (2 ** lane_user_c), lane_user_c));
  end function;

  signal in_m : master_vector(0 to inputs_c - 1);
  signal in_s : slave_vector(0 to inputs_c - 1);
  signal out_m : master_t;
  signal out_s : slave_t;

begin

  dut: nsl_fixed_point.merger.q_stream_merger
    generic map(in_c => in_c, out_c => out_c, inputs_c => inputs_c, depth_c => depth_c)
    port map(clock_i => clock_i, reset_n_i => reset_n_i,
             in_i => in_m, in_o => in_s, out_o => out_m, out_i => out_s);

  inputs: for i in 0 to inputs_c - 1
  generate
    stim: process
      variable b, cycle : natural := 0;
      variable v : q_vector(0 to in_c.lanes - 1);
      variable sb : std_ulogic_vector(in_c.lanes * lane_user_c - 1 downto 0);
      variable n, l : natural;
      variable send : boolean;
    begin
      in_m(i) <= transfer_defaults(in_c);
      wait until reset_n_i = '1';
      while b < beats_c
      loop
        wait until falling_edge(clock_i);
        if kind_c = "phased" then
          send := cycle mod inputs_c = i;
        elsif kind_c = "jitter" then
          send := cycle = 4 * b + mix(b, salt_c * 8 + i) mod 4;
        else
          send := mix(cycle, salt_c * 8 + i) mod 3 /= 0;
        end if;
        cycle := cycle + 1;

        if not send then
          in_m(i) <= transfer(in_c, v, valid => false);
        else
          for s in 0 to samples_per_beat_c - 1
          loop
            n := b * samples_per_beat_c + s;
            for ch in 0 to channels_c - 1
            loop
              for k in 0 to parts_c - 1
              loop
                l := lane_index(in_c, ch, s, k = 1);
                v(l) := to_q(x_c, value(i, n, ch, k));
                sb((l + 1) * lane_user_c - 1 downto l * lane_user_c) := sideband(i, n, ch, k);
              end loop;
            end loop;
          end loop;
          in_m(i) <= transfer(in_c, v, lane_users => sb);
          loop
            wait until rising_edge(clock_i);
            exit when is_ready(in_c, in_s(i));
            cycle := cycle + 1;
          end loop;
          b := b + 1;
        end if;
      end loop;
      wait until falling_edge(clock_i);
      in_m(i) <= transfer(in_c, v, valid => false);
      wait;
    end process;
  end generate;

  sink: process
    variable cycle : natural := 0;
  begin
    out_s <= accept(out_c, false);
    wait until reset_n_i = '1';
    loop
      wait until falling_edge(clock_i);
      out_s <= accept(out_c, not ready_c or mix(cycle, salt_c + 11) mod 3 /= 0);
      cycle := cycle + 1;
    end loop;
  end process;

  check: process
    variable beat, n, l : natural := 0;
  begin
    done_o <= '0';
    wait until reset_n_i = '1';
    while beat < beats_c
    loop
      wait until rising_edge(clock_i);
      if is_taken(out_c, out_m, out_s) then
        for i in 0 to inputs_c - 1
        loop
          for s in 0 to samples_per_beat_c - 1
          loop
            n := beat * samples_per_beat_c + s;
            for ch in 0 to channels_c - 1
            loop
              for k in 0 to parts_c - 1
              loop
                l := lane_index(out_c, i * channels_c + ch, s, k = 1);
                assert to_real(x_c, samples(out_c, out_m)(l)) = value(i, n, ch, k)
                  and lane_user(out_c, out_m, l) = sideband(i, n, ch, k)
                  report kind_c & ": sample " & integer'image(n) & " of input " & integer'image(i)
                  & " channel " & integer'image(ch) & " is wrong"
                  severity failure;
              end loop;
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

  phased: entity work.chain
    generic map(kind_c => "phased", inputs_c => 3, channels_c => 1, samples_per_beat_c => 1,
                is_complex_c => false, lane_user_c => 0, beats_c => 200, salt_c => 1)
    port map(clock_s, reset_n_s, done_s(0));

  jitter: entity work.chain
    generic map(kind_c => "jitter", inputs_c => 2, channels_c => 1, samples_per_beat_c => 1,
                is_complex_c => true, lane_user_c => 1, beats_c => 200, salt_c => 2)
    port map(clock_s, reset_n_s, done_s(1));

  ready: entity work.chain
    generic map(kind_c => "ready", inputs_c => 3, channels_c => 2, samples_per_beat_c => 2,
                is_complex_c => true, lane_user_c => 2, beats_c => 200, salt_c => 3)
    port map(clock_s, reset_n_s, done_s(2));

  phased_shallow: entity work.chain
    generic map(kind_c => "phased", inputs_c => 4, channels_c => 2, samples_per_beat_c => 1,
                is_complex_c => false, lane_user_c => 0, depth_c => 1, beats_c => 200, salt_c => 4)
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
