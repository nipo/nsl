library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_fixed_point;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;

-- One gearbox fed numbered samples with random gaps and, when asked,
-- random backpressure. Samples, their lane sideband and TLAST are
-- checked in order on the output.
entity chain is
  generic(
    in_p_c : positive;
    out_p_c : positive;
    channels_c : positive;
    is_complex_c : boolean;
    ready_c : boolean;
    lane_user_c : natural;
    last_c : boolean := true;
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

  constant x_c : q_config_t := sq(7, 0);
  constant parts_c : positive := 1 + boolean'pos(is_complex_c);
  constant filters_c : positive := channels_c * parts_c;

  constant in_c : q_stream_config_t := q_stream_config(
    x_c, channels => channels_c, samples_per_beat => in_p_c, is_complex => is_complex_c,
    lane_user => lane_user_c, ready => ready_c, last => last_c);
  constant out_c : q_stream_config_t := q_stream_config(
    x_c, channels => channels_c, samples_per_beat => out_p_c, is_complex => is_complex_c,
    lane_user => lane_user_c, ready => ready_c, last => last_c);

  constant gather_c : boolean := out_p_c >= in_p_c;
  constant k_c : positive := (out_p_c + in_p_c - 1) / in_p_c + (in_p_c + out_p_c - 1) / out_p_c - 1;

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

  function value(n, f : natural) return real is
  begin
    return real((n * 7 + f * 31 + salt_c) mod 256 - 128);
  end function;

  function sideband(n, f : natural) return std_ulogic_vector is
  begin
    return std_ulogic_vector(to_unsigned((n * 3 + f + salt_c) mod (2 ** lane_user_c), lane_user_c));
  end function;

  -- Frames are three beats on the wide side
  function in_last(b : natural) return boolean is
  begin
    if gather_c then
      return (b + 1) mod (3 * k_c) = 0;
    end if;
    return (b + 1) mod 3 = 0;
  end function;

  function out_last(b : natural) return boolean is
  begin
    if gather_c then
      return (b + 1) mod 3 = 0;
    end if;
    return (b + 1) mod (3 * k_c) = 0;
  end function;

  signal in_m, out_m : master_t;
  signal in_s, out_s : slave_t;

begin

  dut: nsl_fixed_point.gearbox.q_stream_gearbox
    generic map(in_c => in_c, out_c => out_c)
    port map(clock_i => clock_i, reset_n_i => reset_n_i,
             in_i => in_m, in_o => in_s, out_o => out_m, out_i => out_s);

  stim: process
    variable b, gaps : natural := 0;
    variable v : q_vector(0 to in_c.lanes - 1);
    variable sb : std_ulogic_vector(in_c.lanes * lane_user_c - 1 downto 0);
    variable n, l : natural;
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
        for s in 0 to in_p_c - 1
        loop
          n := b * in_p_c + s;
          for ch in 0 to channels_c - 1
          loop
            for p in 0 to parts_c - 1
            loop
              l := lane_index(in_c, ch, s, p = 1);
              v(l) := to_q(x_c, value(n, ch * parts_c + p));
              sb((l + 1) * lane_user_c - 1 downto l * lane_user_c) := sideband(n, ch * parts_c + p);
            end loop;
          end loop;
        end loop;
        in_m <= transfer(in_c, v, lane_users => sb, last => in_last(b));
        loop
          wait until rising_edge(clock_i);
          exit when is_ready(in_c, in_s);
        end loop;
        if not ready_c and not gather_c then
          for i in 1 to k_c - 1
          loop
            wait until falling_edge(clock_i);
            in_m <= transfer(in_c, v, valid => false);
          end loop;
        end if;
        b := b + 1;
      end if;
    end loop;
    wait until falling_edge(clock_i);
    in_m <= transfer(in_c, v, valid => false);
    wait;
  end process;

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
    constant results_c : natural := beats_c * in_p_c / out_p_c;
    variable beat, n, l : natural := 0;
  begin
    done_o <= '0';
    wait until reset_n_i = '1';
    while beat < results_c
    loop
      wait until rising_edge(clock_i);
      if is_taken(out_c, out_m, out_s) then
        assert not last_c or is_last(out_c, out_m) = out_last(beat)
          report "beat " & integer'image(beat) & ": wrong TLAST"
          severity failure;
        for s in 0 to out_p_c - 1
        loop
          n := beat * out_p_c + s;
          for ch in 0 to channels_c - 1
          loop
            for p in 0 to parts_c - 1
            loop
              l := lane_index(out_c, ch, s, p = 1);
              assert to_real(x_c, samples(out_c, out_m)(l)) = value(n, ch * parts_c + p)
                report "sample " & integer'image(n) & " of filter " & integer'image(ch * parts_c + p)
                & ": got " & real'image(to_real(x_c, samples(out_c, out_m)(l)))
                & ", want " & real'image(value(n, ch * parts_c + p))
                severity failure;
              assert lane_user(out_c, out_m, l) = sideband(n, ch * parts_c + p)
                report "sample " & integer'image(n) & ": wrong lane sideband"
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
  signal done_s : std_ulogic_vector(0 to 5);

begin

  gather: entity work.chain
    generic map(in_p_c => 1, out_p_c => 4, channels_c => 1, is_complex_c => false,
                ready_c => true, lane_user_c => 3, beats_c => 240, salt_c => 1)
    port map(clock_s, reset_n_s, done_s(0));

  gather_complex: entity work.chain
    generic map(in_p_c => 2, out_p_c => 6, channels_c => 2, is_complex_c => true,
                ready_c => true, lane_user_c => 2, beats_c => 240, salt_c => 2)
    port map(clock_s, reset_n_s, done_s(1));

  gather_no_ready: entity work.chain
    generic map(in_p_c => 1, out_p_c => 2, channels_c => 3, is_complex_c => false,
                ready_c => false, lane_user_c => 0, last_c => false, beats_c => 240, salt_c => 3)
    port map(clock_s, reset_n_s, done_s(2));

  split: entity work.chain
    generic map(in_p_c => 6, out_p_c => 2, channels_c => 1, is_complex_c => true,
                ready_c => true, lane_user_c => 1, beats_c => 120, salt_c => 4)
    port map(clock_s, reset_n_s, done_s(3));

  split_no_ready: entity work.chain
    generic map(in_p_c => 4, out_p_c => 1, channels_c => 2, is_complex_c => false,
                ready_c => false, lane_user_c => 2, beats_c => 120, salt_c => 5)
    port map(clock_s, reset_n_s, done_s(4));

  same: entity work.chain
    generic map(in_p_c => 2, out_p_c => 2, channels_c => 1, is_complex_c => false,
                ready_c => true, lane_user_c => 0, last_c => false, beats_c => 120, salt_c => 6)
    port map(clock_s, reset_n_s, done_s(5));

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
