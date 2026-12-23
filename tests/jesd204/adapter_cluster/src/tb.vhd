library ieee;
use ieee.std_logic_1164.all;

library nsl_jesd204, nsl_simulation;
use nsl_jesd204.jesd204.all;

entity tb is
end tb;

architecture arch of tb is

  signal clock_s : std_ulogic_vector(0 to 1);
  signal reset_n_s : std_ulogic_vector(0 to 0);
  signal done_s : std_ulogic_vector(0 to 1);

begin

  -- Both links run at 1.25 Gbps per lane
  octets: entity work.cluster_checker
    generic map(
      name_c => "8b10b",
      config_c => config(
        encoding => JESD204_8B10B, lane_octet_count => 2,
        lane_count => 2, channel_count => 2, sample_width => 16,
        sample_rate_khz => 62500, lane_map => (1, 0)),
      beat_count_c => 1500, cut_time_c => 25 us)
    port map(ref_clock_i => clock_s(0), sample_clock_i => clock_s(1),
             reset_n_i => reset_n_s(0), done_o => done_s(0));

  blocks: entity work.cluster_checker
    generic map(
      name_c => "64b66b",
      config_c => config(
        encoding => JESD204_64B66B, check => JESD204_CHECK_CRC12,
        lane_count => 2, channel_count => 2, sample_width => 16,
        sample_rate_khz => 75758),
      beat_count_c => 300, cut_time_c => 45 us)
    port map(ref_clock_i => clock_s(0), sample_clock_i => clock_s(1),
             reset_n_i => reset_n_s(0), done_o => done_s(1));

  driver: nsl_simulation.driver.simulation_driver
    generic map(
      clock_count => 2,
      reset_count => 1,
      done_count => done_s'length)
    port map(
      clock_period(0) => 8 ns,
      clock_period(1) => 14 ns,
      reset_duration(0) => 50 ns,
      clock_o => clock_s,
      reset_n_o => reset_n_s,
      done_i => done_s);

end;
