library ieee;
use ieee.std_logic_1164.all;

-- Bits are kept in arrival order in a buffer long enough to hold
-- less than an output word plus one input word:
-- output_width_c - 1 + input_width_c.  An input word is only taken
-- when the buffer cannot make an output word on its own, so one
-- taken word always completes one, and the fill never exceeds the
-- buffer.
entity gearbox_narrow is
  generic(
    input_width_c : positive;
    output_width_c : positive
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;

    in_i : in std_ulogic_vector(0 to input_width_c - 1);
    in_valid_i : in std_ulogic := '1';
    in_ready_o : out std_ulogic;

    out_o : out std_ulogic_vector(0 to output_width_c - 1);
    out_valid_o : out std_ulogic
    );
end entity;

architecture beh of gearbox_narrow is

  constant buffer_width_c : positive := output_width_c - 1 + input_width_c;
  constant dont_care_c : std_ulogic_vector(0 to output_width_c - 1) := (others => '-');

  type regs_t is
  record
    data : std_ulogic_vector(0 to buffer_width_c - 1);
    fill : integer range 0 to buffer_width_c;
    out_data : std_ulogic_vector(0 to output_width_c - 1);
    out_valid : std_ulogic;
  end record;

  signal r, rin : regs_t;

begin

  assert input_width_c >= output_width_c
    report "gearbox_narrow: input_width_c must not be below output_width_c"
    severity failure;

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;

    if reset_n_i = '0' then
      r.fill <= 0;
      r.out_valid <= '0';
    end if;
  end process;

  transition: process(r, in_i, in_valid_i) is
    variable data : std_ulogic_vector(0 to buffer_width_c - 1);
    variable total : integer range 0 to buffer_width_c;
  begin
    rin <= r;

    data := r.data;
    total := r.fill;
    if r.fill < output_width_c and in_valid_i = '1' then
      for i in 0 to buffer_width_c - 1
      loop
        if i >= r.fill and i < r.fill + input_width_c then
          data(i) := in_i(i - r.fill);
        end if;
      end loop;
      total := r.fill + input_width_c;
    end if;

    if total >= output_width_c then
      rin.out_valid <= '1';
      rin.out_data <= data(0 to output_width_c - 1);
      rin.data <= data(output_width_c to buffer_width_c - 1) & dont_care_c;
      rin.fill <= total - output_width_c;
    else
      rin.out_valid <= '0';
      rin.data <= data;
      rin.fill <= total;
    end if;
  end process;

  moore: process(r) is
  begin
    if r.fill < output_width_c then
      in_ready_o <= '1';
    else
      in_ready_o <= '0';
    end if;
  end process;

  out_o <= r.out_data;
  out_valid_o <= r.out_valid;

end architecture;
