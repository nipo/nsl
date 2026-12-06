library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_data, nsl_simulation;
use nsl_amba.axi4_stream.all;
use nsl_data.bytestream.all;
use nsl_simulation.socket.all;

-- The gateway with its rx looped to its tx through a small FIFO, and a TCP
-- client in the same simulation. The client resets the link, sends frames
-- of every size class, cut into chunks of its own choosing, and checks
-- that they come back whole, rechunked by the gateway. It sends several
-- frames before reading any back, so the connection fills and the loop
-- stalls on both sides.
entity tb is
end entity;

architecture beh of tb is

  constant port_c : natural := 47201;
  constant cfg_c : config_t := config(1, last => true);
  constant max_chunk_c : natural := 64;

  -- Frame sizes, and the chunk size the client cuts each one with.
  type nat_vector is array(natural range <>) of natural;
  constant sizes_c : nat_vector := (1, 2, 63, 64, 65, 128, 1000, 5000, 3,
                                    20000, 1, 777);
  constant cuts_c : nat_vector := (1, 1, 7, 64, 64, 100, 999, 2048, 1,
                                   16384, 1, 5);

  signal clock_s : std_ulogic := '0';
  signal reset_n_s : std_ulogic := '0';
  signal done_s : boolean := false;
  signal loop_s, back_s : bus_t;

  function pattern(frame, index : natural) return byte is
  begin
    return to_byte((frame * 37 + index * 11 + index / 256) mod 256);
  end function;

begin

  clock_s <= not clock_s after 5 ns when not done_s;
  reset_n_s <= '1' after 100 ns;

  gateway: nsl_amba.stream_to_tcp.axi4_stream_tcp_framed_gateway
    generic map(
      config_c => cfg_c,
      bind_port_c => port_c,
      max_chunk_c => max_chunk_c
      )
    port map(
      clock_i => clock_s,
      reset_n_i => reset_n_s,
      reset_n_o => open,
      tx_i => back_s.m,
      tx_o => back_s.s,
      rx_o => loop_s.m,
      rx_i => loop_s.s
      );

  fifo: nsl_amba.stream_fifo.axi4_stream_fifo
    generic map(
      config_c => cfg_c,
      depth_c => 16,
      clock_count_c => 1
      )
    port map(
      clock_i(0) => clock_s,
      reset_n_i => reset_n_s,
      in_i => loop_s.m,
      in_o => loop_s.s,
      out_o => back_s.m,
      out_i => back_s.s
      );

  client: process
    variable sock : nsl_simulation.tcp_socket.tcp_socket_t;
    variable out_buf : byte_stream;
    variable in_buf, got : byte_stream := null;
    variable in_pos : natural := 0;
    variable frame_no : natural := 0;
    variable spray : byte_string(0 to 99);
    variable hdr : unsigned(13 downto 0);

    procedure send_frame(frame : natural) is
      variable size : natural := sizes_c(frame);
      variable cut : natural := cuts_c(frame);
      variable off, take, w : natural := 0;
      variable chunk : byte_stream;
    begin
      while off < size
      loop
        take := size - off;
        if take > cut then
          take := cut;
        end if;
        chunk := new byte_string(0 to take + 1);
        hdr := to_unsigned(take - 1, 14);
        chunk(0) := "00" & std_ulogic_vector(hdr(13 downto 8));
        if off + take = size then
          chunk(0)(6) := '1';
        end if;
        chunk(1) := std_ulogic_vector(hdr(7 downto 0));
        for i in 0 to take - 1
        loop
          chunk(2 + i) := pattern(frame, off + i);
        end loop;
        nsl_simulation.tcp_socket.send(sock, chunk.all);
        deallocate(chunk);
        off := off + take;
      end loop;
    end procedure;

    procedure next_byte(b : out byte) is
    begin
      while in_buf = null or in_pos > in_buf'high
      loop
        deallocate(in_buf);
        nsl_simulation.tcp_socket.recv(sock, in_buf);
        in_pos := 0;
      end loop;
      b := in_buf(in_pos);
      in_pos := in_pos + 1;
    end procedure;

    procedure check_frame(frame : natural) is
      variable got_size, size : natural := 0;
      variable b0, b1, b : byte;
      variable last : boolean := false;
    begin
      while not last
      loop
        next_byte(b0);
        assert b0(7) = '0'
          report "control byte from the gateway"
          severity failure;
        next_byte(b1);
        last := b0(6) = '1';
        size := to_integer(unsigned(b0(5 downto 0))) * 256
                + to_integer(unsigned(b1)) + 1;
        assert size <= max_chunk_c
          report "chunk over max_chunk_c"
          severity failure;
        for i in 0 to size - 1
        loop
          next_byte(b);
          assert b = pattern(frame, got_size)
            report "frame " & integer'image(frame) & " byte "
              & integer'image(got_size) & " corrupted"
            severity failure;
          got_size := got_size + 1;
        end loop;
      end loop;
      assert got_size = sizes_c(frame)
        report "frame " & integer'image(frame) & " came back with "
          & integer'image(got_size) & " bytes"
        severity failure;
    end procedure;

  begin
    wait until reset_n_s = '1';
    nsl_simulation.tcp_socket.create_connect((((127, 0, 0, 1)), port_c), sock);
    assert sock.sock_fd >= 0
      report "cannot connect to the gateway"
      severity failure;

    -- A reset with a half chunk before it: the gateway resynchronizes on
    -- the markers, as a host opening a session does.
    spray := (others => x"c0");
    nsl_simulation.tcp_socket.send(sock, spray & x"80");

    -- Two frames in flight before reading, the rest one ahead.
    send_frame(0);
    send_frame(1);
    for f in sizes_c'range
    loop
      if f + 2 <= sizes_c'high then
        send_frame(f + 2);
      end if;
      check_frame(f);
    end loop;

    done_s <= true;
    report "framed gateway testbench PASSED";
    nsl_simulation.control.terminate(0);
    wait;
  end process;

  watchdog: process
  begin
    wait until done_s for 10 ms;
    assert done_s
      report "framed gateway testbench timed out"
      severity failure;
    wait;
  end process;

end architecture;
