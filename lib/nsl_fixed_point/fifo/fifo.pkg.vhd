library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_fixed_point;

-- FIFOs of fixed point values.
package fifo is

  -- Single or dual-clock FIFO of a fixed point sample stream.
  --
  -- Beats are stored as their samples, lanes times width of the format
  -- bits, rather than as their byte containers, along with TID, TDEST,
  -- TUSER and TLAST when the stream has them. Output beats are
  -- serialized again following config_c.
  --
  -- Storage is nsl_memory.fifo.fifo_auto, picked for the target: its
  -- capacity, latency and counter semantics apply. in_free_o and
  -- out_available_o are only meaningful with counters_c, which then
  -- needs depth_c above 2.
  --
  -- With two clocks, clock_i(0) is the input clock and clock_i(1) the
  -- output clock.
  component q_stream_fifo is
    generic(
      config_c : nsl_fixed_point.stream.q_stream_config_t;
      depth_c : positive;
      clock_count_c : integer range 1 to 2 := 1;
      counters_c : boolean := false
      );
    port(
      clock_i : in std_ulogic_vector(0 to clock_count_c-1);
      reset_n_i : in std_ulogic;

      in_i : in nsl_fixed_point.stream.master_t;
      in_o : out nsl_fixed_point.stream.slave_t;
      in_free_o : out integer range 0 to depth_c;

      out_o : out nsl_fixed_point.stream.master_t;
      out_i : in nsl_fixed_point.stream.slave_t;
      out_available_o : out integer range 0 to depth_c + 1
      );
  end component;

end package fifo;
