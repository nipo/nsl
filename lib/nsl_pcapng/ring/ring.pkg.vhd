library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_pcapng;

-- pcapng ring writer: turns a record fragment stream (see
-- nsl_pcapng.pcapng) into pcapng Enhanced Packet Blocks stored in
-- per-track rings in memory, through an AXI4 master.
package ring is

  -- Register map, byte offsets of 32-bit registers on the APB slave.
  -- Counters are 32-bit, wrapping.  Every register, counter and track
  -- state is cleared when enable is set (see ring_reg_control_c),
  -- except configuration registers and the interrupt mask.

  -- Global registers

  -- bit 0: enable (RW).  Setting it starts a capture session: track
  -- states, pointers, counters and cut states are reset.  It must
  -- only be set while status.idle is set.  Clearing it stops
  -- accepting fragments once the fragment in progress, if any, is
  -- handled.
  constant ring_reg_control_c : natural := 16#000#;
  -- bit 0: idle (RO), writer disabled, no fragment in progress, every
  -- write completed.
  -- bit 1: bus error (W1C), a write response was not OKAY.
  constant ring_reg_status_c : natural := 16#004#;
  -- Bit t: track t committed pointer was updated (W1C).
  constant ring_reg_irq_pending_c : natural := 16#008#;
  -- Bit t: track t pending bit raises irq_o (RW).
  constant ring_reg_irq_mask_c : natural := 16#00c#;
  -- Stray fragments (RO): unknown track, frame shorter than the
  -- prefix, continuation or abort with no open record, malformed
  -- fragments (payload length differing from the prefix length).
  constant ring_reg_stray_count_c : natural := 16#010#;
  -- RO: bits 7..0 track count, bits 15..8 alignment_l2_c, bits 19..16
  -- AXI data bus width log2 in bytes.
  constant ring_reg_info_c : natural := 16#014#;

  -- Per-track registers, at ring_reg_track_base_c + t *
  -- ring_reg_track_stride_c + offset.
  constant ring_reg_track_base_c : natural := 16#100#;
  constant ring_reg_track_stride_c : natural := 16#040#;

  -- Ring base address, low and high words (RW).  Low alignment_l2_c
  -- bits are ignored, bits above the AXI address width are ignored.
  -- Writes are ignored while enabled.
  constant ring_reg_base_low_c : natural := 16#00#;
  constant ring_reg_base_high_c : natural := 16#04#;
  -- Ring size, log2 of bytes (RW).  Clamped to alignment_l2_c ..
  -- min(31, AXI address width).  Writes are ignored while enabled.
  constant ring_reg_size_l2_c : natural := 16#08#;
  -- bit 0: full policy (RW), 0: stall, 1: drop.
  constant ring_reg_policy_c : natural := 16#0c#;
  -- Committed pointer (RO): ring offset, modulo twice the ring size,
  -- of the end of the last block whose writes all completed.
  constant ring_reg_committed_c : natural := 16#10#;
  -- Release pointer (RW): ring offset, modulo twice the ring size, of
  -- the end of the area software consumed.  Low 2 bits are ignored.
  constant ring_reg_release_c : natural := 16#14#;
  -- Write bit 0 to 1: cut request.  Read: bit 0 cut requested and not
  -- done yet, bit 1 cut done (cleared by a new request).
  constant ring_reg_cut_c : natural := 16#18#;
  -- Cut pointer (RO): committed pointer latched by the last cut.
  constant ring_reg_cut_pointer_c : natural := 16#1c#;
  -- RO: bit 0 a record is open on this track, bit 1 the open record is
  -- being dropped.
  constant ring_reg_track_status_c : natural := 16#20#;
  -- Committed Enhanced Packet Blocks (RO).
  constant ring_reg_record_count_c : natural := 16#24#;
  -- Records aborted (RO): abort fragments, first fragments while a
  -- record is open, malformed fragments of a record being written.
  constant ring_reg_abort_count_c : natural := 16#28#;
  -- Records dropped by the writer because the ring was full under the
  -- drop policy (RO).
  constant ring_reg_drop_count_c : natural := 16#2c#;

  constant ring_policy_stall_c : natural := 0;
  constant ring_policy_drop_c : natural := 1;

  -- Writes one pcapng Enhanced Packet Block per record of the fragment
  -- stream at the write pointer of the record's track ring, using
  -- interface id = track.
  --
  -- Fragment stream (in_i/in_o): one frame per fragment, as defined in
  -- nsl_pcapng.pcapng.  in_config_c needs last, a data width that
  -- divides the prefix length and is at most the AXI data width, and
  -- keep if wider than one byte.  Bytes of a beat are packed from lane
  -- 0, keep tells how many there are.  Fragments of different tracks
  -- may interleave at frame granularity.  in_o.ready only depends on
  -- internal state.
  --
  -- A fragment whose payload length differs from its prefix length is
  -- malformed: it is discarded, and the record it belongs to is
  -- aborted (counted as an abort if it was being written, and as a
  -- stray fragment in any case).  A malformed last fragment does not
  -- end its record.
  --
  -- Memory (axi_o/axi_i): AXI4 write master, AXI data width of 32 bits
  -- or more, single ID, INCR bursts of up to 16 beats not crossing 4
  -- kB boundaries.  Read channels are idle.
  --
  -- Configuration and status (apb_i/apb_o): 32-bit APB, at least 12
  -- address bits, register map above.
  --
  -- irq_o: OR of interrupt pending bits under the mask.
  --
  -- A block becomes visible to software when the committed pointer
  -- passes its end, which happens once every write of the block has
  -- received its response.  Blocks are committed in the order they end
  -- in.  Software consumes blocks and moves the release pointer; the
  -- writer never writes past release pointer + ring size.
  --
  -- alignment_l2_c is the log2 of the cut alignment.  Ring bases must
  -- be aligned to it, ring sizes are a multiple of it.  It must be at
  -- least the AXI data width in bytes.
  --
  -- pen_c is the Private Enterprise Number put in padding Custom
  -- Blocks.
  component ring_writer is
    generic(
      in_config_c : nsl_amba.axi4_stream.config_t;
      axi_config_c : nsl_amba.axi4_mm.config_t;
      apb_config_c : nsl_amba.apb.config_t;
      track_count_c : positive;
      alignment_l2_c : natural := 12;
      pen_c : natural := nsl_pcapng.pcapng.pcapng_pen_default_c
      );
    port(
      clock_i : in std_ulogic;
      reset_n_i : in std_ulogic;

      in_i : in nsl_amba.axi4_stream.master_t;
      in_o : out nsl_amba.axi4_stream.slave_t;

      axi_o : out nsl_amba.axi4_mm.master_t;
      axi_i : in nsl_amba.axi4_mm.slave_t;

      apb_i : in nsl_amba.apb.master_t;
      apb_o : out nsl_amba.apb.slave_t;

      irq_o : out std_ulogic
      );
  end component;

end package;
