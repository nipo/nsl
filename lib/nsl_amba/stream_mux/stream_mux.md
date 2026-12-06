# nsl_amba.stream_mux

Status: design record, nothing built yet.

A channel multiplexer carrying several independent, flow-controlled
frame streams over one frame link, full-duplex.

## 1. Scope

`stream_mux` shares one **frame link** between up to 64 **channels**
in each direction. A frame link is anything that conveys whole frames
in order, both ways:

- a byte AXI4-Stream pair with `last` (the frame interface of a core,
  the output of `nsl_bnoc.chunked_link` on JTAG and SPI, an HDLC
  deframer),
- a USB bulk endpoint pair delimited by short packets,
- a TCP connection carrying `nsl_bnoc.chunked_link.framed_chunker`
  framing, or a UDP socket in simulation.

A channel stream is a byte AXI4-Stream with one `user` bit and
`last`, the packed side of `nsl_amba/stream_meta/serialization.md`.
The mux provides, per channel and per direction:

- frame transport, `last` and `user` preserved, whatever the frame
  length;
- flow control from the protocol itself, so a link that has none (UDP)
  still never overflows a receiver;
- independence: a channel whose receiver stops draining stops alone,
  and never holds up another channel.

It does **not** provide integrity or retransmission. The link must
deliver every data frame, in order. Credit frames (section 4) may be
lost: they carry absolute values, and a lost one costs freshness only.

The two ends are asymmetric only in who opens a session: the **host**
end sends identify and sync, the **device** end answers them. Data and
credit are symmetric.

### Why not an existing subset

- `nsl_bnoc.routed` tags frames with a route byte but has no credit:
  one stalled destination holds the link. It also forwards whole
  frames, so one long frame holds the link for its whole length.
- `nsl_bnoc.chunked_link` has credit and chunking, but at byte level,
  for master-clocked pipes. USB, frame interfaces and simulation
  sockets never go through it. Its header space (`0b10xxxxxx` free)
  could take a channel select later, as an optimization for JTAG and
  SPI only; this protocol does not depend on it. `chunked_link` is
  meant to get an `nsl_amba` port, kept in parallel with the `nsl_bnoc`
  one for a while; the user-on-first prefix (2.2) uses a header value
  free in both protocols, so that port can carry `user` the same
  way.

The mux sits **above** framing, so every link above carries it
unchanged.

## 2. Wire format

One link frame is one mux frame: one header byte, then the body that
header implies. A frame is never empty.

| Header        | Dir  | Meaning                                    | Body                          |
|---------------|------|--------------------------------------------|-------------------------------|
| `0b0Lcccccc`  | both | **Data** for channel `c`, `L` = last chunk | 1..`max-payload` bytes        |
| `0b10cccccc`  | both | **Credit** for channel `c`                 | 4 bytes, LE, then more records |
| `0b11100000`  | both | **User on first**, prefixing a data header | the data frame it prefixes    |
| `0b11111110`  | H>D  | **Sync** request                           | none                          |
| `0b11111110`  | D>H  | **Sync** reply                             | none                          |
| `0b11111111`  | H>D  | **Identify** request                       | ignored (host sends `0x00`)   |
| `0b11111111`  | D>H  | **Identify** reply                         | identify object, status byte  |
| else          | both | **Reserved**: the frame is dropped         | -                             |

`H>D` is host to device, `D>H` device to host.

### 2.1 Data

A channel frame is cut into **chunks** of at most `max-payload` bytes,
each sent as one data frame; `L` is set on the chunk that ends the
channel frame. Chunks of different channels interleave freely; chunks
of one channel stay in order. Chunk boundaries mean nothing beyond
that: a sender may cut a chunk short, to fit the credit it holds or to
let another channel through.

`last` is a flag rather than the link frame boundary, so a frame of
any length crosses the link without holding it for longer than one
chunk.

There is no zero-length channel frame: an AXI4-Stream frame always
carries at least one beat, so it has no source semantic.

### 2.2 User on first

