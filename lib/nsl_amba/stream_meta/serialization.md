# AXI4-Stream serialization

Status: sections 2 and 3 describe `axi4_stream_meta_packer` /
`axi4_stream_meta_unpacker` and `axi4_stream_refresh_packer` /
`axi4_stream_refresh_unpacker`; the rest is a design record for
entities not written yet.

An AXI4-Stream of any configuration becomes a byte stream and back, so
it can cross a byte link (a lane, a socket, a file) and be decoded on
the far side from its `config_t` and the encoding's parameters alone.

## 1. Two sides

- The **unpacked** side has any configuration.
- The **packed** side is one byte per beat, with one `user` bit, and
  with `last` when the unpacked side has `last`.

The `user` bit marks where metadata starts, so the packed stream needs
no escaping and data bytes stay plain bytes. **Metadata** is every
signal of a beat but `data`, `keep` and `last`: `id`, `dest`, `user`,
`strb`, the ones the configuration has.

Two encodings share that packed side:

- **refresh** (section 3): metadata is sent only when it changes. The
  general case, where it changes per frame or not at all, costs almost
  nothing.
- **full** (section 4): every beat carries all of its metadata. For
  streams whose metadata changes nearly every beat, where refreshes
  would cost more.

A configuration with no metadata packs to its data bytes alone, with
both encodings, and never sets `user`.

## 2. Existing: frame-level prefix

`axi4_stream_meta_packer`, `meta_elements_c` (default `"iou"`), takes
`id`, `dest` and `user` from the first beat of each frame, packs them
with `vector_pack` (elements in string order, each most significant
bit first, the first element in the most significant bits), zero-pads
at the top to whole bytes and emits them big-endian as a prefix of
`ceil(prefix_bytes / data_width)` beats before the frame's data. The
unpacker reapplies them to every beat. Both require `ready` and
`last` on both sides, and the prefix costs its bytes on every frame.

The refresh encoding generalizes it: metadata may change at any beat,
and is only sent when it does.

## 3. Refresh encoding

`axi4_stream_refresh_packer` / `axi4_stream_refresh_unpacker`.

### 3.1 Refresh

A **refresh** is the metadata of the beat that follows it, packed the
way a prefix is: `vector_pack(cfg, "ious", beat)` (elements absent from
the configuration take no bits), zero-padded at the top to whole bytes,
big-endian. It is `ceil(metadata_bits / 8)` bytes, fixed for a given
configuration, so the unpacker knows where it ends. The first byte of
a refresh has `user = 1`, every other packed byte `user = 0`.

### 3.2 Packer

The packer remembers the last metadata it sent. Before emitting a
beat whose metadata differs, it emits a refresh, then the beat's data
bytes. Its memory is invalid after reset, so the first beat after
reset is always preceded by one.

With `refresh_every_frame_c`, it also refreshes before the first beat
of every frame, whether or not anything changed. A receiver that
joined mid-stream (a host that reconnected, a session sync that cut a
frame) is then right again from the next frame on.

`keep`: null bytes are dropped, as AXI4-Stream allows, and only kept
bytes reach the packed side. The unpacker regroups bytes into beats
of its width, so a partial beat can only be the last of a frame. A
stream with null bytes inside a frame for some other reason uses the
full encoding. `strb` keeps telling lanes of the beat as sent, so on
the partial beat ending a frame it does not follow the regrouped bytes.
A beat with no kept byte carries nothing and is dropped, so a frame
must end on a beat with at least one.

`last` is set on the packed byte that ends the frame, which is a data
byte: a refresh always precedes a beat, so it never ends a frame.

### 3.3 Unpacker

On a byte with `user = 1`, the unpacker takes it and the refresh's
remaining bytes into its memory, then goes on building beats from data
bytes with that metadata. A refresh arriving inside a beat is an
error: the partial beat is dropped. So is a frame ending inside a
refresh, the metadata staying as it was. Before its first refresh, the
unpacker applies all-zero metadata. When the unpacked side has no
`last`, packed frame boundaries mean nothing and close no beat.

### 3.4 Later

The simplest form refreshes every field. A refresh of only the fields
that changed (a field mask in its first byte) is a possible extension,
selected by a generic both ends agree on, and would not change the
simple form.

## 4. Full encoding

Planned: `axi4_stream_beat_packer` / `axi4_stream_beat_unpacker`.

Each beat becomes one fixed-size **record**:

- the `data_width` data bytes, in byte lane order (lane 0 first);
- then `vector_pack(cfg, "iousk", beat)`, packed and padded as a
  refresh is.

`keep` travels as bits here, not as dropped bytes, so every record
has the same stride and a host decodes a frame as an array of records.
`user` stays 0 on the packed side; `last` is on the last byte of the
frame's last record.

## 5. Streams without `last`

Most sample streams have no `last`, but a byte link wants frames: a
host reads frames, and a USB transfer has to end some time. So:

- **into the link**, `axi4_stream_flusher` sets `last` on the unpacked
  stream after a maximum count of beats or when the input has been idle
  for a given number of cycles, so a short burst still reaches the far
  side. It sits before the packer, which then packs a stream with
  `last`: packed frames end on a beat, never inside a refresh or a
  record;
- **out of the link**, `last` is dropped.

Those boundaries carry no meaning, and a decoder told the stream has
no `last` ignores them.

## 6. Carrying the user bit

On a link carrying chunks, `user = 1` costs nothing per byte: the
chunk header has a one-shot "user on first byte" flag, and the sender
starts a new chunk at every byte with `user = 1`
(`nsl_amba/stream_mux/stream_mux.md`, section 2.2). A refresh then
costs one chunk header plus its bytes; a stream with no metadata
change sends plain data chunks.

## 7. What a decoder needs

The stream's `config_t`, the encoding (raw, refresh or full),
`refresh_every_frame_c` and whether `last` is meaningful. From these a
decoder knows the refresh length, or the record stride, and the offset
of every field. Nothing else is needed, which is why gatecap's stream
format object states exactly those.
