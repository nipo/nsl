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

  -- Complex samples with control bits. Errors get corrected.
  complex_fec: entity work.link_checker
    generic map(
      name_c => "complex_fec",
      config_c => config(
        lane_count => 2, channel_count => 2, is_complex => true,
        sample_width => 14, control_width => 2,
        check => JESD204_CHECK_FEC, emb_multiblock_count => 1),
      beat_count_c => 700, error_period_c => 499,
      flag_min_c => 0, flag_max_c => 0, cut_time_c => 12 us)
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
