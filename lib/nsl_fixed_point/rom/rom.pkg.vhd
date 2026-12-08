library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_math, nsl_data, nsl_fixed_point;
use nsl_fixed_point.fixed_point.all;

-- ROMs of fixed point values.
--
-- Contents are given as reals, converted to format_c at elaboration
-- following its policies. Address i reads the i-th element of values_c
-- from the left. Addresses beyond values_c read an undefined value.
-- A value appears on the output the cycle after its address is
-- presented with read asserted, and stays until the next read.
package rom is

  component q_rom is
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
  end component;

  -- Two read ports on the same contents
  component q_rom_2p is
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
  end component;

  -- Contents of a byte ROM of 2 ** address_width words holding values
  -- in format c, as little endian, right aligned containers.
  function rom_contents(c: q_config_t;
                        values: nsl_math.real_ext.real_vector;
                        address_width: natural)
    return nsl_data.bytestream.byte_string;

end package rom;

package body rom is

  function rom_contents(c: q_config_t;
                        values: nsl_math.real_ext.real_vector;
                        address_width: natural)
    return nsl_data.bytestream.byte_string
  is
    constant serial: nsl_fixed_point.serialization.q_serial_t
      := nsl_fixed_point.serialization.q_serial(padding => nsl_fixed_point.serialization.Q_PAD_DONT_CARE);
    constant cb: positive := nsl_fixed_point.serialization.container_bytes(c, serial);
    variable ret: nsl_data.bytestream.byte_string(0 to cb * 2 ** address_width - 1);
    variable k: natural := 0;
  begin
    assert values'length <= 2 ** address_width
      report "rom_contents: " & integer'image(values'length)
      & " values do not fit " & integer'image(address_width) & " address bits"
      severity failure;

    ret := (others => (others => '-'));
    for i in values'range
    loop
      ret(k * cb to k * cb + cb - 1)
        := nsl_fixed_point.serialization.to_bytes(c, serial, to_q(c, values(i)));
      k := k + 1;
    end loop;
    return ret;
  end function;

end package body rom;
