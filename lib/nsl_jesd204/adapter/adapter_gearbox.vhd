library ieee;
use ieee.std_logic_1164.all;

library nsl_logic;
use nsl_logic.bool.all;

entity adapter_gearbox is
  generic(
    lane_count_c : positive;
    symbol_width_c : positive;
    in_count_c : positive;
    out_count_c : positive
    );
  port(
    reset_n_i : in std_ulogic;
    clock_i : in std_ulogic;

    clear_i : in std_ulogic := '0';

    in_data_i : in std_ulogic_vector(0 to lane_count_c*in_count_c*symbol_width_c-1);
    in_valid_i : in std_ulogic;
    in_ready_o : out std_ulogic;

    out_data_o : out std_ulogic_vector(0 to lane_count_c*out_count_c*symbol_width_c-1);
    out_valid_o : out std_ulogic;
    out_ready_i : in std_ulogic;

    low_o : out std_ulogic
    );
end entity;

architecture beh of adapter_gearbox is

  function gcd(a, b : natural) return natural is
  begin
    if b = 0 then
      return a;
    end if;
    return gcd(b, a mod b);
  end function;

  -- Everything moves by multiples of this many symbols
  constant step_c : positive := gcd(in_count_c, out_count_c);
  constant in_c : positive := in_count_c / step_c;
  constant out_c : positive := out_count_c / step_c;
  constant unit_c : positive := step_c * symbol_width_c;
  constant depth_c : positive := in_c + 2 * out_c;

  type buffer_vector is array (natural range <>)
    of std_ulogic_vector(0 to depth_c*unit_c-1);

  type regs_t is
  record
    data : buffer_vector(0 to lane_count_c-1);
    level : natural range 0 to depth_c;
  end record;

  signal r, rin : regs_t;

begin

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;
    if reset_n_i = '0' then
      r.level <= 0;
    end if;
  end process;

  transition: process(r, clear_i, in_data_i, in_valid_i, out_ready_i) is
    variable push, pop : boolean;
    variable base : natural range 0 to depth_c;
    constant lane_width_c : natural := in_c * unit_c;
  begin
    rin <= r;

    push := in_valid_i = '1' and r.level <= 2 * out_c;
    pop := out_ready_i = '1' and r.level >= out_c;

    base := r.level;
    if pop then
      base := r.level - out_c;
      for l in 0 to lane_count_c-1 loop
        rin.data(l)(0 to (depth_c-out_c)*unit_c-1)
          <= r.data(l)(out_c*unit_c to depth_c*unit_c-1);
      end loop;
    end if;

    rin.level <= base;
    if push then
      if pop then
        rin.level <= r.level + in_c - out_c;
      else
        rin.level <= r.level + in_c;
      end if;
      for pos in 0 to 2 * out_c loop
        if base = pos then
          for l in 0 to lane_count_c-1 loop
            rin.data(l)(pos*unit_c to pos*unit_c+lane_width_c-1)
              <= in_data_i(l*lane_width_c to (l+1)*lane_width_c-1);
          end loop;
        end if;
      end loop;
    end if;

    if clear_i = '1' then
      rin.level <= 0;
    end if;
  end process;

  in_ready_o <= to_logic(r.level <= 2 * out_c);
  out_valid_o <= to_logic(r.level >= out_c);
  low_o <= to_logic(r.level < 2 * out_c);

  outputs: for l in 0 to lane_count_c-1 generate
    out_data_o(l*out_c*unit_c to (l+1)*out_c*unit_c-1)
      <= r.data(l)(0 to out_c*unit_c-1);
  end generate;

end architecture;
