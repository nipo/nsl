========================
 pcapng capture storage
========================

This library stores record streams in memory as pcapng
(draft-ietf-opsawg-pcapng) blocks, ready to be written to files by
software.

* :vhdl:package:`nsl_pcapng.pcapng` holds block constants and the
  record fragment stream format,

* :vhdl:component:`ring_writer <nsl_pcapng.ring.ring_writer>` turns a
  record fragment stream into Enhanced Packet Blocks in per-track rings
  in memory, through an AXI4 master, configured over APB.

Software owns the container: section header, interface descriptions
(one per track, ``if_tsresol`` = 9, timescale offset in
``if_tsoffset``), indexes and file rotation.  The hardware only writes
blocks and tells how far they are valid.

Record fragment stream
======================

One AXI4-Stream frame per fragment, a 24-byte prefix in network byte
order, then the fragment payload:

====== =========================================================
Offset Field
====== =========================================================
0..1   track
2      flags: bit 7 first, bit 6 last, bit 5 abort, others zero
3      reserved, zero
4..7   drop count, meaningful on first fragments
8..11  timestamp seconds, meaningful on first fragments
12..15 timestamp nanoseconds, meaningful on first fragments
16..17 fragment payload length, bytes
18..23 reserved, zero
====== =========================================================

A record is the sequence of fragments of a track from a first fragment
to a last fragment, both flags are set on a single-fragment record.
Fragments of a track come in order, fragments of different tracks
interleave at frame granularity.  An abort fragment carries no payload
and discards the record open on its track.

Drop count is the number of records lost on the track since the
previous delivered record, aborted records included.

Ring writer
===========

Interfaces
----------

* ``in_i``/``in_o``: fragment stream.  Its configuration needs
  ``last``, ``keep`` when wider than a byte, and a width that divides 24
  and is at most the AXI data width.  Beat bytes are packed from lane
  0.  ``in_o.ready`` only depends on internal state.

* ``axi_o``/``axi_i``: AXI4 write master, 32-bit data or wider.  One ID,
  INCR bursts of full-width beats, up to 16 beats (fewer if the
  configured length field is smaller), never crossing a 4 kB boundary
  or the ring end.  Address and data channels are presented together,
  neither waits for the other.  Read channels are idle.

* ``apb_i``/``apb_o``: 32-bit APB slave, 12 address bits, register map
  below.  Accesses complete without wait states.

* ``irq_o``: set while a pending bit is set under the mask.

Generics are the track count (up to 32), the cut alignment as a log2
(``alignment_l2_c``, default 4 kB, at least 32 bytes and the AXI data
width), and the Private Enterprise Number of padding blocks (default
18092).

Block layout
------------

Every record becomes one Enhanced Packet Block, little-endian:

====== ==================================================
Offset Field
====== ==================================================
0      block type, 0x00000006
4      block total length
8      interface id = track
12     timestamp, nanoseconds, high 32 bits
16     timestamp, nanoseconds, low 32 bits
20     captured length
24     original length = captured length
28     payload, zero-padded to a 4-byte multiple
...    epb_dropcount option (code 4, length 8, 64-bit value),
       then opt_endofopt, only if the drop count is not zero
end-4  block total length
====== ==================================================

The timestamp is seconds × 10⁹ + nanoseconds.  The reported drop count
is the fragment stream drop count plus the records the writer dropped
on the track since the previous block.  Overhead is 32 bytes per
record, 48 with a drop count.

Padding blocks are Custom Blocks of type 0x40000BAD (not to be copied):
type, total length, PEN, subtype 0 (padding), zeros, total length.

Operation
---------

Each track has a ring of 2\ :sup:`size_l2` bytes at a base address
aligned to the cut alignment.  Pointers are byte offsets in the ring,
modulo twice the ring size, so that a full ring and an empty one are
distinguishable:

* write pointer (internal): where the next byte of the open record goes,
* record start (internal): where the open block begins,
* committed pointer: end of the last block whose writes all completed,
* release pointer: written by software, end of the area it consumed.

On a first fragment, the writer leaves 28 bytes for the header and
writes payload from there.  On the last fragment, it appends padding,
options and the trailer, then back-fills the header.  The committed
pointer moves to the block end once the write responses of every write
of the block, and of every block before, are received: the writer
uses a single AXI ID, responses come in order.  Software never sees a
partial block below the committed pointer.  Blocks are committed in
the order they end in, and may wrap around the ring end.

Fragment handling:

* an abort fragment, or a first fragment while a record is open, aborts
  the open record: the write pointer is rewound to its start, nothing
  was committed;

