library ieee;
use ieee.std_logic_1164.all;

library nsl_amba, nsl_logic;
use nsl_amba.axi4_stream.all;
use nsl_logic.bool.all;

entity axi4_stream_decoupler is
  generic(
    config_c : config_t;
    in_from_region_c : boolean
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;

    decouple_i : in std_ulogic;
    force_i : in std_ulogic;
    closed_o : out std_ulogic;
    truncated_o : out std_ulogic;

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
    -- Forced cut inside a packet: sending beat to downstream to end it
    ST_FLUSH,
    -- Nothing passes
    ST_CLOSED
    );

  type regs_t is
  record
    state : state_t;
    -- A packet started through the gate and did not end yet
    in_packet : boolean;
    -- Last beat transferred, then the beat to send in ST_FLUSH
    beat : master_t;
    -- In ST_FLUSH: beat is a stalled one, a closing beat follows
    closing_next : boolean;
    -- Dropping the rest of a cut packet from upstream, until its last
    -- beat, even once open again
    drop : boolean;
    truncated : std_ulogic;
  end record;

  signal r, rin : regs_t;

  -- A beat ending a cut packet: no data, the routing of the packet
  function closing(b : master_t) return master_t
  is
    variable ret : master_t := b;
  begin
    ret.data := (others => (others => '0'));
    ret.keep := (others => '0');
    ret.strobe := (others => '0');
    ret.valid := '1';
    ret.last := '1';
    return ret;
  end function;

begin

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;
    if reset_n_i = '0' then
      r.state <= ST_CLOSED;
      r.in_packet <= false;
      r.closing_next <= false;
      r.drop <= false;
      r.truncated <= '0';
    end if;
  end process;

  transition: process(r, decouple_i, force_i, in_i, out_i) is
    variable shown, taken, upstream_taken, in_packet : boolean;
  begin
    rin <= r;
    rin.truncated <= '0';

    case r.state is
      when ST_OPEN =>
        shown := is_valid(config_c, in_i) and not r.drop;
        taken := shown and is_ready(config_c, out_i);
        in_packet := r.in_packet;
        if taken then
          in_packet := not is_last(config_c, in_i);
          rin.beat <= in_i;
        end if;
        rin.in_packet <= in_packet;
        if r.drop and is_valid(config_c, in_i) and is_last(config_c, in_i) then
          rin.drop <= false;
        end if;

        if force_i = '1' then
          -- Inside a packet, upstream gives its shown beat now (see in_o)
          if shown and not taken and r.in_packet then
            -- Downstream saw it: send it unchanged, then end the packet
            rin.state <= ST_FLUSH;
            rin.beat <= in_i;
            rin.closing_next <= not is_last(config_c, in_i);
            rin.drop <= not is_last(config_c, in_i) and not in_from_region_c;
            rin.truncated <= to_logic(not is_last(config_c, in_i));
          elsif in_packet then
            rin.state <= ST_FLUSH;
            if taken then
              rin.beat <= closing(in_i);
            else
              rin.beat <= closing(r.beat);
            end if;
            rin.closing_next <= false;
            rin.drop <= not in_from_region_c;
            rin.truncated <= '1';
          else
            -- Between packets: a first beat waiting is withdrawn
            rin.state <= ST_CLOSED;
          end if;
        elsif decouple_i = '1' and not in_packet then
          -- Packet boundary. A first beat waiting to be taken is
          -- withdrawn: its sender keeps it until coupled again.
          rin.state <= ST_CLOSED;
        end if;

      when ST_FLUSH =>
        upstream_taken := r.drop and is_valid(config_c, in_i);
        if upstream_taken and is_last(config_c, in_i) then
          rin.drop <= false;
        end if;
        if is_ready(config_c, out_i) then
          if r.closing_next then
            rin.beat <= closing(r.beat);
            rin.closing_next <= false;
          else
            rin.state <= ST_CLOSED;
          end if;
        end if;

      when ST_CLOSED =>
        upstream_taken := r.drop and is_valid(config_c, in_i);
        if upstream_taken and is_last(config_c, in_i) then
          rin.drop <= false;
        end if;
        if decouple_i = '0' and force_i = '0' then
          rin.state <= ST_OPEN;
          rin.in_packet <= false;
        end if;
    end case;
  end process;

  moore: process(r, in_i, out_i, force_i) is
  begin
    case r.state is
      when ST_OPEN =>
        out_o <= transfer(config_c, in_i,
                          force_valid => true,
                          valid => is_valid(config_c, in_i) and not r.drop);
        in_o <= accept(config_c, r.drop or is_ready(config_c, out_i)
                       or (force_i = '1' and r.in_packet));

      when ST_FLUSH =>
        out_o <= r.beat;
        in_o <= accept(config_c, r.drop);

      when ST_CLOSED =>
        out_o <= transfer(config_c, in_i,
                          force_valid => true,
                          valid => false);
        in_o <= accept(config_c, r.drop);
    end case;

    closed_o <= to_logic(r.state = ST_CLOSED);
    truncated_o <= r.truncated;
  end process;

end architecture;
