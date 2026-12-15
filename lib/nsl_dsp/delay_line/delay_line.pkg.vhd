library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_fixed_point;

package delay_line is

  component delay_line_regs is
    generic(
      data_width_c : integer;
      cycles_c : integer
      );
    port(
      reset_n_i : in  std_ulogic;
      clock_i : in  std_ulogic;

      ready_o : out std_ulogic;
      valid_i : in  std_ulogic;
      data_i : in std_ulogic_vector(data_width_c-1 downto 0);
      data_o : out std_ulogic_vector(data_width_c-1 downto 0)
      );
  end component;

  component delay_line_variable is
    generic(
      data_width_c : integer;
      delay_width_c : positive
      );
    port(
      reset_n_i : in  std_ulogic;
      clock_i : in  std_ulogic;

      ready_o : out std_ulogic;
      valid_i : in  std_ulogic;
      delay_i : in unsigned(delay_width_c-1 downto 0);
      data_i : in std_ulogic_vector(data_width_c-1 downto 0);
      data_o : out std_ulogic_vector(data_width_c-1 downto 0)
      );
  end component;

  -- Delay line of fixed point values, advancing on pushes.
  --
  -- value_o is the vector pushed depth_c pushes before the next one, or
  -- zero before depth_c pushes after reset. A push takes value_i in the
  -- cycle push_i is asserted, value_o reads the value it replaces in
  -- the same cycle.
  --
  -- Lines of at least ram_min_depth_c values, and of at least 2, are
  -- stored in RAM, shorter ones in registers.
  component q_delay_line is
    generic(
      format_c : nsl_fixed_point.fixed_point.q_config_t;
      lanes_c : positive := 1;
      depth_c : positive;
      ram_min_depth_c : positive := 16
      );
    port(
      clock_i : in std_ulogic;
      reset_n_i : in std_ulogic;

      push_i : in std_ulogic;
      value_i : in nsl_fixed_point.fixed_point.q_vector(0 to lanes_c - 1);
      value_o : out nsl_fixed_point.fixed_point.q_vector(0 to lanes_c - 1)
      );
  end component;

end package delay_line;
