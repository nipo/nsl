library ieee;
use ieee.std_logic_1164.all;

library nsl_data, nsl_simulation, nsl_amba;
use nsl_data.bytestream.all;
use nsl_data.prbs.all;
use nsl_simulation.assertions.all;
use nsl_simulation.logging.all;
use nsl_amba.axi4_stream.all;

-- Checks the user sideband packet_send() puts on each beat, for user
-- widths below, equal to and above the data width.
entity tb is
end tb;

architecture arch of tb is

  constant data_width_c : positive := 4;
  constant user_width_max_c : positive := 6;
  constant packet_length_max_c : positive := 3 * data_width_c;

  -- Not periodic over any tested user width
  constant user_c : std_ulogic_vector(0 to 3 * user_width_max_c - 1) := "101100111000101101";

  signal clock_s, reset_n_s : std_ulogic;
  signal done_s : std_ulogic_vector(1 to user_width_max_c);

begin

  widths: for user_width in 1 to user_width_max_c
  generate
    constant context_c : log_context := "user " & integer'image(user_width);
    constant cfg_c : config_t := config(data_width_c, user => user_width, last => true);

    signal bus_s : bus_t;
  begin

    tx: process
      variable state_v : prbs_state(30 downto 0) := x"deadbee"&"111";

      procedure send(length, user_length : natural) is
      begin
        packet_send(cfg_c, clock_s, bus_s.s, bus_s.m,
                    packet => prbs_byte_string(state_v, prbs31, length),
                    user => user_c(0 to user_length - 1));
        state_v := prbs_forward(state_v, prbs31, length * 8);
      end procedure;
    begin
      bus_s.m <= transfer_defaults(cfg_c);
      wait until reset_n_s = '1';
      wait until falling_edge(clock_s);

      for length in 1 to packet_length_max_c
      loop
        for beats in 1 to (length + data_width_c - 1) / data_width_c
        loop
          send(length, beats * user_width);
        end loop;
      end loop;

      -- User ends in the middle of the second beat
      send(packet_length_max_c, user_width + (user_width + 1) / 2);
      wait;
    end process;

    rx: process
      variable state_v : prbs_state(30 downto 0) := x"deadbee"&"111";

      procedure check(length, user_length : natural) is
        constant beat_count_c : positive := (length + data_width_c - 1) / data_width_c;
        variable user_v : std_ulogic_vector(0 to beat_count_c * user_width - 1) := (others => '0');
        variable data_v : byte_string(0 to beat_count_c * data_width_c - 1);
        variable beat_v : master_t;
      begin
        if user_length = user_width then
          for i in 0 to beat_count_c - 1
          loop
            user_v(i * user_width to (i + 1) * user_width - 1) := user_c(0 to user_width - 1);
          end loop;
        else
          user_v(0 to user_length - 1) := user_c(0 to user_length - 1);
        end if;

        for i in 0 to beat_count_c - 1
        loop
          receive(cfg_c, clock_s, bus_s.m, bus_s.s, beat_v);
          data_v(i * data_width_c to (i + 1) * data_width_c - 1) := bytes(cfg_c, beat_v);
          assert_equal(context_c, "user",
                       user(cfg_c, beat_v),
                       user_v(i * user_width to (i + 1) * user_width - 1),
                       failure);
          assert_equal(context_c, "last",
                       is_last(cfg_c, beat_v), i = beat_count_c - 1,
                       failure);
        end loop;

        assert_equal(context_c, "data",
                     data_v(0 to length - 1),
                     prbs_byte_string(state_v, prbs31, length),
                     failure);
        state_v := prbs_forward(state_v, prbs31, length * 8);
      end procedure;
    begin
      done_s(user_width) <= '0';
      bus_s.s <= accept(cfg_c, false);
      wait until reset_n_s = '1';

      for length in 1 to packet_length_max_c
      loop
        for beats in 1 to (length + data_width_c - 1) / data_width_c
        loop
          check(length, beats * user_width);
        end loop;
      end loop;

      check(packet_length_max_c, user_width + (user_width + 1) / 2);

      done_s(user_width) <= '1';
      wait;
    end process;
  end generate;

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

end;
