library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_math, nsl_memory, nsl_fixed_point;
use nsl_fixed_point.fixed_point.all;

entity q_rom_2p is
  generic(
    format_c : q_config_t;
    values_c : nsl_math.real_ext.real_vector
    );
  port(
    clock_i : in std_ulogic;

    a_read_i : in std_ulogic := '1';
    a_address_i : in unsigned(nsl_math.arith.log2(values_c'length)-1 downto 0);
    a_value_o : out q_t;

    b_read_i : in std_ulogic := '1';
    b_address_i : in unsigned(nsl_math.arith.log2(values_c'length)-1 downto 0);
    b_value_o : out q_t
    );
end entity;

architecture beh of q_rom_2p is

  constant w_c : positive := width(format_c);
  constant bytes_c : positive := (w_c + 7) / 8;
  signal a_data_s, b_data_s : std_ulogic_vector(8 * bytes_c - 1 downto 0);

begin

  storage: nsl_memory.rom.rom_bytes_2p
    generic map(
      word_addr_size_c => a_address_i'length,
      word_byte_count_c => bytes_c,
      contents_c => nsl_fixed_point.rom.rom_contents(format_c, values_c, a_address_i'length),
      little_endian_c => true
      )
    port map(
      clock_i => clock_i,

      a_read_i => a_read_i,
      a_address_i => a_address_i,
      a_data_o => a_data_s,

      b_read_i => b_read_i,
      b_address_i => b_address_i,
      b_data_o => b_data_s
      );

  a_value_o <= from_suv(format_c, a_data_s(w_c - 1 downto 0));
  b_value_o <= from_suv(format_c, b_data_s(w_c - 1 downto 0));

end architecture;
