library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_memory, nsl_fixed_point;
use nsl_fixed_point.fixed_point.all;

-- RAMs of fixed point values, storing width(format_c) bits per word.
package ram is

  -- Simple dual-port RAM, one write port, one read port, one clock,
  -- implemented by nsl_memory.ram.ram_auto.
  --
  -- A read value appears on the output the cycle after its address is
  -- presented with read_en_i asserted, or two cycles after with
  -- registered_output_c. Reading an address in the cycle it is written
  -- gives an undefined value.
  component q_ram is
    generic(
      format_c : q_config_t;
      addr_size_c : natural;
      registered_output_c : boolean := false;
      lutram_primitives_max_c : natural := nsl_memory.ram.ram_auto_lutram_primitives_max_c
      );
    port(
      clock_i : in std_ulogic;

      write_address_i : in unsigned(addr_size_c-1 downto 0);
      write_en_i : in std_ulogic;
      write_value_i : in q_t;

      read_address_i : in unsigned(addr_size_c-1 downto 0);
      read_en_i : in std_ulogic := '1';
      read_value_o : out q_t
      );
  end component;

end package ram;
