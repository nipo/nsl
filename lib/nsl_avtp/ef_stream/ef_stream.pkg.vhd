library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_avtp, nsl_time;
use nsl_avtp.avtp.all;

-- Record transport over IEEE 1722 experimental format streams
-- (EF_STREAM), see nsl_avtp.avtp for the wire format.
--
-- A talker cuts records into fragments, one AVTPDU each.  A listener
-- validates AVTPDUs of a set of streams and turns them into the
-- record fragment stream defined in nsl_pcapng.pcapng.  A recorder
-- turns each AVTPDU of any stream into one record of that stream,
-- leaving record reassembly to software.
--
-- Common stream contract:
--
-- * Stream data width W must divide 4 (1, 2 or 4 bytes), so that the
--   AVTP header (28 bytes), the fragment prefix (24 bytes) and the
--   producer timestamp prefix (8 bytes) all end on a beat boundary.
--   Input and output configurations of a component must have the
--   same data width.  ready and last are required on every
--   interface, keep is required when W > 1.
--
-- * Frames are packed: every beat but the last one of a frame carries
--   W bytes, the last one carries 1 to W bytes, with keep set on a
--   contiguous run of lanes starting at lane 0.  Components produce
--   frames following the same rule.
--
-- * id, dest, user and strobe are neither used nor produced.
package ef_stream is

  -- Talker for one stream.
  --
  -- Input is one frame per record.  When producer_timestamp_c is
  -- set, each input frame starts with an 8-byte prefix: timestamp
  -- seconds then nanoseconds, big endian, not part of the record.  A
  -- frame of exactly 8 bytes is a zero-length record, a shorter frame
  -- is dropped.  Otherwise, the record timestamp is timestamp_i,
  -- sampled when the first beat of the record is accepted.
  --
  -- Output is one AVTPDU per fragment (no ethernet header).  Every
  -- fragment but the last of a record carries exactly
  -- max_payload_c bytes; max_payload_c must be a multiple of W.  A
  -- record whose length is a multiple of max_payload_c does not get
  -- an empty trailing fragment.
  --
  -- Frame sequence and record sequence start from 0 after reset.
  -- stream_id_i is sampled at the start of every AVTPDU.
  --
  -- drop_i tells a record was dropped upstream: every cycle it is set
  -- advances the record sequence by one, between the records whose
  -- first beat was accepted before and the next one, so that a
  -- listener counts the drops.  Up to 2**32-1 drops between two
  -- records are accounted for, more are lost.
  --
  -- The talker stores at most one fragment of payload (a FIFO of
  -- max_payload_c / W + 2 beats): an AVTPDU header is emitted once its
  -- fragment is complete in the FIFO.  The next fragment fills the
  -- FIFO while the current one drains, so that the output is busy
  -- back to back on long records.  The first header beat of a
  -- fragment is offered a few cycles (descriptor FIFO latency plus
  -- one) after the input beat completing the fragment is accepted.
  -- Each AVTPDU costs one idle output cycle on top of its beats.
  --
  -- in_o.ready depends combinationally on the internal FIFO input
  -- ready; out_o has no combinational path from in_i.
  component ef_stream_talker is
    generic(
      in_config_c : nsl_amba.axi4_stream.config_t;
      out_config_c : nsl_amba.axi4_stream.config_t;
      max_payload_c : positive;
      producer_timestamp_c : boolean := false
      );
    port(
      clock_i : in std_ulogic;
      reset_n_i : in std_ulogic;

      stream_id_i : in avtp_stream_id_t;
      timestamp_i : in nsl_time.timestamp.timestamp_t;
      drop_i : in std_ulogic := '0';

      in_i : in nsl_amba.axi4_stream.master_t;
      in_o : out nsl_amba.axi4_stream.slave_t;

      out_o : out nsl_amba.axi4_stream.master_t;
      out_i : in nsl_amba.axi4_stream.slave_t
      );
  end component;

  -- Talker for stream_count_c streams, sharing one fragmenter, one
  -- emitter and their FIFOs.
  --
  -- Every stream s behaves as an ef_stream_talker: input in_i(s) is
  -- one frame per record, stream_id_i(s) its stream id, drop_i(s) its
  -- drop indication, and frame and record sequences are kept per
  -- stream.  Generics apply to all streams, timestamp_i too.
  --
  -- Streams take turns by whole records: between two records, the
  -- talker spends one cycle electing the next stream offering a beat,
  -- round robin from the one after the last elected.  Only the elected
  -- stream may have in_o(s).ready set, until the last beat of its
  -- record is accepted.  A stream sending a record slowly holds the
  -- others meanwhile, so sources should provide records at the input
  -- rate (e.g. from a FIFO).
  --
  -- Output is the AVTPDUs of all streams, one at a time, in fragment
  -- order.  Latency and storage are those of ef_stream_talker, for
  -- all streams together.
  --
  -- With stream_count_c = 1, there is no election cycle and the
  -- component behaves as ef_stream_talker.
  component ef_stream_multi_talker is
    generic(
      in_config_c : nsl_amba.axi4_stream.config_t;
      out_config_c : nsl_amba.axi4_stream.config_t;
      max_payload_c : positive;
      producer_timestamp_c : boolean := false;
      stream_count_c : positive
      );
    port(
      clock_i : in std_ulogic;
      reset_n_i : in std_ulogic;

      stream_id_i : in avtp_stream_id_vector(0 to stream_count_c-1);
      timestamp_i : in nsl_time.timestamp.timestamp_t;
      drop_i : in std_ulogic_vector(0 to stream_count_c-1) := (others => '0');

      in_i : in nsl_amba.axi4_stream.master_vector(0 to stream_count_c-1);
      in_o : out nsl_amba.axi4_stream.slave_vector(0 to stream_count_c-1);

      out_o : out nsl_amba.axi4_stream.master_t;
      out_i : in nsl_amba.axi4_stream.slave_t
      );
  end component;

  -- Listener for track_count_c streams.
  --
  -- stream_id_i(t) is the stream accepted on track t.  When an id is
  -- present more than once, the lowest track wins.
  --
  -- Input is one AVTPDU per frame (no ethernet header).  Frames may
  -- be longer than the header plus stream_data_length (ethernet
  -- padding); extra bytes are dropped.
  --
  -- Frames shorter than the header, with an invalid header (subtype,
  -- sv, version) or with an unknown stream id are dropped and
  -- pulse unknown_o for one cycle.
  --
  -- Accepted frames are processed according to the reception rules of
  -- nsl_avtp.avtp, per track:
  --
  -- * A frame sequence other than the expected one is a discontinuity.
  --   The first frame of a track after reset sets the expectation.
  --
  -- * A discontinuity, a first fragment while a record is open, a
  --   continuation fragment whose record sequence differs from the
  --   open record's, or a frame shorter than its stated length, aborts
  --   the open record.  An abort is a fragment frame holding only the
  --   abort flag.
  --
  -- * Continuation fragments are dropped while no record is open, so
  --   after an abort, the stream resumes at the next first fragment.
  --
  -- * Drop count of a first fragment is the number of records lost
  --   since the last delivered record, from record sequences, aborted
  --   records included.  It is 0 for the first record seen after
  --   reset.  A record sequence behind the expected one, by up to
  --   2^31, is a restart of the talker: the record starts a new
  --   stream, with a drop count of 0, as after reset.
  --
  -- discontinuity_o pulses for one cycle on every frame sequence gap,
  -- record sequence mismatch, first fragment while a record is open,
  -- and short frame.
  --
  -- Output is the record fragment stream of nsl_pcapng.pcapng: one
  -- frame per accepted fragment, the 24-byte prefix then the
  -- payload.  The prefix length field is the AVTPDU
  -- stream_data_length.  Payload is forwarded on the fly, without
  -- storage.  Aborts have a zero length field.
  --
  -- A frame shorter than its stated length is only detected while its
  -- payload is being forwarded.  The bytes actually received are
  -- forwarded, so the fragment carries less payload than its length
  -- field says and is malformed for the consumer, which discards it
  -- and aborts the open record, whatever the fragment flags.  An
  -- explicit abort frame for the track follows anyway.  A frame
  -- ending within or right at the end of its header with a non-zero
  -- stated length is detected before any output and only aborts.
  --
  -- Processing a frame takes 28/W cycles for the header, 3 cycles for
  -- lookup and state update, 24/W cycles per emitted prefix (abort
  -- and/or fragment, input is stalled meanwhile), and one cycle per
  -- input payload or padding beat.  Payload forwarding is a
  -- combinational path: out_o.valid follows in_i.valid and in_o.ready
  -- follows out_i.ready.  Prefix beats and unknown_o /
  -- discontinuity_o are registered.
  --
  -- Per-track state is read once and written once per frame, at a
  -- registered track index, so that it can move to a RAM.  Track
  -- state is cleared one track per cycle after reset, input is not
  -- accepted meanwhile.
  component ef_stream_listener is
    generic(
      in_config_c : nsl_amba.axi4_stream.config_t;
      out_config_c : nsl_amba.axi4_stream.config_t;
      track_count_c : positive
      );
    port(
      clock_i : in std_ulogic;
      reset_n_i : in std_ulogic;

      stream_id_i : in avtp_stream_id_vector(0 to track_count_c-1);

      in_i : in nsl_amba.axi4_stream.master_t;
      in_o : out nsl_amba.axi4_stream.slave_t;

      out_o : out nsl_amba.axi4_stream.master_t;
      out_i : in nsl_amba.axi4_stream.slave_t;

      unknown_o : out std_ulogic;
      discontinuity_o : out std_ulogic
      );
  end component;

  -- Recorder of AVTPDUs as they are, for any number of streams.
  --
  -- Input is one AVTPDU per frame (no ethernet header), as for the
  -- listener.  Every frame with a valid header (subtype, sv,
  -- version), whatever its stream, becomes one record of the record
  -- fragment stream of nsl_pcapng.pcapng: a single fragment (first
  -- and last flags) on track track_c, no drop count, its timestamp
  -- the value of timestamp_i when the first beat of the frame is
  -- accepted, its payload the AVTPDU header then the
  -- stream_data_length payload bytes.  Ethernet padding is dropped.
  -- Reassembly of records, sequence checks and stream demultiplexing
  -- are left to the consumer of the records.
  --
  -- Frames shorter than the header, with an invalid header, a
  -- stream_data_length that does not fit a fragment with the header,
  -- or ending right after a header stating a payload are dropped.
  -- A frame ending within its payload gives a fragment shorter than
  -- its length field says, which the consumer discards.  Each of
  -- these pulses invalid_o for one cycle.
  --
  -- Processing a frame takes 28/W cycles for the header, one cycle
  -- for the check, 52/W cycles for the fragment prefix and the header
  -- (input is stalled meanwhile) and one cycle per input payload or
  -- padding beat.  Payload forwarding is a combinational path:
  -- out_o.valid follows in_i.valid and in_o.ready follows
  -- out_i.ready.  Prefix beats and invalid_o are registered.
  component ef_stream_recorder is
    generic(
      in_config_c : nsl_amba.axi4_stream.config_t;
      out_config_c : nsl_amba.axi4_stream.config_t;
      track_c : natural := 0
      );
    port(
      clock_i : in std_ulogic;
      reset_n_i : in std_ulogic;

      timestamp_i : in nsl_time.timestamp.timestamp_t;

      in_i : in nsl_amba.axi4_stream.master_t;
      in_o : out nsl_amba.axi4_stream.slave_t;

      out_o : out nsl_amba.axi4_stream.master_t;
      out_i : in nsl_amba.axi4_stream.slave_t;

      invalid_o : out std_ulogic
      );
  end component;

end package;
