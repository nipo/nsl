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

  function c8(octets : positive; scrambled : boolean; samples : positive) return config_t is
  begin
    return config(lane_count => 1, channel_count => 1, sample_width => 16,
                  frame_sample_count => samples, encoding => JESD204_8B10B,
                  scrambled => scrambled, lane_octet_count => octets);
  end function;

begin

  o1: entity work.lane_checker
    generic map(name_c => "8b10b 1", config_c => c8(1, true, 1))
    port map(clock_s(0), reset_n_s(0), done_s(0));
  o2: entity work.lane_checker
    generic map(name_c => "8b10b 2", config_c => c8(2, false, 1), skew_c => 1)
    port map(clock_s(0), reset_n_s(0), done_s(1));
  o4: entity work.lane_checker
    generic map(name_c => "8b10b 4", config_c => c8(4, true, 4), skew_c => 3)
    port map(clock_s(0), reset_n_s(0), done_s(2));
  o4u: entity work.lane_checker
    generic map(name_c => "8b10b 4 clear", config_c => c8(4, false, 3), skew_c => 2,
                interval_c => 3, word_count_c => 2800)
    port map(clock_s(0), reset_n_s(0), done_s(3));
  o8: entity work.lane_checker
    generic map(name_c => "8b10b 8", config_c => c8(8, true, 1), skew_c => 5)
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
