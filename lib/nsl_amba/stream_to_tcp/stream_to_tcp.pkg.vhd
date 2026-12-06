library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba;

package stream_to_tcp is
  
  component axi4_stream_tcp_gateway is
    generic (
      config_c : nsl_amba.axi4_stream.config_t;
      bind_port_c : natural range 1 to 65535
      );
    port (
      clock_i: in std_ulogic;
      reset_n_i: in std_ulogic;
      
      tx_i : in nsl_amba.axi4_stream.master_t;
      tx_o : out nsl_amba.axi4_stream.slave_t;
      
      rx_o : out nsl_amba.axi4_stream.master_t;
      rx_i : in nsl_amba.axi4_stream.slave_t
      );
  end component;

  -- A frame link over a TCP connection, for simulation: the gateway
  -- listens on bind_port_c and carries frames in both directions with
  -- the chunk framing of nsl_bnoc.chunked_link.framed_chunker. Each chunk
  -- is a two-byte header, [0lnnnnnn nnnnnnnn] with l for last and n the
  -- size minus one, then its bytes. Towards the host, a chunk closes on
  -- last, at max_chunk_c bytes, and when tx idles for a cycle.
  --
  -- From the host, a 0b11xxxxxx byte where a header is expected holds
  -- reset_n_o low until a 0b10xxxxxx byte.
  --
  -- Both directions are flow controlled by the connection: rx waits for
  -- the host, tx is not ready while the host does not read, or while no
  -- host is connected. The socket is polled every poll_cycles_c cycles
  -- while it has nothing to read.
  component axi4_stream_tcp_framed_gateway is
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
  end component;

end package;
