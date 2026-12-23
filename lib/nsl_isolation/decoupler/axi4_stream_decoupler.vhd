library ieee;
use ieee.std_logic_1164.all;

library nsl_amba;
use nsl_amba.axi4_stream.all;

entity axi4_stream_decoupler is
  generic(
    config_c : config_t
    );
  port(
    decouple_i : in std_ulogic;

    in_i : in master_t;
    in_o : out slave_t;

    out_o : out master_t;
    out_i : in slave_t
    );
end entity;

architecture beh of axi4_stream_decoupler is

begin

  out_o <= transfer(config_c, in_i,
                    force_valid => true,
                    valid => is_valid(config_c, in_i) and decouple_i = '0');
  in_o <= accept(config_c, is_ready(config_c, out_i) and decouple_i = '0');

end architecture;
