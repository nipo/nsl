library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_simulation, nsl_data;
use nsl_data.bytestream.all;
use nsl_simulation.socket.all;
use nsl_simulation.tcp_socket.all;
use nsl_amba.axi4_stream.all;

entity axi4_stream_tcp_framed_gateway is
  generic (
    config_c : nsl_amba.axi4_stream.config_t;
    bind_port_c : natural range 1 to 65535;
    max_chunk_c : integer range 1 to 16384 := 2048;
    poll_cycles_c : positive := 16
    );
  port (
    clock_i: in std_ulogic;
    reset_n_i: in std_ulogic;

    reset_n_o: out std_ulogic;

    tx_i : in nsl_amba.axi4_stream.master_t;
    tx_o : out nsl_amba.axi4_stream.slave_t;

    rx_o : out nsl_amba.axi4_stream.master_t;
    rx_i : in nsl_amba.axi4_stream.slave_t
    );
begin

  assert config_c.data_width = 1
    report "the gateway carries one byte per beat"
    severity failure;

  assert config_c.has_last
    report "the gateway carries frames, it needs last"
    severity failure;

end entity;

architecture beh of axi4_stream_tcp_framed_gateway is

  impure function open_port(port_no: natural)
    return tcp_socket_t
  is
    variable addr: sockaddr_in_t := ((0,0,0,0), port_no);
    variable ret: tcp_socket_t;
  begin
    create_listener(addr, ret);
    assert ret.listen_fd >= 0
      report "cannot listen on TCP port " & integer'image(port_no)
      severity failure;
    return ret;
  end function;

  shared variable socket: tcp_socket_t := open_port(bind_port_c);

  procedure wait_cycles(signal clock: in std_ulogic; count: positive) is
  begin
    for i in 1 to count
    loop
      wait until rising_edge(clock);
    end loop;
    wait until falling_edge(clock);
  end procedure;

begin

  receiver: process is
    type state_t is (ST_HEADER, ST_SIZE, ST_DATA);
    variable buf: byte_stream := null;
    variable state: state_t := ST_HEADER;
    variable last: boolean;
    variable left: natural;
    variable b: byte;
  begin
    rx_o <= transfer_defaults(config_c);
    reset_n_o <= '1';

    wait until rising_edge(clock_i) and reset_n_i = '1';
    wait until falling_edge(clock_i);

    loop
      recv_nonblock(socket, buf);

      if buf = null then
        wait_cycles(clock_i, poll_cycles_c);
      else
        for i in buf'range
        loop
          b := buf(i);
          case state is
            when ST_HEADER =>
              if b(7 downto 6) = "11" then
                reset_n_o <= '0';
              elsif b(7 downto 6) = "10" then
                reset_n_o <= '1';
              else
                last := b(6) = '1';
                left := to_integer(unsigned(b(5 downto 0))) * 256;
                state := ST_SIZE;
              end if;

            when ST_SIZE =>
              left := left + to_integer(unsigned(b)) + 1;
              state := ST_DATA;

            when ST_DATA =>
              left := left - 1;
              send(config_c, clock_i, rx_i, rx_o,
                   bytes => (0 => b),
                   last => last and left = 0);
              if left = 0 then
                state := ST_HEADER;
              end if;
          end case;
        end loop;
        deallocate(buf);
      end if;
    end loop;
  end process;

  sender: process is
    variable chunk: byte_stream := new byte_string(0 to max_chunk_c + 1);
    variable used: natural;
    variable last: boolean;
    variable header: unsigned(13 downto 0);

    procedure flush is
    begin
      header := to_unsigned(used - 1, 14);
      chunk(0) := "00" & std_ulogic_vector(header(13 downto 8));
      if last then
        chunk(0)(6) := '1';
      end if;
      chunk(1) := std_ulogic_vector(header(7 downto 0));
      send(socket, chunk(0 to used + 1));
      used := 0;
      last := false;
    end procedure;
  begin
    tx_o <= accept(config_c, false);
    used := 0;
    last := false;

    wait until rising_edge(clock_i) and reset_n_i = '1';
    wait until falling_edge(clock_i);

    loop
      tx_o <= accept(config_c, true);
      wait until rising_edge(clock_i);

      if is_valid(config_c, tx_i) then
        chunk(2 + used) := bytes(config_c, tx_i)(0);
        used := used + 1;
        last := is_last(config_c, tx_i);
        if last or used = max_chunk_c then
          wait until falling_edge(clock_i);
          tx_o <= accept(config_c, false);
          flush;
        else
          wait until falling_edge(clock_i);
        end if;
      elsif used /= 0 then
        -- A bubble closes the chunk, so a slow producer is not held back.
        wait until falling_edge(clock_i);
        tx_o <= accept(config_c, false);
        flush;
      else
        wait until falling_edge(clock_i);
      end if;
    end loop;
  end process;

end architecture;
