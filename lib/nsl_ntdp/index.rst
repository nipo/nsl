=======================================
 NTDP (NSL Time Distribution Protocol)
=======================================

NTDP distributes absolute time (TAI, PTP-compatible) and a small
amount of sideband data from one sender to any number of receivers
over a one-way serial link.

It is a broadcast protocol: no return channel, no addressing, no
negotiation. It is meant for NSL-to-NSL links only.

What NTDP delivers to a receiver is a **tick** (a strobe marking an
instant) and **the absolute time of that tick**, validated before the
tick happens. This is the PPS + time-of-day model, in-band on a single
wire.

Disciplining a local clock against those ticks (phase step, frequency
servo) is explicitly **out of scope** of NTDP and is handled by
``nsl_time`` blocks consuming the receiver output.

Layering
========

NTDP is split in two layers with a byte-stream interface in between.

Protocol layer
  Builds and checks a fixed 30-byte frame: header, timestamp,
  sideband data, CRC. It knows nothing about the line.

Transport layer
  Conveys protocol frames over a medium. It owns line coding,
  serialization, clock recovery, frame delimitation and the tick.
  It knows nothing about frame contents beyond their size.

Interface
---------

On the TX side, the transport consumes a stream of 30 bytes per frame
(with a ``last`` marker on byte 29) and emits a local ``tick`` strobe
when it puts the tick edge on the wire.

On the RX side, the transport produces the 30 bytes of each frame
(``first`` on byte 0, ``last`` on byte 29) and a ``tick`` strobe. The
tick strobe has a **fixed, documented latency** with respect to the
tick edge on the wire, so that it can be accounted for in the receiver
delay calibration.

The protocol layer pairs a validated frame with the tick that follows
it.

Protocol layer
==============

Frame
-----

A protocol frame is 30 bytes. Multi-byte fields are big-endian
(network / PTP order).

====== ====== ============== ===========================================
Offset  Size   Field          Meaning
====== ====== ============== ===========================================
0       1      Header         Version and flags, see below.
1       6      Seconds        TAI seconds (PTP ``secondsField``), unsigned.
7       4      Nanoseconds    Sub-second part, 0 .. 999 999 999.
11      1      Sequence       Frame counter, wraps mod 256.
12      1      Length         Number of used sideband bytes, 0 .. 15.
13      15     Sideband       Sideband bytes. Unused bytes are 0.
28      2      CRC            CRC-16 over bytes 0 .. 27.
====== ====== ============== ===========================================

Header
~~~~~~

====== =============== =================================================
Bits    Field           Meaning
====== =============== =================================================
3..0    Version         ``0`` for this specification.
4       Time valid      Sender has a valid time. If clear, Seconds and
                        Nanoseconds must be ignored; tick and sideband
                        are still meaningful.
7..5    Reserved        Sent as 0, ignored on receive.
====== =============== =================================================

Timestamp
~~~~~~~~~

Seconds and Nanoseconds are the absolute time of the **tick that
immediately follows this frame** (see `Tick`_), as seen on the wire at
the sender output.

Seconds is 48-bit on the wire, matching PTP. The current
``nsl_time.timestamp_t`` uses a 32-bit second count; implementations
map the low 32 bits and expose the full value on a side port.

UTC offset, leap second announcements and similar slow-changing
information are not part of the frame. They may be carried in the
sideband by a higher-level convention.

Sequence and sideband
~~~~~~~~~~~~~~~~~~~~~

Sequence increments by one on every frame sent. A receiver detects
lost frames, hence lost sideband bytes, by a sequence discontinuity.

Sideband is a byte pipe of up to 15 bytes per frame. Length tells how
many of the 15 bytes are meaningful; the rest are sent as 0. A Length
greater than 15 makes the frame invalid.

CRC
~~~

CRC-16 over bytes 0 .. 27, each byte fed LSB first, result appended
LSB-first (reflected CRC, low byte at offset 28):

* Polynomial ``0x15935``:
  :math:`x^{16} + x^{14} + x^{12} + x^{11} + x^{8} + x^{5} + x^{4} + x^{2} + 1`
* Initial value ``0xFFFF``, reflected in and out, no final XOR
* RevEng: ``width=16 poly=0x5935 init=0xffff refin=true refout=true xorout=0x0000``
* A receiver checks for residue ``0x0000`` over bytes 0 .. 29.

The line code does not multiply errors (no scrambler), so a single
channel bit error is a single bit error in the CRC codeword.

Frame validity
~~~~~~~~~~~~~~

A frame is valid if all of these hold:

* CRC residue is 0,
* Version is 0,
* Length <= 15,
* if Time valid is set, Nanoseconds < 1 000 000 000.

Transport layer: BMC
====================

This is the first transport, for a single-ended, DC-coupled digital
I/O. It reuses the S/PDIF line conventions (``nsl_spdif``,
``nsl_line_coding.nrzi``).

Line coding
-----------

Biphase-mark coding (BMC). Each bit occupies one *bit cell* made of
two unit intervals (UI). There is always a transition at the start of
a cell; a ``1`` adds a transition in the middle of the cell.

