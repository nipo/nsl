library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_data;
use nsl_amba.axi4_stream.all;
use nsl_amba.stream_mux.all;
use nsl_data.bytestream.all;

entity axi4_stream_mux_deframer is
  port (
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;

    in_i : in master_t;
    in_o : out slave_t;

    out_o : out master_t;
    out_i : in slave_t
    );
end entity;

architecture beh of axi4_stream_mux_deframer is

  type state_t is (ST_RESET, ST_HEADER, ST_PREFIXED, ST_FIRST, ST_BODY,
                   ST_DROP);

  type regs_t is
  record
    state : state_t;
    last, user : boolean;
  end record;

  signal r, rin : regs_t;

begin

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;
    if reset_n_i = '0' then
      r.state <= ST_RESET;
    end if;
  end process;

  transition: process(r, in_i, out_i) is
    variable b : byte;
    variable link_last : boolean;
  begin
    rin <= r;

    b := bytes(link_config_c, in_i)(0);
    link_last := is_last(link_config_c, in_i);

    case r.state is
      when ST_RESET =>
        rin.state <= ST_HEADER;

      when ST_HEADER | ST_PREFIXED =>
        if is_valid(link_config_c, in_i) then
          if link_last then
            -- A frame of headers only carries nothing.
            rin.state <= ST_HEADER;
          elsif r.state = ST_HEADER and b = STREAM_MUX_USER_FIRST_C then
            rin.state <= ST_PREFIXED;
          elsif b(7) = '0' and b(5 downto 0) = "000000" then
            rin.last <= b(6) = '1';
            rin.user <= r.state = ST_PREFIXED;
            rin.state <= ST_FIRST;
          else
            rin.state <= ST_DROP;
          end if;
        end if;

      when ST_FIRST | ST_BODY =>
        if is_valid(link_config_c, in_i)
          and is_ready(channel_config_c, out_i) then
          if link_last then
            rin.state <= ST_HEADER;
          else
            rin.state <= ST_BODY;
          end if;
        end if;

      when ST_DROP =>
        if is_valid(link_config_c, in_i) and link_last then
          rin.state <= ST_HEADER;
        end if;
    end case;
  end process;

  mealy: process(r, in_i, out_i) is
    variable u : std_ulogic_vector(0 downto 0);
  begin
    out_o <= transfer_defaults(channel_config_c);
    in_o <= accept(link_config_c, r.state /= ST_RESET);

    case r.state is
      when ST_FIRST | ST_BODY =>
        u(0) := '0';
        if r.state = ST_FIRST and r.user then
          u(0) := '1';
        end if;
        out_o <= transfer(channel_config_c,
                          bytes => bytes(link_config_c, in_i),
                          user => u,
                          valid => is_valid(link_config_c, in_i),
                          last => r.last and is_last(link_config_c, in_i));
        in_o <= accept(link_config_c, is_ready(channel_config_c, out_i));

      when others =>
        null;
    end case;
  end process;

end architecture;