`0xe0` is a one-shot prefix: the link frame is `[0xe0, data header,
body]`, and the first byte of that chunk has `user = 1`. Every other
byte a data frame carries has `user = 0`.

A sender therefore starts a new chunk at every byte with `user = 1`.
That costs one chunk per such byte, and nothing at all for the bytes
in between, which is the bargain the refresh encoding of
`serialization.md` is built on: metadata changes are rare, data is
not. A stream setting `user` on most bytes is better served by the
full encoding, which never sets it.

The prefix and the header are not data: they are not counted against
credit.

`0xe0` is the first value of a reserved block of both `stream_mux`
and `chunked_link`; in `chunked_link`, `0b11111ppp` is the alignment
pad, which is why the prefix is not there.

### 2.3 Credit

A credit frame is a sequence of one or more 5-byte **records**, each a
credit header followed by a 32-bit little-endian limit. One frame may
refresh every channel at once. A record names the channel whose data
flows *towards* the frame's sender: credit for host-to-device channel
3 travels device to host, in a record with header `0b10000011`.

### 2.4 Identify

The identify request is the one `nsl_amba.stream_apb` already answers:
`[0xff, 0x00]`. A host that does not yet know what sits at the end of
a link sends it, and the reply's type UUID says what it found: a
bridge, or a mux. This works whichever of the two is there, and that
is what lets a muxed link announce itself with no configuration.

The reply is tagged: `[0xff, object, status]`. Untagged, the CBOR
array header that opens the object (`0x80`-`0x9f`) would read as a
credit record. A CBOR item never starts with `0xff`, so a host that
reads replies of both kinds strips a leading `0xff` and decodes the
rest the same way. The status byte is `0x00`, as in a bridge reply.

The identify object is a typed CBOR array:

```
[ type,          -- tag 37, c3106657-57e8-4de0-a3dd-afff8d91040f
  h2d-channels,  -- host-to-device channels, numbered from 0
  d2h-channels,  -- device-to-host channels, numbered from 0
  max-payload ]  -- largest data body, bytes, both directions
```

The layout is frozen by the UUID. Identify has no side effect on
channel state.

### 2.5 Sync

Sync opens a session (section 5). The device answers it with a sync
reply, then credit records for every host-to-device channel.

### 2.6 Reserved headers

`0b110xxxxx` (32 values) and `0b11100001` to `0b11111101` (29 values)
are reserved. A receiver drops a frame opening with one. They stay
aligned blocks, so a future opcode can carry an inline value in its
low bits.

## 3. Channels

Channels are numbered separately in each direction: host-to-device
channel 3 and device-to-host channel 3 are two unrelated streams.
`h2d-channels` and `d2h-channels` say how many exist; a data frame for
a channel beyond them is dropped.

Channel 0 is reserved for a control plane sharing the link, a
`stream_apb` bridge typically, which then sees the very request and
response frames it would see on a link of its own. On a link with no
control plane, channel 0 exists and carries nothing.

## 4. Flow control

Every channel is credited in each direction it flows, channel 0
included. The receiver of a channel grants, the sender obeys.

### 4.1 Cumulative limit

Both ends count, per channel and since the last sync, the data bytes
sent (sender) and received (receiver), modulo 2^32. Only data body
bytes count; headers and credit frames do not.

A credit record carries a **limit**: the receiver grants that the
sender may have sent, in total since sync, up to `limit` bytes. A
sender may emit a data frame of `n` bytes only when

    (limit - sent) mod 2^32 >= n

and adds `n` to `sent` when it does.

The receiver computes its limit as

    limit = received + free

where `free` is the room left in its channel buffer. That sum is
`drained + capacity`: it grows only as the receiver's consumer drains
the buffer, so a newer limit never takes back room an older one
granted, and bytes still in flight when a grant is made always fit,
having been covered by an earlier, smaller limit. The receiver never
grants a window (`limit - received`) above 2^31.

### 4.2 Why not an absolute balance

