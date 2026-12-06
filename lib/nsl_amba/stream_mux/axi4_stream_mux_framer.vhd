library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_data;
use nsl_amba.axi4_stream.all;
use nsl_amba.stream_mux.all;
use nsl_data.bytestream.all;

entity axi4_stream_mux_framer is
  generic (
    max_payload_c : integer range 1 to 4096 := 64;
    depth_c : integer range 4 to 65536 := 128
    );
  port (
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;

    in_i : in master_t;
    in_o : out slave_t;

    out_o : out master_t;
    out_i : in slave_t
    );
end entity;

architecture beh of axi4_stream_mux_framer is

  type state_t is (ST_RESET, ST_DESC, ST_PREFIX, ST_HEADER, ST_DATA);

  type regs_t is
  record
    state : state_t;
    left : natural range 0 to max_payload_c;
    last, user : boolean;
  end record;

  signal r, rin : regs_t;

  signal data_s, desc_s : master_t;
  signal data_ack_s, desc_ack_s : slave_t;

  function data_header(last : boolean) return byte is
  begin
    if last then
      return x"40";
    end if;
    return x"00";
  end function;

begin

  chunker: nsl_amba.stream_mux.axi4_stream_mux_chunker
    generic map(
      max_payload_c => max_payload_c,
      depth_c => depth_c
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_i,
      in_i => in_i,
      in_o => in_o,
      data_o => data_s,
      data_i => data_ack_s,
      desc_o => desc_s,
      desc_i => desc_ack_s
      );

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;
    if reset_n_i = '0' then
      r.state <= ST_RESET;
    end if;
  end process;

  transition: process(r, desc_s, data_s, out_i) is
    variable u : std_ulogic_vector(1 downto 0);
  begin
    rin <= r;

    case r.state is
      when ST_RESET =>
        rin.state <= ST_DESC;

      when ST_DESC =>
        if is_valid(chunk_desc_config_c, desc_s) then
          u := user(chunk_desc_config_c, desc_s);
          rin.left <= to_integer(value(chunk_desc_config_c, desc_s)) + 1;
          rin.last <= u(0) = '1';
          rin.user <= u(1) = '1';
          if u(1) = '1' then
            rin.state <= ST_PREFIX;
          else
            rin.state <= ST_HEADER;
          end if;
        end if;

      when ST_PREFIX =>
        if is_ready(link_config_c, out_i) then
          rin.state <= ST_HEADER;
        end if;

      when ST_HEADER =>
        if is_ready(link_config_c, out_i) then
          rin.state <= ST_DATA;
        end if;

      when ST_DATA =>
        if is_valid(chunk_data_config_c, data_s)
          and is_ready(link_config_c, out_i) then
          rin.left <= r.left - 1;
          if r.left = 1 then
            rin.state <= ST_DESC;
          end if;
        end if;
    end case;
  end process;

  mealy: process(r, data_s, out_i) is
  begin
    out_o <= transfer_defaults(link_config_c);
    data_ack_s <= accept(chunk_data_config_c, false);
    desc_ack_s <= accept(chunk_desc_config_c, r.state = ST_DESC);

    case r.state is
      when ST_PREFIX =>
        out_o <= transfer(link_config_c,
                          bytes => (0 => STREAM_MUX_USER_FIRST_C),
                          last => false);

      when ST_HEADER =>
        out_o <= transfer(link_config_c,
                          bytes => (0 => data_header(r.last)),
                          last => false);

      when ST_DATA =>
        out_o <= transfer(link_config_c,
                          bytes => bytes(chunk_data_config_c, data_s),
                          valid => is_valid(chunk_data_config_c, data_s),
                          last => r.left = 1);
        data_ack_s <= accept(chunk_data_config_c,
                             is_ready(link_config_c, out_i));

      when others =>
        null;
    end case;
  end process;

end architecture;
