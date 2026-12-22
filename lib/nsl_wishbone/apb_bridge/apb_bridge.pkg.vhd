library ieee;
use ieee.std_logic_1164.all;

library nsl_amba, nsl_wishbone;

-- Access to APB peripherals from a Wishbone bus.
package apb_bridge is

  -- Wishbone slave, APB master, one access at a time.
  --
  -- The Wishbone bus is B4 classic, either standard or pipelined.
  -- Both buses have the same data width, bytes keep their addresses.
  -- The APB address is the low part of the Wishbone byte address.
  --
  -- APB wait states hold the Wishbone access, for as long as the
  -- peripheral needs: the timeout of the Wishbone master must be
  -- longer than that.  A master dropping its cycle before termination
  -- gets no termination, the APB transfer still completes.
  --
  -- APB errors terminate with an error.  So do writes to a part of a
  -- word when the APB configuration has no strobe, without any APB
  -- transfer.
  component wishbone_apb_bridge is
    generic(
      wb_config_c : nsl_wishbone.wishbone.wb_config_t;
      apb_config_c : nsl_amba.apb.config_t
      );
    port(
      clock_i : in std_ulogic;
      reset_n_i : in std_ulogic;

      wb_i : in nsl_wishbone.wishbone.wb_req_t;
      wb_o : out nsl_wishbone.wishbone.wb_ack_t;

      apb_o : out nsl_amba.apb.master_t;
      apb_i : in nsl_amba.apb.slave_t
      );
  end component;

end package;
