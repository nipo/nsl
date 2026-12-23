library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_jesd204, nsl_fixed_point, work;
use nsl_jesd204.jesd204.all;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;
use work.sample_reference.all;

-- Sends reference samples on all streams of a link. Goes silent for
-- some cycles once, after gap_after_c beats if not zero.
entity sample_source is
  generic(
    config_c : nsl_jesd204.jesd204.config_t;
    gap_after_c : natural := 0
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;
    stream_o : out nsl_fixed_point.stream.master_vector(0 to config_c.stream_count-1);
    stream_i : in nsl_fixed_point.stream.slave_vector(0 to config_c.stream_count-1)
    );
end entity;

architecture beh of sample_source is
  constant sc : q_stream_config_t := tx_stream_config(config_c);
begin

  source: process
    variable taken : boolean;
    variable beat : natural := 0;
    variable values : q_vector(0 to sc.lanes-1);
    variable users : std_ulogic_vector(sc.lanes*config_c.control_width-1 downto 0);
    variable lane, t, ch : natural;
  begin
    for s in stream_o'range loop
      stream_o(s) <= transfer_defaults(sc);
    end loop;
    wait until reset_n_i = '1';

    loop
      wait until falling_edge(clock_i);
      if gap_after_c /= 0 and beat = gap_after_c then
        for s in stream_o'range loop
          stream_o(s).valid <= '0';
        end loop;
        for i in 0 to 9 loop
          wait until falling_edge(clock_i);
        end loop;
      end if;

      for s in stream_o'range loop
        for c in 0 to sc.channels-1 loop
          for i in 0 to sc.samples_per_beat-1 loop
            for p in 0 to parts(config_c)-1 loop
              lane := lane_index(sc, c, i, p = 1);
              t := (beat * sc.samples_per_beat + i) mod 2**20;
              ch := (s * sc.channels + c) * parts(config_c) + p;
              values(lane) := from_suv(config_c.sample_format,
                                       reference(config_c, ch, t));
              if config_c.control_width /= 0 then
                users((lane+1)*config_c.control_width-1 downto lane*config_c.control_width)
                  := reference_control(config_c, ch, t);
              end if;
            end loop;
          end loop;
        end loop;
        stream_o(s) <= transfer(sc, samples => values, lane_users => users);
      end loop;

      loop
        wait until rising_edge(clock_i);
        taken := stream_i(0).ready = '1';
        exit when taken;
      end loop;
      beat := beat + 1;
    end loop;
  end process;

end architecture;
