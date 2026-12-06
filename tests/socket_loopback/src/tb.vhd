library ieee;
use ieee.std_logic_1164.all;


library nsl_data, nsl_simulation;
use nsl_data.bytestream.all;
use nsl_simulation.socket.all;

entity tb is
end entity;

architecture beh of tb is

  constant localhost: ipv4_t := (127, 0, 0, 1);
  signal udp_done, tcp_done: boolean := false;

begin

  udp: process
    variable s: nsl_simulation.udp_socket.udp_socket_t;
    variable remote: sockaddr_in_t;
    variable d: byte_stream;
  begin
    nsl_simulation.udp_socket.create((localhost, 47101), s);
    assert s >= 0
      report "UDP socket creation failed"
      severity failure;
    nsl_simulation.udp_socket.sendto(s, (localhost, 47101), from_hex("deadbeef"));
    nsl_simulation.udp_socket.recv(s, remote, d);
    assert d.all = from_hex("deadbeef")
      report "UDP payload mismatch"
      severity failure;
    assert remote = (localhost, 47101)
      report "UDP remote address mismatch"
      severity failure;
    deallocate(d);
    udp_done <= true;
    wait;
  end process;

  tcp: process
    variable server, client: nsl_simulation.tcp_socket.tcp_socket_t;
    variable connected: boolean;
    variable d: byte_stream;
    variable chunk: byte_stream := new byte_string(0 to 2047);
    variable sent, offered, received: natural;
  begin
    nsl_simulation.tcp_socket.create_listener((localhost, 47102), server);
    assert server.listen_fd >= 0
      report "TCP listener creation failed"
      severity failure;
    nsl_simulation.tcp_socket.create_connect((localhost, 47102), client);
    assert client.sock_fd >= 0
      report "TCP connection failed"
      severity failure;

    loop
      nsl_simulation.tcp_socket.is_connected(server, connected);
      exit when connected;
      wait for 10 ns;
    end loop;

    nsl_simulation.tcp_socket.send(client, from_hex("0123456789"));
    nsl_simulation.tcp_socket.recv(server, d);
    assert d.all = from_hex("0123456789")
      report "TCP client to server payload mismatch"
      severity failure;
    deallocate(d);

    nsl_simulation.tcp_socket.send(server, from_hex("cafe"));
    nsl_simulation.tcp_socket.recv(client, d);
    assert d.all = from_hex("cafe")
      report "TCP server to client payload mismatch"
      severity failure;
    deallocate(d);

    -- A peer that does not read fills the connection: a send then takes
    -- less than offered, and nothing is lost once the peer reads again.
    for i in chunk'range
    loop
      chunk(i) := to_byte(i mod 251);
    end loop;
    offered := 0;
    loop
      nsl_simulation.tcp_socket.send_nonblock(client, chunk.all, sent);
      offered := offered + sent;
      exit when sent < chunk'length;
    end loop;
    assert offered < 64 * 2**20
      report "TCP connection never filled"
      severity failure;

    received := 0;
    while received < offered
    loop
      nsl_simulation.tcp_socket.recv(server, d);
      for i in d'range
      loop
        assert d(i) = to_byte(((received + i - d'low) mod chunk'length) mod 251)
          report "TCP payload corrupted under backpressure"
          severity failure;
      end loop;
      received := received + d'length;
      deallocate(d);
    end loop;
    assert received = offered
      report "TCP payload length mismatch under backpressure"
      severity failure;

    tcp_done <= true;
    wait;
  end process;

  watchdog: process
  begin
    wait until udp_done and tcp_done for 1 ms;
    assert udp_done and tcp_done
      report "Loopback timed out"
      severity failure;
    nsl_simulation.control.terminate(0);
    wait;
  end process;

end architecture;
