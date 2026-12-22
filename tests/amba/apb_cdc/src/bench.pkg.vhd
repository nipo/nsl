library ieee;
use ieee.std_logic_1164.all;

package bench is

  -- Runs transfers through one crossing, checks every one happens
  -- once on the slave side.
  component crossing_bench is
    generic(
      name_c : string
      );
    port(
      clock_i : in std_ulogic_vector(0 to 1);
      reset_n_i : in std_ulogic;
      done_o : out std_ulogic
      );
  end component;

end package;
