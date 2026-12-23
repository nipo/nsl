library ieee;
use ieee.std_logic_1164.all;

library nsl_jesd204, nsl_simulation;
use nsl_jesd204.jesd204.all;

entity tb is
end tb;

architecture arch of tb is

  signal clock_s, reset_n_s : std_ulogic_vector(0 to 1);
  signal done_s : std_ulogic_vector(0 to 0);

begin

  -- 4 channels of 12 bits, two lanes each
  interleaved: entity work.link_checker
    generic map(
      name_c => "interleaved",
      config_c => config(
        lane_count => 8, channel_count => 4, interleave => 2,
        frame_sample_count => 2, sample_width => 12,
        check => JESD204_CHECK_CRC12, sample_rate_khz => 1280000,
        lane_map => (7, 6, 5, 4, 3, 2, 1, 0), stream_count => 4),
      beat_count_c => 200, error_period_c => 499,
      flag_min_c => 64, flag_max_c => 3000, cut_time_c => 9 us)
    port map(
      clock_i => clock_s(0), reset_n_i => reset_n_s(0),
      sample_clock_i => clock_s(1), sample_reset_n_i => reset_n_s(1),
      done_o => done_s(0));

  driver: nsl_simulation.driver.simulation_driver
    generic map(
      clock_count => 2,
      reset_count => 2,
      done_count => done_s'length)
    port map(
      clock_period(0) => 10 ns,
      clock_period(1) => 9.3 ns,
      reset_duration(0) => 32 ns,
      reset_duration(1) => 45 ns,
      clock_o => clock_s,
      reset_n_o => reset_n_s,
      done_i => done_s);

end;
