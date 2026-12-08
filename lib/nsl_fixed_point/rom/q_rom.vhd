library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_math, nsl_memory, nsl_fixed_point;
use nsl_fixed_point.fixed_point.all;

entity q_rom is
  generic(
    format_c : q_config_t;
    values_c : nsl_math.real_ext.real_vector
    );
  port(
    clock_i : in std_ulogic;

    read_i : in std_ulogic := '1';
    address_i : in unsigned(nsl_math.arith.log2(values_c'length)-1 downto 0);
    value_o : out q_t
    );
end entity;

architecture beh of q_rom is

  constant w_c : positive := width(format_c);
  constant bytes_c : positive := (w_c + 7) / 8;
  signal data_s : std_ulogic_vector(8 * bytes_c - 1 downto 0);

begin

  storage: nsl_memory.rom.rom_bytes
    generic map(
      word_addr_size_c => address_i'length,
      word_byte_count_c => bytes_c,
      contents_c => nsl_fixed_point.rom.rom_contents(format_c, values_c, address_i'length),
      little_endian_c => true
      )
    port map(
      clock_i => clock_i,

      read_i => read_i,
      address_i => address_i,
      data_o => data_s
      );

  value_o <= from_suv(format_c, data_s(w_c - 1 downto 0));

end architecture;