* a continuation fragment with no record open, an abort with no record
  open, an unknown track or a frame shorter than the prefix is stray:
  it is discarded and counted;

* a fragment whose payload length differs from its prefix length is
  malformed: it is discarded, counted as stray, and aborts the record it
  belongs to (counted as an abort if the record was being written).  A
  malformed last fragment does not end its record.

The writer never writes past release pointer + ring size.  When a
record does not fit, the track policy applies:

* stall (default): the fragment input is backpressured until software
  moves the release pointer.  This stalls every track of the writer.  A
  record larger than the ring stalls forever.  The check is
  conservative by less than one input beat;

* drop: the record is dropped (write pointer rewound to its start), its
  remaining fragments are discarded, and it is counted in the next
  block's drop count if its last fragment arrives, as the fragment
  stream counted it delivered.

A record left open stalls nothing but its cut, and is visible in the
track status register.

Cut alignment
-------------

Software sets the cut request of a track.  Once the track has no open
record, the writer appends a padding block up to the next alignment
boundary, a boundary further if the gap is below 20 bytes, nothing if
already aligned.  When the padding is committed, the cut pointer is
latched, the cut done bit is set and the request is cleared.  Software
can then write the aligned chunk below the cut pointer with direct I/O.
A cut on a track whose record never ends never completes.

Sessions
--------

Setting enable starts a session: track pointers, open records, cut
states, committed and release pointers, counters and pending interrupts
are reset.  It must only be set while the idle status bit is set, that
is once enable was cleared, the fragment in progress handled, and every
write completed.  Ring base and size are writable only while disabled;
policy, release, cut and interrupt registers anytime.

Register map
------------

Global registers:

====== ============ ==== ===============================================
Offset Name         Mode Content
====== ============ ==== ===============================================
0x000  CONTROL      RW   bit 0: enable
0x004  STATUS       RO   bit 0: idle; W1C bit 1: bus error (a write
                         response was not OKAY)
0x008  IRQ_PENDING  W1C  bit t: committed pointer of track t updated
0x00c  IRQ_MASK     RW   bit t: pending bit t raises irq_o
0x010  STRAY_COUNT  RO   stray and malformed fragments
0x014  INFO         RO   bits 7..0 track count, 15..8 alignment log2,
                         19..16 AXI data width log2 (bytes)
====== ============ ==== ===============================================

Track t registers, at 0x100 + 0x40 × t:

====== ============ ==== ===============================================
Offset Name         Mode Content
====== ============ ==== ===============================================
0x00   BASE_LOW     RW   ring base, low word, alignment bits ignored
0x04   BASE_HIGH    RW   ring base, high word
0x08   SIZE_L2      RW   ring size log2, clamped to alignment log2 ..
                         min(31, AXI address width)
0x0c   POLICY       RW   bit 0: 0 stall, 1 drop
0x10   COMMITTED    RO   committed pointer
0x14   RELEASE      RW   release pointer, low 2 bits ignored
0x18   CUT          RW   write bit 0 = 1: cut request; read bit 0:
                         requested, bit 1: done
0x1c   CUT_POINTER  RO   committed pointer latched by the last cut
0x20   TRACK_STATUS RO   bit 0: record open, bit 1: it is being dropped
0x24   RECORD_COUNT RO   committed Enhanced Packet Blocks
0x28   ABORT_COUNT  RO   records aborted (abort fragments, first
                         fragments while open, malformed fragments)
0x2c   DROP_COUNT   RO   records dropped by the full ring policy
====== ============ ==== ===============================================

Counters are 32-bit and wrap.  Offsets are the ``ring_reg_*_c``
constants of :vhdl:package:`nsl_pcapng.ring`.

Architecture
------------

A frontend handles one fragment at a time: it gathers the prefix, loads
the track context (pointers, length, open and drop state, timestamp,
drop counts), processes the payload and stores the context back.
Contexts are only accessed by track index at fragment boundaries, so
that they could move to a memory.  Bytes to write go through an
assembler placing them on AXI byte lanes, which pushes complete beats
to a beat fifo and, once a burst closes, its descriptor to a
descriptor fifo.  The last descriptor of a block carries its commit.

An engine takes descriptors in order, presents address and data beats,
and queues every descriptor until its write response, four bursts in
flight at most.  A commit leaving the queue updates the committed
pointer.  Buffering is two bursts of beats; no record is ever stored
whole.

Timestamp conversion is a three-stage pipeline (two partial products,
their sum, nanoseconds), done long before the header is written.
