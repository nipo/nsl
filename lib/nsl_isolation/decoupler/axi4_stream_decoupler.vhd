library ieee;
use ieee.std_logic_1164.all;

library nsl_amba, nsl_logic, nsl_isolation;
use nsl_amba.axi4_stream.all;
use nsl_logic.bool.all;
use nsl_isolation.decoupler.all;

entity axi4_stream_decoupler is
  generic(
    config_c : config_t;
    policy_c : stream_policy_t;
    to_region_c : boolean
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;
    upstream_reset_n_i : in std_ulogic := '1';

    decouple_i : in std_ulogic;
    closed_o : out std_ulogic;

    in_i : in master_t;
    in_o : out slave_t;

    out_o : out master_t;
    out_i : in slave_t
    );
end entity;

architecture beh of axi4_stream_decoupler is

  type state_t is (
    -- Beats pass. With decouple_i, closes at the next packet boundary.
    ST_OPEN,
    -- Nothing passes. With STREAM_DROP, upstream packets are taken and
    -- discarded.
    ST_CLOSED
    );

  type regs_t is
  record
    state : state_t;
    -- A packet started from upstream and did not end yet: passing
    -- through when open, being dropped when closed
    in_packet : boolean;
  end record;

  signal r, rin : regs_t;

begin

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;
    if reset_n_i = '0' then
      r.state <= ST_CLOSED;
      r.in_packet <= false;
    end if;
  end process;

  transition: process(r, decouple_i, upstream_reset_n_i, in_i, out_i) is
    variable in_packet : boolean;
  begin
    rin <= r;
    in_packet := r.in_packet;

    case r.state is
      when ST_OPEN =>
        if is_valid(config_c, in_i) and is_ready(config_c, out_i) then
          in_packet := not is_last(config_c, in_i);
        end if;
        -- Packet boundary. A first beat shown and not taken yet is
        -- withdrawn toward the region only, which is reset next (and
        -- may refuse new packets once asked to shut down). Toward the
        -- static side, a beat shown is kept until taken, as AXI wants:
        -- its packet passes, the gate closes after it.
        if decouple_i = '1' and not in_packet
          and (to_region_c
               or not (is_valid(config_c, in_i) and not is_ready(config_c, out_i))) then
          rin.state <= ST_CLOSED;
        end if;

      when ST_CLOSED =>
        if policy_c = STREAM_DROP and is_valid(config_c, in_i) then
          in_packet := not is_last(config_c, in_i);
        end if;
        -- Open between packets only: the rest of a packet being dropped
        -- is dropped too.
        if decouple_i = '0' and not in_packet then
          rin.state <= ST_OPEN;
        end if;
    end case;

    -- An upstream that is reset starts again between packets
    if upstream_reset_n_i = '0' then
      in_packet := false;
    end if;
    rin.in_packet <= in_packet;
  end process;

  moore: process(r, in_i, out_i) is
  begin
    case r.state is
      when ST_OPEN =>
        out_o <= in_i;
        in_o <= accept(config_c, is_ready(config_c, out_i));

      when ST_CLOSED =>
        out_o <= transfer(config_c, in_i, force_valid => true, valid => false);
        in_o <= accept(config_c, policy_c = STREAM_DROP);
    end case;

    closed_o <= to_logic(r.state = ST_CLOSED);
  end process;

end architecture;