`nsl_bnoc.chunked_link` credit is an absolute balance ("your balance
is N"), derated by a pessimistic bound on the bytes in flight. That
works on a master-clocked pipe, where the flight time is bounded and
small. USB, simulation sockets and SoC links have no such bound. A
cumulative limit stays loss-tolerant, since a later record supersedes
an earlier one, and needs no flight margin at all.

### 4.3 Refresh

A receiver sends a record for a channel when its limit has moved by a
significant part of its buffer since the last one sent, and in place
of idle when nothing else is pending, as often as it can. The device
also sends records for every host-to-device channel right after its
sync reply.

A record lost on the way only delays the sender, until the next one.

### 4.4 Buffers

A channel receiver buffer should hold at least `max-payload` bytes,
or a sender holding only full chunks will cut them short. Throughput
on a channel is bounded by `buffer / round-trip`. Buffer depths are
generics of the device entities (section 6) and are not stated on the
wire: the credit values say all a sender needs.

## 5. Sessions

A host opens a session in two steps:

1. **Identify**: send `[0xff, 0x00]`, discard received frames until
   one opens with `0xff`, check the type UUID and read the channel
   counts and `max-payload`.
2. **Sync**: send `[0xfe]`, discard received frames until one is
   `[0xfe]`, then grant credit for every device-to-host channel it
   will read.

On a sync request the device sets, for every channel, `sent`,
`received` and the limits it holds to zero. It then holds every
device-to-host channel until the host grants credit, sends the sync
reply, and grants credit for every host-to-device channel.

Every frame the device sent before the sync reply belongs to the
previous session, and the host discards them. That is what makes a
reconnecting host safe against frames a previous host process left in
flight. Data frames cannot start with `0xff` or `0xfe`, so neither
discard can mistake a stale data frame for a reply.

Sync does not touch payload. A channel frame the device had begun
sending before the sync goes on after it, so the host may see a frame
missing its head. Symmetrically, a frame the host had begun is left
unterminated in the device's channel buffer. A user that cares flushes
what sits on the channels (in gatecap, through the instruments' flush
registers) before or after it syncs.

## 6. Components

- `axi4_stream_mux_device`: the device end. One link pair on one
  side; on the other, a `master_vector`/`slave_vector` pair per
  direction, one entry per channel, channel 0 first. Byte AXI4-Stream
  with one `user` bit and `last` on both sides. Channel 0 binds a
  `stream_apb` bridge with its `user` left at 0: a bridge never sets
  it, and ignores it. Generics:
  channel counts per direction, `max-payload`, the receive buffer
  depth per channel. It answers identify and sync, chunks, arbitrates
  between channels, and runs the credit counters.
- `axi4_stream_mux_framer` and `axi4_stream_mux_deframer`: chunk
  framing alone (section 7), one channel stream on each side of a link
  of its own.
- Self-checking testbenches: the device against a host model written
  in VHDL (`tests/amba/axi4_stream_mux`), the framer and deframer back
  to back and the deframer against crafted frames
  (`tests/amba/axi4_stream_mux_framer`).

Arbitration between channels holding both data and credit is the
sender's choice. The device entity serves channel 0 first and the
others round-robin at chunk granularity, so the control plane keeps
its latency under data load.

The host end is an acrobe protocol layer, `nsl.bnoc`-style: it takes
any acrobe datagram and gives one datagram per channel.

### 6.1 Sizing max-payload

`max-payload` is a generic, published in the identify reply. Size it
so that one header byte plus a full body fits the link's natural unit:
a USB packet, a chunked-link chunk, a FIFO slice. Smaller is harmless
beyond the header overhead (one byte per chunk).

## 7. Chunk framing alone

A single channel stream on a link of its own (a lane on a USB
endpoint, a socket) needs no mux, but still needs `user` carried. It
then uses the data header with channel 0 and the user-on-first
prefix, and nothing else: no identify, no sync, no credit, the link
being the stream's own and flow-controlled by its medium.

A stream that never sets `user` does not need that either: the link's
own frames carry it directly, one link frame per channel frame. Which
of the two a link uses is agreed out of band (in gatecap, the
descriptor says it per lane).

A receiver drops any other frame: data for another channel, credit,
sync, identify, reserved headers, and a frame holding headers only.
