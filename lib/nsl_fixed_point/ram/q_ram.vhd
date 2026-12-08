library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_memory, nsl_fixed_point;
use nsl_fixed_point.fixed_point.all;

entity q_ram is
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
end entity;

architecture beh of q_ram is

  constant w_c : positive := width(format_c);
  signal write_data_s, read_data_s : std_ulogic_vector(w_c - 1 downto 0);

begin

  storage: nsl_memory.ram.ram_auto
    generic map(
      addr_size_c => addr_size_c,
      word_size_c => w_c,
      data_word_count_c => 1,
      registered_output_c => registered_output_c,
      lutram_primitives_max_c => lutram_primitives_max_c
      )
    port map(
      clock_i => clock_i,

      write_address_i => write_address_i,
      write_en_i(0) => write_en_i,
      write_data_i => write_data_s,

      read_address_i => read_address_i,
      read_en_i => read_en_i,
      read_data_o => read_data_s
      );

  write_data_s <= to_suv(format_c, write_value_i);
  read_value_o <= from_suv(format_c, read_data_s);

end architecture;
