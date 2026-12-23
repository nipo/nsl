library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_jesd204, nsl_fixed_point, nsl_simulation, work;
use nsl_jesd204.jesd204.all;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;
use nsl_simulation.logging.all;
use work.sample_reference.all;

-- Compares what comes out of a link with reference samples. Only a
-- beat marked as such may come out of sequence, and only samples
-- marked as such may be wrong.
entity sample_checker is
  generic(
    name_c : string;
    config_c : nsl_jesd204.jesd204.config_t;
    -- Beats to have after the last restart
    beat_count_c : positive;
    restart_count_c : positive;
    -- Flagged samples, first beats after a restart excepted
    flag_min_c : natural := 0;
    flag_max_c : natural := 0;
    -- Beats of zeros expected
    zero_beat_count_c : natural := 0;
    timeout_c : positive := 20000
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;
    stream_i : in nsl_fixed_point.stream.master_vector(0 to config_c.stream_count-1);
    done_o : out std_ulogic
    );
end entity;

architecture beh of sample_checker is
  constant sc : q_stream_config_t := rx_stream_config(config_c);

  function value_of(m : nsl_fixed_point.stream.master_t;
                    channel, beat_sample : natural;
                    imaginary : boolean := false) return std_ulogic_vector
  is
    constant values : q_vector(0 to sc.lanes-1) := samples(sc, m);
  begin
    return to_suv(config_c.sample_format,
                  values(lane_index(sc, channel, beat_sample, imaginary)));
  end function;

begin

  check: process
    variable beats, restarts, flags, cycles, zero_beats : natural := 0;
    variable t, t0, ch, lane : natural := 0;
    variable wrong, all_zero, synced : boolean := false;
    variable value, zero : std_ulogic_vector(config_c.sample_width-1 downto 0);
    variable user : std_ulogic_vector(config_c.control_width downto 0);
  begin
    done_o <= '0';
    zero := (others => '0');
    wait until reset_n_i = '1';

    while beats < beat_count_c or restarts < restart_count_c loop
      wait until rising_edge(clock_i);
      cycles := cycles + 1;
      assert cycles < timeout_c
        report name_c & ": timeout, " & integer'image(restarts)
        & " starts, " & integer'image(beats) & " beats" severity failure;

      for s in stream_i'range loop
        assert stream_i(s).valid = stream_i(0).valid
          report name_c & ": streams are not together" severity failure;
      end loop;

      if stream_i(0).valid = '1' then
        if is_restart(config_c, stream_i(0)) then
          restarts := restarts + 1;
          beats := 0;
          synced := false;
        end if;
        assert restarts /= 0
          report name_c & ": first beat is not marked" severity failure;

        -- Find where the reference is from the first beat that ends
        -- without error. Samples in error may come before.
        if not synced
          and not is_error(config_c, stream_i(0), 0, sc.samples_per_beat-1) then
          synced := true;
          value := value_of(stream_i(0), 0, sc.samples_per_beat-1);
          t0 := (to_integer(unsigned(value)) + 2**config_c.sample_width
                 - (sc.samples_per_beat-1)) mod 2**config_c.sample_width;
        end if;
        assert synced or beats < 4
          report name_c & ": only errors after a start" severity failure;

        all_zero := zero_beats < zero_beat_count_c;
        for s in stream_i'range loop
          for c in 0 to sc.channels-1 loop
            for i in 0 to sc.samples_per_beat-1 loop
              if value_of(stream_i(s), c, i) /= zero then
                all_zero := false;
              end if;
            end loop;
          end loop;
        end loop;

        if not synced then
          null;
        elsif all_zero then
          zero_beats := zero_beats + 1;
        else
          for s in stream_i'range loop
            assert is_restart(config_c, stream_i(s)) = is_restart(config_c, stream_i(0))
              report name_c & ": restart is not on all streams" severity failure;
            for c in 0 to sc.channels-1 loop
              for i in 0 to sc.samples_per_beat-1 loop
                for p in 0 to parts(config_c)-1 loop
                  t := t0 + i;
                  ch := (s * sc.channels + c) * parts(config_c) + p;
                  lane := lane_index(sc, c, i, p = 1);
                  value := value_of(stream_i(s), c, i, p = 1);
                  user := lane_user(sc, stream_i(s), lane);
                  wrong := value /= reference(config_c, ch, t);
                  if config_c.control_width /= 0 then
                    wrong := wrong or user(config_c.control_width downto 1)
                             /= reference_control(config_c, ch, t);
                  end if;
                  if user(0) = '1' then
                    if beats /= 0 then
                      flags := flags + 1;
                    end if;
                  else
                    assert not wrong
                      report name_c & ": beat " & integer'image(beats)
                      & " channel " & integer'image(ch)
                      & " sample " & integer'image(i) & " is wrong"
                      severity failure;
                  end if;
                end loop;
              end loop;
            end loop;
          end loop;
          t0 := (t0 + sc.samples_per_beat) mod 2**config_c.sample_width;
        end if;
        beats := beats + 1;
      end if;
    end loop;

    log_info(name_c & ": " & integer'image(restarts) & " starts, "
             & integer'image(flags) & " samples flagged, in "
             & integer'image(cycles) & " cycles, " & to_string(config_c));
    assert restarts = restart_count_c
      report name_c & ": " & integer'image(restarts) & " starts" severity failure;
    assert zero_beats = zero_beat_count_c
      report name_c & ": " & integer'image(zero_beats) & " beats of zeros" severity failure;
    assert flags >= flag_min_c and flags <= flag_max_c
      report name_c & ": " & integer'image(flags) & " samples flagged" severity failure;
    done_o <= '1';
    wait;
  end process;

end architecture;
