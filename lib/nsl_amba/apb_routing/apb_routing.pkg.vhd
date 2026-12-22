library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba;
use nsl_amba.apb.all;

package apb_routing is

  component apb_dispatch is
    generic(
      config_c : config_t;
      routing_table_c : nsl_amba.address.address_vector
      );
    port(
      clock_i : in std_ulogic;
      reset_n_i : in std_ulogic;

      in_i : in master_t;
      in_o : out slave_t;

      out_o : out master_vector(0 to routing_table_c'length-1);
      out_i : in slave_vector(0 to routing_table_c'length-1)
      );
  end component;

  -- Clock domain crossing between an APB master and its slaves, one
  -- transfer at a time.
  --
  -- The master is held with wait states until the transfer completed
  -- in the other domain. A transfer takes around six cycles of each
  -- clock besides those of the slave. Clocks need no relation.
  --
  -- The reset is asynchronous, and applies to both sides. The master
  -- should be in reset along: a transfer the reset interrupts gets no
  -- answer.
  --
  -- The configuration needs ready. Protection, realm, wakeup and user
  -- signals do not cross.
  component apb_cdc is
    generic(
      config_c : config_t
      );
    port(
      -- 0: master side (in), 1: slave side (out).
      clock_i : in std_ulogic_vector(0 to 1);
      reset_n_i : in std_ulogic;

      in_i : in master_t;
      in_o : out slave_t;

      out_o : out master_t;
      out_i : in slave_t
      );
  end component;

end package apb_routing;
