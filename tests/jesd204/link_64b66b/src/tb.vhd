library ieee;
use ieee.std_logic_1164.all;

library nsl_jesd204, nsl_simulation;
use nsl_jesd204.jesd204.all;

entity tb is
end tb;

architecture arch of tb is

  signal clock_s : std_ulogic_vector(0 to 0);
  signal reset_n_s : std_ulogic_vector(0 to 0);
  signal done_s : std_ulogic_vector(0 to 4);

  function c64(check : check_t) return config_t is
  begin
    return config(lane_count => 1, channel_count => 1, sample_width => 12,
                  frame_sample_count => 2, check => check);
  end function;

begin

  crc12: entity work.lane_checker
    generic map(name_c => "crc12", config_c => c64(JESD204_CHECK_CRC12))
    port map(clock_s(0), reset_n_s(0), done_s(0));
  crc3: entity work.lane_checker
    generic map(name_c => "crc3", config_c => c64(JESD204_CHECK_CRC3))
    port map(clock_s(0), reset_n_s(0), done_s(1));
  fec: entity work.lane_checker
    generic map(name_c => "fec", config_c => c64(JESD204_CHECK_FEC))
    port map(clock_s(0), reset_n_s(0), done_s(2));
  fec_paced: entity work.lane_checker
    generic map(name_c => "fec paced", config_c => c64(JESD204_CHECK_FEC),
                interval_c => 2, word_count_c => 2700)
    port map(clock_s(0), reset_n_s(0), done_s(3));
  none: entity work.lane_checker
    generic map(name_c => "none", config_c => c64(JESD204_CHECK_NONE))
    port map(clock_s(0), reset_n_s(0), done_s(4));

  driver: nsl_simulation.driver.simulation_driver
    generic map(
      clock_count => 1,
      reset_count => 1,
      done_count => done_s'length)
    port map(
      clock_period(0) => 10 ns,
      reset_duration(0) => 32 ns,
      clock_o => clock_s,
      reset_n_o => reset_n_s,
      done_i => done_s);

end;
