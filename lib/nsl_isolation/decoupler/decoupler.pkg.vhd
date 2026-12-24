library ieee;
use ieee.std_logic_1164.all;

library nsl_amba;

-- Isolation of a region of the design that may misbehave for a while,
-- typically a partition being dynamically reconfigured.
--
-- One decoupler_sequencer per region drives one decoupler per
-- interface crossing the region boundary, and the region reset. Stream
-- decouplers wait for packet boundaries, so that no packet is cut but
-- on timeout.
package decoupler is

  -- Stream gate, for either direction across the region boundary. It
  -- carries one stream, from in to out: one instance per stream.
  --
  -- With decouple_i, it closes at the next packet boundary: at once
  -- between packets, else on the transfer of the last beat of the
  -- current one. A packet is never cut, the next one never starts.
  -- closed_o tells it is closed. A first beat waiting to be taken when
  -- it closes is withdrawn: no handshake happened, its sender keeps it
  -- for when the gate opens again. Without last in config_c, every
  -- beat is a packet.
  --
  -- force_i cuts at once. Inside a packet, the packet is ended for
  -- the downstream side: a beat it already saw is sent unchanged, then
  -- a beat with last and no data (keep and strobe cleared, id and dest
  -- of the packet), waiting for downstream as long as it takes.
  -- truncated_o pulses for one cycle when a packet is cut.
  --
  -- in_from_region_c tells which side the region is. When in comes
  -- from the static design, the rest of a cut packet is taken from
  -- upstream and dropped, until its last beat, open again or not: the
  -- region never gets the end of a packet. When in comes from the
  -- region, the region is reset after the cut: it has no rest to drop.
  --
  -- While closed, out_o is never valid and in_o is never ready (but
  -- for dropping). Without ready in config_c, upstream cannot be held:
  -- beats sent while closed are lost.
  --
  -- After a reset, it is closed. It opens when both decouple_i and
  -- force_i are low. Both come from decoupler_sequencer, in the clock
  -- domain of the stream.
  component axi4_stream_decoupler is
    generic(
      config_c : nsl_amba.axi4_stream.config_t;
      -- in_i comes from the region, out_o goes to the static design
      in_from_region_c : boolean
      );
    port(
      clock_i : in std_ulogic;
      reset_n_i : in std_ulogic;

      -- Close at the next packet boundary (decoupler_sequencer.decouple_o)
      decouple_i : in std_ulogic;
      -- Close now (decoupler_sequencer.force_o)
      force_i : in std_ulogic;
      -- Closed, nothing in flight (to decoupler_sequencer.closed_i)
      closed_o : out std_ulogic;
      -- A packet was cut: may drop it downstream, as in_error_i of
      -- nsl_amba.axi4_stream.axi4_stream_fifo_clean does
      truncated_o : out std_ulogic;

      in_i : in nsl_amba.axi4_stream.master_t;
      in_o : out nsl_amba.axi4_stream.slave_t;

      out_o : out nsl_amba.axi4_stream.master_t;
      out_i : in nsl_amba.axi4_stream.slave_t
      );
  end component;

  -- Gate for plain signals leaving the region, such as an interrupt,
  -- a status or a result.
  --
  -- While decouple_i is '1', value_o is rest_c, whatever the region
  -- drives. Otherwise, value_o is value_i. rest_c sets the width and
  -- the value of each bit while decoupled: give the inactive level of
  -- every signal, '1' for an active-low one. For a std_ulogic, map
  -- value_i(0) and value_o(0).
  --
  -- This is purely combinational, with decouple_i from a register in
  -- the clock domain of the signals (decoupler_sequencer.decoupled_o). If
  -- value_o goes to edge detection or to another clock domain, register
  -- it there.
  --
  -- Signals entering the region need no gate: the region is in reset
  -- while decoupled.
  component signal_decoupler is
    generic(
      rest_c : std_ulogic_vector
      );
    port(
      decouple_i : in std_ulogic;

      value_i : in std_ulogic_vector(rest_c'length - 1 downto 0);
      value_o : out std_ulogic_vector(rest_c'length - 1 downto 0)
      );
  end component;

  -- Orders decoupling and reset of a region.
  --
  -- When decouple_i is asserted, in this order:
  --
  -- 1. With ack_count_c > 0, shutdown_o asks the region to finish its
  --    work, interfaces still open: start no new packet, complete what
  --    was started, answers included. Waits for every bit of ack_i.
  -- 2. decouple_o asks the stream decouplers to close at their packet
  --    boundaries. Waits for every bit of closed_i (their closed_o).
  -- 3. decoupled_o is asserted and the region is put in reset.
  --
  -- If steps 1 and 2 take more than timeout_cycles_c cycles together,
  -- force_o cuts the streams at once, for one cycle while the region
  -- still runs, then step 3 follows. With timeout_cycles_c = 0, cut
  -- is immediate. ack_i comes from the region: a broken one ends in
  -- the timeout.
  --
  -- Region stays in reset as long as decouple_i is asserted, and for
  -- cycle_count_c cycles at least, so that a single-cycle pulse on
  -- decouple_i resets the region. Then reset is released, and
  -- decoupled_o, decouple_o and shutdown_o are deasserted
  -- cycle_count_c cycles later. Region should be ready to operate by
  -- then. Asserting decouple_i in the meantime puts the region back in
  -- reset.
  --
  -- A reset through reset_n_i decouples and resets the region
  -- asynchronously, then goes through the same release sequence.
  --
  -- All outputs are registers. Inputs are synchronous to clock_i.
  -- signal_decoupler gates follow decoupled_o, stream decouplers
  -- decouple_o and force_o.
  component decoupler_sequencer is
    generic(
      cycle_count_c : positive := 4;
      -- Cycles to wait for steps 1 and 2, 0 to cut at once
      timeout_cycles_c : natural := 2**16;
      -- Stream decouplers of the region
      closed_count_c : natural := 0;
      -- Acknowledges of the region, 0 to skip step 1
      ack_count_c : natural := 0
      );
    port(
      clock_i : in std_ulogic;
      reset_n_i : in std_ulogic;

      -- Request
      decouple_i : in std_ulogic;
      -- Region is isolated and in reset. Drives signal_decoupler gates,
      -- may also be used as a status.
      decoupled_o : out std_ulogic;
      -- Reset for the region, asynchronous assertion, synchronous
      -- release
      region_reset_n_o : out std_ulogic;

      -- To the region: finish your work
      shutdown_o : out std_ulogic;
      -- From the region: work finished, while shutdown_o is asserted
      ack_i : in std_ulogic_vector(ack_count_c-1 downto 0) := (others => '1');

      -- To stream decouplers
      decouple_o : out std_ulogic;
      force_o : out std_ulogic;
      closed_i : in std_ulogic_vector(closed_count_c-1 downto 0) := (others => '1')
      );
  end component;

end package decoupler;
