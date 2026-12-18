library ieee;
use ieee.std_logic_1164.all;

library nsl_amba;
use nsl_amba.axi4_stream.all;

-- One-beat register slice, a.k.a. forward register slice.
--
-- Valid and payload come from registers, ready is combinational:
-- in_o.ready is asserted when the slice is empty, or when its beat
-- leaves in the same cycle. Throughput is one beat per cycle, latency
-- is one cycle.
--
-- This only breaks the forward path (valid and payload). The backward
-- path (ready) goes through one gate, so a chain of these slices is a
-- chain of ready gates. Where the ready path is the long one, use
-- axi4_stream_slice. In exchange, this one holds one beat instead of
-- two and has no payload multiplexer: about half the registers.
--
-- The payload registers load the input whenever the slice can take a
-- beat, whether in_i is valid or not. in_i.valid only feeds the valid
-- register, never a register enable.
--
-- Reset is synchronous. Ready and valid stay low until the first clock
-- edge that samples reset_n_i high, so no handshake completes on an
-- edge where the slice is held in reset. Payload registers are not
-- reset.
entity axi4_stream_fwd_slice is
  generic(
    config_c : config_t
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;

    in_i : in master_t;
    in_o : out slave_t;

    out_o : out master_t;
    out_i : in slave_t
    );
end entity;

architecture beh of axi4_stream_fwd_slice is

  constant elements_c : string := "idskoul";
  subtype word_t is std_ulogic_vector(vector_length(config_c, elements_c)-1 downto 0);

  signal ready_en_r : boolean := false;
  signal valid_r : boolean := false;
  signal data_r : word_t;
  signal load_s : boolean;

begin

  load_s <= ready_en_r and (is_ready(config_c, out_i) or not valid_r);

  regs: process(clock_i) is
  begin
    if rising_edge(clock_i) then
      if load_s then
        valid_r <= is_valid(config_c, in_i);
        data_r <= vector_pack(config_c, elements_c, in_i);
      end if;
      ready_en_r <= true;

      if reset_n_i = '0' then
        ready_en_r <= false;
        valid_r <= false;
      end if;
    end if;
  end process;

  in_o <= accept(config_c, load_s);
  out_o <= transfer(config_c,
                    vector_unpack(config_c, elements_c, data_r),
                    force_valid => true, valid => valid_r);

end architecture;
