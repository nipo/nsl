library ieee;
use ieee.std_logic_1164.all;

library nsl_amba;

-- Isolation of a region of the design that may misbehave for a while,
-- typically a partition being dynamically reconfigured.
--
-- One decoupler_sequencer per region drives one decoupler per
-- interface crossing the region boundary, and the region reset.
package decoupler is

  -- Stream gate, for either direction across the region boundary.
  --
  -- While decouple_i is '1', out_o is never valid and in_o is never
  -- ready: whatever one side drives, no beat is transferred on the
  -- other.  Otherwise, both sides are connected. Payload is always
  -- passed through.
  --
  -- This is purely combinational: no latency and no storage.
  -- decouple_i must come from a register in the clock domain of the
  -- stream, such as decoupler_sequencer.decoupled_o.
  --
  -- Cut is immediate. If it happens while a beat is stalled, valid is
  -- withdrawn without handshake. If it happens inside a packet, the
  -- packet is truncated on the output side, and its remainder passes
  -- once coupled again. User should stop traffic beforehand if this
  -- matters.
  --
  -- If config_c has no ready, upstream cannot be held: beats sent
  -- while decoupled are lost.
  component axi4_stream_decoupler is
    generic(
      config_c : nsl_amba.axi4_stream.config_t
      );
    port(
      decouple_i : in std_ulogic;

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
  -- This is purely combinational, like axi4_stream_decoupler, with
  -- decouple_i from a register in the clock domain of the signals. If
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
  -- When decouple_i is asserted, on next clock edge, decoupled_o is
  -- asserted and region is put in reset.
  --
  -- Region stays in reset as long as decouple_i is asserted, and for
  -- cycle_count_c cycles at least, so that a single-cycle pulse on
  -- decouple_i resets the region. Then reset is released, and
  -- decoupled_o is deasserted cycle_count_c cycles later. Region
  -- should be ready to operate by then. Asserting decouple_i in the
  -- meantime puts the region back in reset.
  --
  -- A reset through reset_n_i decouples and resets the region
  -- asynchronously, then goes through the same release sequence.
  --
  -- Both outputs are registers.  decouple_i is synchronous to clock_i.
  component decoupler_sequencer is
    generic(
      cycle_count_c : positive := 4
      );
    port(
      clock_i : in std_ulogic;
      reset_n_i : in std_ulogic;

      -- Request
      decouple_i : in std_ulogic;
      -- Region is isolated. Drives decouple_i of decouplers, may also
      -- be used as a status.
      decoupled_o : out std_ulogic;
      -- Reset for the region, asynchronous assertion, synchronous
      -- release
      region_reset_n_o : out std_ulogic
      );
  end component;

end package decoupler;
