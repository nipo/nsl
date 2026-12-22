library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_simulation;
use nsl_amba.apb.all;
use nsl_simulation.assertions.all;

entity crossing_bench is
  generic(
    name_c : string
    );
  port(
    clock_i : in std_ulogic_vector(0 to 1);
    reset_n_i : in std_ulogic;
    done_o : out std_ulogic
    );
end entity;

-- Slave registers: 0 to 3 hold data, 4 fails reads, 5 counts writes, 6
-- counts reads but its own. Accesses take 0 to 3 wait states.
architecture arch of crossing_bench is

  constant config_c : config_t := config(address_width => 12,
                                         data_bus_width => 32,
                                         err => true);

  signal master_s, slave_s : bus_t;
  signal reg_no_s : integer range 0 to 7;
  signal w_value_s, r_value_s : unsigned(31 downto 0);
  signal w_strobe_s, r_strobe_s, ready_s, r_error_s : std_ulogic;
  signal wait_s : unsigned(1 downto 0);
  signal writes_s, reads_s : unsigned(31 downto 0);
  type word_vector is array(natural range <>) of unsigned(31 downto 0);
  signal data_s : word_vector(0 to 3);

begin

  stimulus: process is
    variable value : unsigned(31 downto 0);
    variable err : boolean;
    variable reads : natural := 0;

    procedure read_expect(reg : natural; expected : unsigned(31 downto 0)) is
    begin
      apb_read(config_c, clock_i(0), master_s.s, master_s.m,
               addr => to_unsigned(4 * reg, 12), val => value, err => err);
      assert not err
        report name_c & ": unexpected error on register " & integer'image(reg)
        severity failure;
      assert value = expected
        report name_c & ": bad value on register " & integer'image(reg)
        severity failure;
    end procedure;
  begin
    done_o <= '0';
    master_s.m <= transfer_idle(config_c);
    wait until reset_n_i = '1';
    wait until falling_edge(clock_i(0));

    for round in 1 to 16
    loop
      for reg in 0 to 3
      loop
        apb_write(config_c, clock_i(0), master_s.s, master_s.m,
                  addr => to_unsigned(4 * reg, 12),
                  val => to_unsigned(round * 16#1030507# + reg * 16#110000#, 32),
                  err => err);
        assert not err
          report name_c & ": unexpected write error"
          severity failure;
      end loop;

      for reg in 3 downto 0
      loop
        read_expect(reg, to_unsigned(round * 16#1030507# + reg * 16#110000#, 32));
      end loop;

      apb_read(config_c, clock_i(0), master_s.s, master_s.m,
               addr => to_unsigned(16, 12), val => value, err => err);
      assert err
        report name_c & ": missing read error"
        severity failure;

      read_expect(5, to_unsigned(round * 4, 32));
      reads := reads + 6;
      read_expect(6, to_unsigned(reads, 32));

      for i in 1 to round
      loop
        wait until falling_edge(clock_i(0));
      end loop;
    end loop;

    done_o <= '1';
    wait;
  end process;

  dut: nsl_amba.apb_routing.apb_cdc
    generic map(
      config_c => config_c
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_i,
      in_i => master_s.m,
      in_o => master_s.s,
      out_o => slave_s.m,
      out_i => slave_s.s
      );

  regmap: nsl_amba.apb.apb_regmap
    generic map(
      config_c => config_c,
      reg_count_l2_c => 3
      )
    port map(
      clock_i => clock_i(1),
      reset_n_i => reset_n_i,

      apb_i => slave_s.m,
      apb_o => slave_s.s,

      reg_no_o => reg_no_s,
      w_value_o => w_value_s,
      w_strobe_o => w_strobe_s,
      w_ready_i => ready_s,
      r_value_i => r_value_s,
      r_strobe_o => r_strobe_s,
      r_valid_i => ready_s,
      r_error_i => r_error_s
      );

  ready_s <= '1' when wait_s = 0 else '0';
  r_error_s <= '1' when reg_no_s = 4 else '0';

  with reg_no_s select r_value_s <=
    data_s(0) when 0,
    data_s(1) when 1,
    data_s(2) when 2,
    data_s(3) when 3,
    writes_s when 5,
    reads_s when 6,
    (others => '0') when others;

  slave: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i(1)) then
      wait_s <= wait_s + 1;
      if w_strobe_s = '1' and ready_s = '1' then
        writes_s <= writes_s + 1;
        if reg_no_s < 4 then
          data_s(reg_no_s) <= w_value_s;
        end if;
      end if;
      if r_strobe_s = '1' and ready_s = '1' and reg_no_s /= 6 then
        reads_s <= reads_s + 1;
      end if;
    end if;

    if reset_n_i = '0' then
      wait_s <= (others => '0');
      writes_s <= (others => '0');
      reads_s <= (others => '0');
    end if;
  end process;

end architecture;
