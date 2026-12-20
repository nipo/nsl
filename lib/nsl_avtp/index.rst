======
 AVTP
======

Layer-2 record streams reusing the IEEE 1722 (AVTP) framing, without
AVB interoperability: the 1722 common stream header with the
experimental subtype (EF_STREAM) is kept so that standard dissectors
decode it.  Records of arbitrary size are cut into fragments, one
AVTPDU per frame, and reassembly is left to the consumer of the
record fragment stream defined in ``nsl_pcapng.pcapng``.

* `avtp <avtp>`_: wire format constants, header record, encoding and
  decoding;

* `ef_stream <ef_stream>`_: talker and listener for the AXI4-Stream
  protocol suite.

Wire format
===========

Ethertype is 0x22F0.  Multi-byte fields are big endian.

======= ======================================================
Offset  Field
======= ======================================================
0       subtype = 0x7F
1       sv = 1, version = 0, mr = 0, tv (bit 0)
2       frame sequence, bits 7..0
3       tu = 0
4..11   stream id: talker MAC address, 16-bit unique id
12..15  timestamp nanoseconds, if tv
16..19  timestamp seconds, if tv
20..21  stream_data_length: payload bytes
22      first (bit 7), last (bit 6)
23      frame sequence, bits 15..8
24..27  record sequence
28..    payload
======= ======================================================

A record is one or more fragments, first flag on the first one, last
flag on the last one, both on a single-fragment record.  Every
fragment of a record carries its record sequence, which increments
per record; frame sequence increments per frame of a stream.  tv and
the record timestamp are only set on first fragments.

Components
==========

Both components are AXI4-Stream frame processors with ready and last
required on every interface, and keep when wider than one byte.  Data
width must divide 4 (1, 2 or 4 bytes) so that headers and prefixes
end on beat boundaries.  Frames are packed: all beats but the last
are full, keep marks a run of lanes from lane 0 on the last one.

Known limitation: wider datapaths (8 bytes and up, for 10G+ links)
are not supported yet.  The fragment prefix (24 bytes) and the
producer timestamp prefix (8 bytes) would stay beat-aligned at 8
bytes, but the 28-byte AVTP header does not; supporting it needs a
lane realigner on the talker output and the listener input.

Talker
------

:vhdl:component:`nsl_avtp.ef_stream.ef_stream_talker` sends one
stream.  Input is one frame per record.  The record timestamp either
comes from the ``timestamp_i`` port, sampled on the first record beat,
or from an 8-byte prefix of each record (seconds, nanoseconds, big
endian) when ``producer_timestamp_c`` is set.  In the latter mode, a
frame made of the prefix only is a zero-length record.

Output is one AVTPDU per fragment, without ethernet header.  Every
fragment but the last carries exactly ``max_payload_c`` bytes (a
multiple of the data width, e.g. 1472 for an MTU of 1500).  A record
ending on a fragment boundary gets no trailing empty fragment.
Frame and record sequences start from 0 on reset.  ``stream_id_i`` is
an input port: tie it to a constant or drive it from a register.

Storage is one fragment: a payload FIFO of ``max_payload_c / W + 2``
beats plus a small descriptor FIFO.  A header is only emitted when
its fragment is complete, so stream_data_length and the last flag are
known; the next fragment fills while the current one drains, keeping
the output busy on long records.  A whole record is never stored.

Several streams sharing a port are best sent by
:vhdl:component:`nsl_avtp.ef_stream.ef_stream_multi_talker`: one
fragmenter, emitter and set of FIFOs for all streams, with frame and
record sequences kept per stream.  Streams take turns by whole
records, electing the next one costs a cycle between records.
Generics and ``timestamp_i`` are common to all streams.  As a stream
holds the talker for a whole record, sources should offer records at
the input rate, from a FIFO for instance.

Talkers of their own can also be merged with
:vhdl:component:`nsl_amba.stream_routing.axi4_stream_funnel`, at the
cost of one fragment of storage each.  As every frame is one
fragment, a long record never holds the port for more than one frame.

Listener
--------

:vhdl:component:`nsl_avtp.ef_stream.ef_stream_listener` receives
``track_count_c`` streams.  ``stream_id_i(t)`` is the stream accepted
on track ``t`` (lowest track wins on duplicates).

Frames with an invalid header (subtype, sv, version), an unknown
stream id, or shorter than the header are dropped and pulse
``unknown_o``.  Bytes past ``28 + stream_data_length`` (ethernet
padding) are dropped.

Per track, the listener applies the reception rules:

* a frame sequence gap, a continuation fragment of another record
  sequence than the open record's, a first fragment while a record is
  open (talker restart), or a frame shorter than its stated length
  aborts the open record and pulses ``discontinuity_o``;

* continuation fragments are dropped while no record is open, so
  after an abort the stream resumes on the next first fragment;

* the drop count of a first fragment is the number of records lost
  since the last delivered record, from record sequences, aborted
  records included; the first record after reset reports 0.

Output is the record fragment stream: per accepted AVTPDU, one frame
made of the 24-byte fragment prefix (track, flags, drop count,
timestamp, payload length) followed by the payload.  An abort is a prefix-only frame
with only the abort flag set.  Payload is forwarded on the fly, there
is no per-record nor per-fragment storage.

The prefix length field is the AVTPDU stream_data_length; aborts
carry 0.  Since the prefix leaves before the payload, a frame shorter
than its stated length is only noticed while forwarding it.  The
received bytes are output anyway: the fragment then carries less
payload than its length field, which makes it malformed for the
consumer, so it is discarded and the open record of the track is
aborted, last flag or not.  An explicit abort frame for the track
follows nonetheless.  A frame ending at its header with a non-zero
stated length is caught before any output and only aborts.

Per frame, the listener spends ``28 / W`` cycles on the header, 3
cycles on lookup and state update, ``24 / W`` cycles per emitted
prefix (input stalled), then one cycle per payload or padding beat.
Track state (expected frame sequence, open record, last delivered
record sequence) is read once and written once per frame at a
registered index, so that it can move to a RAM when the track count
grows.
