library ieee;
use ieee.std_logic_1164.all;

library nsl_simulation;

entity tb is
end tb;

architecture arch of tb is

  type cfg_t is
  record
    in_width: positive;
    axi_width: positive;
    max_length: positive;
  end record;

  type cfg_vector is array(natural range <>) of cfg_t;

  constant cfgs_c : cfg_vector := (
    (1, 32, 16),
    (4, 64, 8),
    (4, 32, 16),
    (1, 64, 2)
    );

  signal clock_s, reset_n_s : std_ulogic;
  signal done_s : std_ulogic_vector(0 to cfgs_c'length-1);

begin

  harnesses: for i in cfgs_c'range
  generate
    h: entity work.harness
      generic map(
        name_c => "in" & integer'image(cfgs_c(i).in_width)
        & "_axi" & integer'image(cfgs_c(i).axi_width)
        & "_len" & integer'image(cfgs_c(i).max_length),
        in_width_c => cfgs_c(i).in_width,
        axi_width_c => cfgs_c(i).axi_width,
        max_length_c => cfgs_c(i).max_length,
        seed_c => i + 1
        )
      port map(
        clock_i => clock_s,
        reset_n_i => reset_n_s,
        done_o => done_s(i)
        );
  end generate;

  watchdog: process
  begin
    wait for 50 ms;
    assert false
      report "Timeout"
      severity failure;
    wait;
  end process;

  driver: nsl_simulation.driver.simulation_driver
    generic map(
      clock_count => 1,
      reset_count => 1,
      done_count => done_s'length
      )
    port map(
      clock_period(0) => 10 ns,
      reset_duration(0) => 32 ns,
      reset_n_o(0) => reset_n_s,
      clock_o(0) => clock_s,
      done_i => done_s
      );

end architecture;
