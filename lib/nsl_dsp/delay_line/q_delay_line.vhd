library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_math, nsl_fixed_point;
use nsl_fixed_point.fixed_point.all;

entity q_delay_line is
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
end entity;

architecture beh of q_delay_line is

  constant use_ram_c : boolean := depth_c >= 2 and depth_c >= ram_min_depth_c;

begin

  regs: if not use_ram_c
  generate
    -- Newest at index 0
    signal line_s : q_vector(0 to depth_c * lanes_c - 1);
  begin
    shift: process(clock_i, reset_n_i) is
    begin
      if rising_edge(clock_i) then
        if push_i = '1' then
          line_s(0 to lanes_c - 1) <= value_i;
          for d in 1 to depth_c - 1
          loop
            line_s(d * lanes_c to (d + 1) * lanes_c - 1)
              <= line_s((d - 1) * lanes_c to d * lanes_c - 1);
          end loop;
        end if;
      end if;
      if reset_n_i = '0' then
        line_s <= (others => zero(format_c));
      end if;
    end process;

    value_o <= line_s((depth_c - 1) * lanes_c to depth_c * lanes_c - 1);
  end generate;

  ram: if use_ram_c
  generate
    constant addr_size_c : positive := nsl_math.arith.log2(depth_c);
    signal pointer_s : natural range 0 to depth_c - 1;
    signal primed_s : boolean;
    signal read_address_s, write_address_s : unsigned(addr_size_c - 1 downto 0);
    signal read_s : q_vector(0 to lanes_c - 1);

    function next_pointer(p : natural) return natural is
    begin
      if p = depth_c - 1 then
        return 0;
      end if;
      return p + 1;
    end function;
  begin
    track: process(clock_i, reset_n_i) is
    begin
      if rising_edge(clock_i) then
        if push_i = '1' then
          pointer_s <= next_pointer(pointer_s);
          if pointer_s = depth_c - 1 then
            primed_s <= true;
          end if;
        end if;
      end if;
      if reset_n_i = '0' then
        pointer_s <= 0;
        primed_s <= false;
      end if;
    end process;

    write_address_s <= to_unsigned(pointer_s, addr_size_c);
    -- The slot the next push replaces
    read_address_s <= to_unsigned(next_pointer(pointer_s), addr_size_c) when push_i = '1'
                      else to_unsigned(pointer_s, addr_size_c);

    lanes: for l in 0 to lanes_c - 1
    generate
      storage: nsl_fixed_point.ram.q_ram
        generic map(
          format_c => format_c,
          addr_size_c => addr_size_c
          )
        port map(
          clock_i => clock_i,
          write_address_i => write_address_s,
          write_en_i => push_i,
          write_value_i => value_i(l),
          read_address_i => read_address_s,
          read_value_o => read_s(l)
          );
    end generate;

    value_o <= read_s when primed_s else (others => zero(format_c));
  end generate;

end architecture;
