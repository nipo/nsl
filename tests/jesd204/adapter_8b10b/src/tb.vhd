library ieee;
use ieee.std_logic_1164.all;

library nsl_jesd204, nsl_simulation;
use nsl_jesd204.jesd204.all;

entity tb is
end tb;

architecture arch of tb is

  signal clock_s, reset_n_s : std_ulogic_vector(0 to 1);
  signal done_s : std_ulogic_vector(0 to 2);

begin

  -- 4 channels of 12 bits, two lanes each
  interleaved: entity work.link_checker
    generic map(
      name_c => "interleaved",
      config_c => config(
        encoding => JESD204_8B10B,
        lane_count => 8, channel_count => 4, interleave => 2,
        frame_sample_count => 5, sample_width => 12,
        multiframe_frame_count => 4, stream_count => 2),
      beat_count_c => 600, flag_min_c => 1, flag_max_c => 60,
      cut_time_c => 8 us)
    port map(
      clock_i => clock_s(0), reset_n_i => reset_n_s(0),
      sample_clock_i => clock_s(1), sample_reset_n_i => reset_n_s(1),
      done_o => done_s(0));

  -- Words split over lanes, one octet per lane and frame
  dense: entity work.link_checker
    generic map(
      name_c => "dense",
      config_c => config(
        encoding => JESD204_8B10B, high_density => true,
        lane_count => 4, channel_count => 1, is_complex => true,
        sample_width => 14, control_width => 1, offset_binary => true),
      beat_count_c => 1500, flag_min_c => 1, flag_max_c => 60,
      cut_time_c => 8 us)
    port map(
      clock_i => clock_s(0), reset_n_i => reset_n_s(0),
      sample_clock_i => clock_s(1), sample_reset_n_i => reset_n_s(1),
      done_o => done_s(1));

  -- Not scrambled, samples missing at some point
  clear_late: entity work.link_checker
    generic map(
      name_c => "clear_late",
      config_c => config(
        encoding => JESD204_8B10B, scrambled => false,
        lane_count => 2, channel_count => 2,
        sample_width => 12, frame_sample_count => 2,
        lane_octet_count => 2),
      beat_count_c => 1500, flag_min_c => 1, flag_max_c => 60,
      cut_time_c => 8 us, gap_after_c => 1500, zero_beat_count_c => 6)
    port map(
      clock_i => clock_s(0), reset_n_i => reset_n_s(0),
      sample_clock_i => clock_s(1), sample_reset_n_i => reset_n_s(1),
      done_o => done_s(2));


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