Expressed in the *transition domain* (``1`` = line toggles at the
start of this UI), as fed to an NRZI transmitter:

======= ==========
Bit      UI pattern
======= ==========
``0``    ``10``
``1``    ``11``
======= ==========

Data meaning depends on transitions only, so the line polarity does
not matter. The longest run without transition is 3 UI (in markers),
1 UI or 2 UI in data.

Bytes are sent LSB first.

Markers
-------

Two markers delimit frames. Each one occupies one byte slot (8 bit
cells, 16 UI): an 8-UI preamble that violates BMC, followed by 4
``0`` bits.

======= ============================ =====================
Marker   Transition-domain pattern    Preamble
======= ============================ =====================
SOF      ``10011100 10101010``        S/PDIF "B" preamble
TICK     ``10010011 10101010``        S/PDIF "M" preamble
======= ============================ =====================

The preambles contain bit cells starting without a transition (``0x``
in an even position), which cannot happen in valid BMC data, so
markers cannot be mimicked by any payload.

Transport frame
---------------

::

   | SOF | protocol frame (30 bytes) | TICK |

32 byte slots = 256 bit cells = 512 UI. Transport frames are sent
back-to-back at a fixed rate: the TICK of frame *n* is immediately
followed by the SOF of frame *n+1*. There is no idle.

Tick
----

The **tick edge** is the line transition at UI 0 of the TICK marker.
Tick edges are strictly periodic, every 256 bit cells.

The protocol frame preceding a TICK carries the time of that tick
edge. The sender knows it in advance: the tick edge happens a fixed
248 bit cells after the start of the SOF of the same frame.

A receiver recognizes the TICK marker only after its 8-UI preamble has
been received. The last preamble UI always starts with an edge; the
receiver times its tick strobe from that edge, so the strobe lags the
tick edge by 7 UI plus a fixed number of receiver clock cycles, with
one receiver clock cycle of quantization jitter. The exact figure is
documented per implementation (see ``ntdp_bmc_rx``).

A receiver only reports a TICK where one is expected: in the slot
right after a complete frame (valid or not), or exactly one transport
frame (512 UI) after the previous reported tick. This rejects false matches while
clock recovery settles, and keeps ticks periodic across corrupted
frames.

Clock recovery and acquisition
------------------------------

The receiver oversamples the line with a free-running clock. As the
rate is fixed, there is nothing to learn: each UI is sampled half a
UI after the edge that starts it, or one nominal UI after the previous
sample when it starts without an edge. Edges are at most 3 UI apart,
so the oscillators' tolerance does not matter, and edge timing jitter
only moves the sampling point within the UI.

Acquisition is:

1. Line edges come at most 4 UI apart.
2. A SOF or TICK preamble is matched in the transition domain. This
   sets bit cell alignment; there is no phase or polarity search.
3. After SOF, 30 bytes are deserialized and handed to the protocol
   layer, then a TICK marker is expected.

Any BMC violation outside a marker, or a missing marker at its
expected position, drops back to step 2.

Rate
----

The bit rate is fixed per link and agreed out of band (generic on both
ends). For instance, at 10 Mbit/s (20 MBd):

* bit cell: 100 ns,
* tick period / frame period: 25.6 µs (39.0625 kHz),
* sideband throughput: up to 15 bytes per frame, 586 kB/s.

The receiver oversampling clock must be at least 6 cycles per UI. It
is tested at 8 and 10 cycles per UI, with up to ±150 ppm between
sender and receiver, and with random edge timing jitter.

Receiver behavior
=================

On each valid frame, the receiver arms the frame contents. On the next
tick strobe, if armed, it presents the timestamp, sequence and
sideband data along with the tick, then disarms. A tick without an
armed frame is still reported, flagged as untimed.

The receiver output is the raw time of the tick edge at the sender
output. Link propagation delay and the receiver tick latency are
compensated by a receiver-side constant, outside the protocol.

Deployment-defined items
========================

* Bit rate.
* Receiver delay calibration (link propagation + tick latency).
* Sideband content conventions.

Library organization
====================

* ``ntdp``: protocol definitions. Frame record, pack/unpack to the 30
  bytes, CRC parameters, validity check.
* ``framer``: protocol layer. ``ntdp_framer`` turns a timestamp and
  sideband bytes into the 30-byte stream; ``ntdp_unframer`` checks and
  decodes it.
* ``transport_bmc``: BMC transport. ``ntdp_bmc_tx`` inserts markers,
  line-codes and emits the tick; ``ntdp_bmc_rx`` recovers the clock,
  matches markers, deserializes bytes and produces the tick strobe.
* ``transceiver``: ``ntdp_tx`` and ``ntdp_rx`` assemble a protocol
  layer and a transport.
* ``timebase``: ``ntdp_timebase`` steers a local time base from an
  ``ntdp_rx``, through the ``nsl_time.discipline`` chain, with the
  receiver tick latency compensated.
