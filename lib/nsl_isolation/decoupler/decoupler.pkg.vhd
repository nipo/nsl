library ieee;
use ieee.std_logic_1164.all;

library nsl_amba;

-- Isolation of a region of the design that may misbehave for a while,
-- typically a partition being dynamically reconfigured.
--
-- One decoupler_sequencer per region drives one decoupler per
-- interface crossing the region boundary, and the region reset.
-- Decouplers close at the boundaries of what crosses them (packets for
-- streams, transactions for AXI4-MM), so that nothing is ever cut. There is no timeout: whoever
-- asks for decoupling decides how long to wait, and withdraws the
-- request to give up.
package decoupler is

  -- What a closed stream gate does with what comes from upstream. No
  -- default: it depends on what surrounds the region.
  type stream_policy_t is (
    -- Upstream waits: in_o is not ready. Nothing is lost at the gate.
    -- For a sender that can wait.
    STREAM_HOLD,
    -- Upstream packets are taken and discarded, whole. For a sender
    -- that cannot wait, a receiver that tolerates missing packets.
    STREAM_DROP
    );

  -- What a closed AXI4-MM gate does with new requests.
  type mm_policy_t is (
    -- Requests wait: ready is low. For a master in the region, which is
    -- reset next.
    MM_HOLD,
    -- Requests are answered at once with SLVERR (read data zero), so
    -- that a master outside the region never waits on it. A CPU then
    -- gets a bus error.
    MM_ERROR
    );

  -- Stream gate, for either direction across the region boundary. It
  -- carries one stream, from in to out: one instance per stream.
  --
  -- With decouple_i, it closes at the next packet boundary: at once
  -- between packets, else on the transfer of the last beat of the
  -- current one. A packet is never cut, the next one never starts.
  -- closed_o tells it is closed. Without last in config_c, every beat
  -- is a packet.
  --
  -- to_region_c tells out_o goes to the region. Then, a first beat shown
  -- and not taken yet when closing is withdrawn: the region is reset
  -- next, and may refuse new packets once asked to shut down. If the
  -- request is then cancelled, the region saw that beat withdrawn
  -- without handshake: region modules should act on handshakes only.
  -- Toward the static side, a beat shown is kept until taken, as AXI
  -- wants: its packet passes, then the gate closes.
  --
  -- While closed, out_o is never valid, and upstream is handled as
  -- policy_c says. With STREAM_DROP, the gate opens again between
  -- upstream packets only: it drops the rest of a packet it started
  -- dropping, even after decoupler_sequencer reports coupled. Without ready in config_c, upstream cannot be held: beats
  -- sent while closed are lost either way.
  --
  -- upstream_reset_n_i, when in_i comes from the region, is the region
  -- reset: a region in reset starts again between packets, the gate
  -- forgets a packet it was dropping.
  --
  -- After a reset, it is closed. It opens when decouple_i is low.
  -- decouple_i comes from decoupler_sequencer, in the clock domain of
  -- the stream: decouple_in_o for a stream into the region,
  -- decouple_out_o for a stream out of it.
  component axi4_stream_decoupler is
    generic(
      config_c : nsl_amba.axi4_stream.config_t;
      policy_c : stream_policy_t;
      -- out_o goes to the region
      to_region_c : boolean
      );
    port(
      clock_i : in std_ulogic;
      reset_n_i : in std_ulogic;
      -- Reset of the upstream side, when it is the region
      upstream_reset_n_i : in std_ulogic := '1';

      -- Close at the next packet boundary
      decouple_i : in std_ulogic;
      -- Closed (to decoupler_sequencer.closed_in_i or closed_out_i)
      closed_o : out std_ulogic;

      in_i : in nsl_amba.axi4_stream.master_t;
      in_o : out nsl_amba.axi4_stream.slave_t;

      out_o : out nsl_amba.axi4_stream.master_t;
      out_i : in nsl_amba.axi4_stream.slave_t
      );
  end component;

  -- AXI4-MM gate, for either direction across the region boundary: a
  -- master outside and a slave in the region, or a master
  -- in the region and a slave outside. One instance per port; AXI4 or
  -- AXI4-Lite as config_c says.
  --
  -- With decouple_i, it takes no new transaction, and waits for those
  -- started to finish: writes up to their response, reads up to their
  -- last data. Write data sent ahead of its address gets its address
  -- through. Then it is closed: closed_o.
  --
  -- A request shown and not taken yet when draining starts is kept until
  -- taken, as AXI wants. So a slave in the region must go on serving
  -- requests after it acknowledged a shutdown.

  --
  -- While closed, nothing reaches the slave side, and requests from the
  -- master side are handled as policy_c says. A request withdrawn
  -- before closed cancels: nothing was cut.
  --
  -- max_outstanding_c bounds writes and reads in flight through the
  -- gate: further requests wait.
  --
  -- After a reset, it is closed. decouple_i comes from
  -- decoupler_sequencer: decouple_in_o when the slave is in the region
  -- (requests go in), decouple_out_o when the master is.
  component axi4_mm_decoupler is
    generic(
      config_c : nsl_amba.axi4_mm.config_t;
      policy_c : mm_policy_t;
      max_outstanding_c : positive := 16
      );
    port(
      clock_i : in std_ulogic;
      reset_n_i : in std_ulogic;

      decouple_i : in std_ulogic;
      closed_o : out std_ulogic;

      -- Master side
      in_i : in nsl_amba.axi4_mm.master_t;
      in_o : out nsl_amba.axi4_mm.slave_t;

      -- Slave side
      out_o : out nsl_amba.axi4_mm.master_t;
      out_i : in nsl_amba.axi4_mm.slave_t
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
  --    work, interfaces still open: start nothing new, complete what
  --    was started, answers included. Waits for every bit of ack_i.
  -- 2. decouple_in_o closes the decouplers of interfaces going into
  --    the region, at their boundaries. Waits for every bit of
  --    closed_in_i.
  -- 3. decouple_out_o closes the decouplers of interfaces coming out of
  --    the region. Until then, the region could finish sending what
  --    came in: a pipeline is not stuck behind a closed output while
  --    an input waits for the end of a packet. Waits for every bit of
  --    closed_out_i.
  -- 4. decoupled_o is asserted and the region is put in reset.
  --
  -- There is no timeout. Withdrawing decouple_i before step 4 cancels:
  -- decouplers open again, shutdown_o is deasserted, and the region,
  -- never reset, goes on. Whoever asks waits on decoupled_o as long as
  -- it likes, then withdraws if it gives up.
  --
  -- Region stays in reset as long as decouple_i is asserted, and for
  -- cycle_count_c cycles at least. Then reset is released, and
  -- shutdown_o and both decouple outputs are deasserted cycle_count_c
  -- cycles later, decoupled_o one cycle after them, once decouplers
  -- are open. Region should be ready to operate by then. Asserting decouple_i in the meantime puts the region back in
  -- reset.
  --
  -- A reset through reset_n_i decouples and resets the region
  -- asynchronously, then goes through the same release sequence.
  --
  -- All outputs are registers. Inputs are synchronous to clock_i.
  -- signal_decoupler gates follow decoupled_o.
  component decoupler_sequencer is
    generic(
      cycle_count_c : positive := 4;
      -- Decouplers of interfaces into the region (step 2)
      in_count_c : natural := 0;
      -- Decouplers of interfaces out of the region (step 3)
      out_count_c : natural := 0;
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

      -- To the region: finish your work. May be withdrawn (cancel).
      shutdown_o : out std_ulogic;
      -- From the region: work finished, while shutdown_o is asserted
      ack_i : in std_ulogic_vector(ack_count_c-1 downto 0) := (others => '1');

      -- To decouplers of interfaces into the region, and back
      decouple_in_o : out std_ulogic;
      closed_in_i : in std_ulogic_vector(in_count_c-1 downto 0) := (others => '1');

      -- To decouplers of interfaces out of the region, and back
      decouple_out_o : out std_ulogic;
      closed_out_i : in std_ulogic_vector(out_count_c-1 downto 0) := (others => '1')
      );
  end component;

end package decoupler;
