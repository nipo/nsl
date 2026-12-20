library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_avtp, nsl_data, nsl_logic, nsl_time;
use nsl_amba.axi4_stream.all;
use nsl_avtp.avtp.all;
use nsl_data.bytestream.all;
use nsl_data.endian.all;
use nsl_logic.bool.all;
use nsl_time.timestamp.all;

entity ef_stream_multi_talker is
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
end entity;

-- The fragmenter side elects an input stream between records, cuts
-- its record into fragments, pushes fragment payload to a data FIFO
-- (last set on the fragment's final beat) and, when a fragment is
-- complete, its descriptor (length, flags, timestamp, records dropped
-- before, stream) to a descriptor FIFO.  The emitter side pops a
-- descriptor, sends the AVTP header with the sequence numbers of its
-- stream, then forwards the fragment payload from the data FIFO.
-- Since every fragment boundary is a beat boundary (max_payload_c is
-- a multiple of W) and the header is a whole number of beats, no lane
-- realignment is needed.
--
-- With a single stream, there is no election: the fragmenter goes
-- from one record to the next directly.
architecture beh of ef_stream_multi_talker is

  constant w_c : natural := in_config_c.data_width;
  constant frag_beats_c : natural := max_payload_c / w_c;
  constant prefix_length_c : natural := 8;
  constant prefix_beats_c : natural := prefix_length_c / w_c;
  constant header_beats_c : natural := avtp_ef_header_length_c / w_c;
  constant data_depth_c : natural := frag_beats_c + 2;
  constant header_pad_c : byte_string(0 to w_c-1) := (others => dontcare_byte_c);
  constant multi_c : boolean := stream_count_c > 1;

  constant data_cfg_c : config_t := config(w_c, keep => w_c > 1, last => true);

  -- Descriptor: length (2), flags (1), seconds (4), nanoseconds (4),
  -- records dropped before the record, on its first fragment (4),
  -- stream index (1) when there are several streams.
  function desc_length return natural
  is
  begin
    if multi_c then
      return 16;
    end if;
    return 15;
  end function;

  constant desc_length_c : natural := desc_length;
  constant desc_cfg_c : config_t := config(desc_length_c, last => false);

  subtype stream_index_t is natural range 0 to stream_count_c-1;
  subtype drops_t is unsigned(31 downto 0);
  type drops_vector is array(stream_index_t) of drops_t;
  type frame_sequence_vector is array(stream_index_t) of unsigned(15 downto 0);
  type record_sequence_vector is array(stream_index_t) of unsigned(31 downto 0);

  type desc_t is
  record
    length: unsigned(15 downto 0);
    first: boolean;
    last: boolean;
    timestamp: timestamp_t;
    drops: drops_t;
    stream: stream_index_t;
  end record;

  function desc_pack(d: desc_t) return byte_string
  is
    variable ret: byte_string(0 to desc_length_c-1) := (others => x"00");
  begin
    ret(0 to 1) := to_be(d.length);
    ret(2)(0) := to_logic(d.first);
    ret(2)(1) := to_logic(d.last);
    ret(3 to 6) := to_be(d.timestamp.second);
    ret(7 to 10) := to_be(resize(d.timestamp.nanosecond, 32));
    ret(11 to 14) := to_be(d.drops);
    if multi_c then
      ret(15) := std_ulogic_vector(to_unsigned(d.stream, 8));
    end if;
    return ret;
  end function;

  function desc_unpack(b: byte_string) return desc_t
  is
    alias xb: byte_string(0 to desc_length_c-1) is b;
    variable ret: desc_t;
  begin
    ret.length := from_be(xb(0 to 1));
    ret.first := xb(2)(0) = '1';
    ret.last := xb(2)(1) = '1';
    ret.timestamp.abs_change := '0';
    ret.timestamp.second := from_be(xb(3 to 6));
    ret.timestamp.nanosecond := resize(from_be(xb(7 to 10)), 30);
    ret.drops := from_be(xb(11 to 14));
    ret.stream := 0;
    if multi_c then
      ret.stream := to_integer(unsigned(xb(15)));
    end if;
    return ret;
  end function;

  function ts_from_prefix(p: byte_string) return timestamp_t
  is
    alias xp: byte_string(0 to prefix_length_c-1) is p;
    variable ret: timestamp_t;
  begin
    ret.abs_change := '0';
    ret.second := from_be(xp(0 to 3));
    ret.nanosecond := resize(from_be(xp(4 to 7)), 30);
    return ret;
  end function;

  -- Byte count of a packed beat.
  function beat_bytes(cfg: config_t; m: master_t) return natural
  is
    variable ret: natural range 0 to cfg.data_width := cfg.data_width;
  begin
    if cfg.has_keep then
      ret := 0;
      for i in 0 to cfg.data_width-1
      loop
        if m.keep(i) = '1' then
          ret := i + 1;
        end if;
      end loop;
    end if;
    return ret;
  end function;

  type frag_state_t is (
    FRAG_RESET,
    FRAG_ELECT,
    FRAG_PREFIX,
    FRAG_DATA
    );

  type frag_regs_t is
  record
    state: frag_state_t;
    elected: stream_index_t;
    prefix: byte_string(0 to prefix_length_c-1);
    prefix_left: natural range 0 to prefix_beats_c-1;
    ts: timestamp_t;
    record_start: boolean;
    frag_first: boolean;
    frag_beats: natural range 0 to frag_beats_c-1;
    frag_len: unsigned(15 downto 0);
    -- Records dropped upstream, per stream, since its last record
    -- start, and before the record being cut.
    drops: drops_vector;
    record_drops: drops_t;
  end record;

  type emit_state_t is (
    EMIT_RESET,
    EMIT_IDLE,
    EMIT_HEADER,
    EMIT_DATA
    );

  type emit_regs_t is
  record
    state: emit_state_t;
    header: avtp_ef_header_bytes_t;
    header_left: natural range 0 to header_beats_c-1;
    has_data: boolean;
    frame_sequence: frame_sequence_vector;
    record_sequence: record_sequence_vector;
  end record;

  type regs_t is
  record
    frag: frag_regs_t;
    emit: emit_regs_t;
  end record;

  -- Fragmenter handshake, function of current state and inputs.
  type frag_comb_t is
  record
    in_ready: boolean;
    data_valid: boolean;
    data_last: boolean;
    desc_valid: boolean;
    desc: desc_t;
    -- Input beat is accepted
    taken: boolean;
  end record;

  -- Drops pending, including one signaled this cycle, saturating.
  function drops_next(d: drops_t; drop: std_ulogic) return drops_t
  is
  begin
    if drop = '1' and d /= (d'range => '1') then
      return d + 1;
    end if;
    return d;
  end function;

  -- State a record starts in, once its stream is elected.
  function record_state return frag_state_t
  is
  begin
    if producer_timestamp_c then
      return FRAG_PREFIX;
    end if;
    return FRAG_DATA;
  end function;

  -- State after a record.
  function next_record_state return frag_state_t
  is
  begin
    if multi_c then
      return FRAG_ELECT;
    end if;
    return record_state;
  end function;

  function frag_comb(r: frag_regs_t;
                     beat: master_t;
                     data_ready, desc_ready: boolean;
                     ts: timestamp_t;
                     drop: std_ulogic) return frag_comb_t
  is
    constant n: natural := beat_bytes(in_config_c, beat);
    constant valid: boolean := is_valid(in_config_c, beat);
    constant last: boolean := is_last(in_config_c, beat);
    constant prefix: byte_string(0 to prefix_length_c-1)
      := r.prefix(w_c to prefix_length_c-1) & bytes(in_config_c, beat);
    constant closing: boolean := last or r.frag_beats = frag_beats_c-1;
    constant pending: drops_t := drops_next(r.drops(r.elected), drop);
    variable ret: frag_comb_t;
  begin
    ret.in_ready := false;
    ret.data_valid := false;
    ret.data_last := closing;
    ret.desc_valid := false;
    ret.desc.length := r.frag_len + n;
    ret.desc.first := r.frag_first;
    ret.desc.last := last;
    ret.desc.stream := r.elected;
    if r.record_start then
      ret.desc.drops := pending;
    else
      ret.desc.drops := r.record_drops;
    end if;
    if not producer_timestamp_c and r.record_start then
      ret.desc.timestamp := ts;
    else
      ret.desc.timestamp := r.ts;
    end if;

    case r.state is
      when FRAG_RESET | FRAG_ELECT =>
        null;

      when FRAG_PREFIX =>
        ret.desc.length := (others => '0');
        ret.desc.first := true;
        ret.desc.last := true;
        ret.desc.timestamp := ts_from_prefix(prefix);
        ret.desc.drops := pending;
        if r.prefix_left = 0 and last and n = w_c then
          -- Zero-length record
          ret.in_ready := desc_ready;
          ret.desc_valid := valid;
        else
          ret.in_ready := true;
        end if;

      when FRAG_DATA =>
        ret.in_ready := data_ready and (desc_ready or not closing);
        ret.data_valid := valid and (desc_ready or not closing);
        ret.desc_valid := valid and closing and data_ready;
    end case;

    ret.taken := valid and ret.in_ready;
    return ret;
  end function;

  function header_make(d: desc_t;
                       stream_id: avtp_stream_id_t;
                       frame_sequence: unsigned;
                       record_sequence: unsigned) return avtp_ef_header_t
  is
    variable ret: avtp_ef_header_t := avtp_ef_header_null_c;
  begin
    ret.tv := d.first;
    ret.frame_sequence := frame_sequence;
    ret.stream_id := stream_id;
    ret.timestamp := d.timestamp;
    ret.length := d.length;
    ret.first := d.first;
    ret.last := d.last;
    ret.record_sequence := record_sequence;
    return ret;
  end function;

  signal r, rin: regs_t;

  signal data_w_m, data_r_m, desc_w_m, desc_r_m: master_t;
  signal data_w_s, data_r_s, desc_w_s, desc_r_s: slave_t;

begin

  assert w_c = out_config_c.data_width
    report "Input and output data widths must match"
    severity failure;
  assert w_c = 1 or w_c = 2 or w_c = 4
    report "Data width must divide 4"
    severity failure;
  assert max_payload_c mod w_c = 0
    report "max_payload_c must be a multiple of data width"
    severity failure;
  assert max_payload_c < 2**16
    report "max_payload_c does not fit stream_data_length"
    severity failure;
  assert stream_count_c <= 256
    report "At most 256 streams are supported"
    severity failure;
  assert in_config_c.has_last and out_config_c.has_last
    and in_config_c.has_ready and out_config_c.has_ready
    report "last and ready are required"
    severity failure;
  assert w_c = 1 or (in_config_c.has_keep and out_config_c.has_keep)
    report "keep is required for multi-byte streams"
    severity failure;

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;

    if reset_n_i = '0' then
      r.frag.state <= FRAG_RESET;
      r.emit.state <= EMIT_RESET;
    end if;
  end process;

  transition: process(r, in_i, data_w_s, desc_w_s, timestamp_i, drop_i,
                      desc_r_m, data_r_m, out_i, stream_id_i) is
    variable fc: frag_comb_t;
    variable d: desc_t;
    variable rseq: unsigned(31 downto 0);
    variable clear_drops: boolean;
    variable candidate: natural range 0 to 2*stream_count_c-1;
  begin
    fc := frag_comb(r.frag, in_i(r.frag.elected),
                    is_ready(data_cfg_c, data_w_s),
                    is_ready(desc_cfg_c, desc_w_s),
                    timestamp_i, drop_i(r.frag.elected));
    rin <= r;
    clear_drops := false;

    case r.frag.state is
      when FRAG_RESET =>
        rin.frag.elected <= 0;
        rin.frag.record_start <= true;
        rin.frag.frag_first <= true;
        rin.frag.frag_beats <= 0;
        rin.frag.frag_len <= (others => '0');
        rin.frag.record_drops <= (others => '0');
        rin.frag.prefix_left <= prefix_beats_c-1;
        rin.frag.state <= next_record_state;

      when FRAG_ELECT =>
        -- Round robin, from the stream after the last elected one.
        for k in stream_count_c downto 1
        loop
          candidate := r.frag.elected + k;
          if candidate >= stream_count_c then
            candidate := candidate - stream_count_c;
          end if;
          if is_valid(in_config_c, in_i(candidate)) then
            rin.frag.elected <= candidate;
            rin.frag.state <= record_state;
          end if;
        end loop;

      when FRAG_PREFIX =>
        if fc.taken then
          rin.frag.prefix <= r.frag.prefix(w_c to prefix_length_c-1)
                             & bytes(in_config_c, in_i(r.frag.elected));
          if is_last(in_config_c, in_i(r.frag.elected)) then
            rin.frag.prefix_left <= prefix_beats_c-1;
            rin.frag.state <= next_record_state;
            if fc.desc_valid then
              -- Zero-length record
              clear_drops := true;
            end if;
          elsif r.frag.prefix_left = 0 then
            rin.frag.ts <= fc.desc.timestamp;
            rin.frag.prefix_left <= prefix_beats_c-1;
            rin.frag.state <= FRAG_DATA;
          else
            rin.frag.prefix_left <= r.frag.prefix_left - 1;
          end if;
        end if;

      when FRAG_DATA =>
        if fc.taken then
          rin.frag.record_start <= false;
          if r.frag.record_start then
            rin.frag.ts <= fc.desc.timestamp;
            rin.frag.record_drops <= fc.desc.drops;
            clear_drops := true;
          end if;

          if fc.data_last then
            rin.frag.frag_beats <= 0;
            rin.frag.frag_len <= (others => '0');
            rin.frag.frag_first <= false;
          else
            rin.frag.frag_beats <= r.frag.frag_beats + 1;
            rin.frag.frag_len <= r.frag.frag_len + w_c;
          end if;

          if is_last(in_config_c, in_i(r.frag.elected)) then
            rin.frag.record_start <= true;
            rin.frag.frag_first <= true;
            rin.frag.state <= next_record_state;
          end if;
        end if;
    end case;

    for i in stream_index_t
    loop
      if r.frag.state = FRAG_RESET or (clear_drops and i = r.frag.elected) then
        rin.frag.drops(i) <= (others => '0');
      else
        rin.frag.drops(i) <= drops_next(r.frag.drops(i), drop_i(i));
      end if;
    end loop;

    case r.emit.state is
      when EMIT_RESET =>
        rin.emit.frame_sequence <= (others => (others => '0'));
        rin.emit.record_sequence <= (others => (others => '0'));
        rin.emit.state <= EMIT_IDLE;

      when EMIT_IDLE =>
        if is_valid(desc_cfg_c, desc_r_m) then
          d := desc_unpack(bytes(desc_cfg_c, desc_r_m));
          rseq := r.emit.record_sequence(d.stream);
          if d.first then
            rseq := rseq + d.drops;
          end if;
          rin.emit.header <= to_bytes(header_make(d, stream_id_i(d.stream),
                                                  r.emit.frame_sequence(d.stream),
                                                  rseq));
          rin.emit.header_left <= header_beats_c-1;
          rin.emit.has_data <= d.length /= 0;
          for i in stream_index_t
          loop
            if i = d.stream then
              rin.emit.frame_sequence(i) <= r.emit.frame_sequence(i) + 1;
              if d.last then
                rin.emit.record_sequence(i) <= rseq + 1;
              else
                rin.emit.record_sequence(i) <= rseq;
              end if;
            end if;
          end loop;
          rin.emit.state <= EMIT_HEADER;
        end if;

      when EMIT_HEADER =>
        if is_ready(out_config_c, out_i) then
          rin.emit.header <= r.emit.header(w_c to avtp_ef_header_length_c-1) & header_pad_c;
          if r.emit.header_left /= 0 then
            rin.emit.header_left <= r.emit.header_left - 1;
          elsif r.emit.has_data then
            rin.emit.state <= EMIT_DATA;
          else
            rin.emit.state <= EMIT_IDLE;
          end if;
        end if;

      when EMIT_DATA =>
        if is_valid(data_cfg_c, data_r_m)
          and is_last(data_cfg_c, data_r_m)
          and is_ready(out_config_c, out_i) then
          rin.emit.state <= EMIT_IDLE;
        end if;
    end case;
  end process;

  moore: process(r) is
  begin
    desc_r_s <= accept(desc_cfg_c, r.emit.state = EMIT_IDLE);
  end process;

  mealy: process(r, in_i, data_w_s, desc_w_s, timestamp_i, drop_i, data_r_m, out_i) is
    variable fc: frag_comb_t;
  begin
    fc := frag_comb(r.frag, in_i(r.frag.elected),
                    is_ready(data_cfg_c, data_w_s),
                    is_ready(desc_cfg_c, desc_w_s),
                    timestamp_i, drop_i(r.frag.elected));

    for i in in_o'range
    loop
      in_o(i) <= accept(in_config_c, fc.in_ready and i = r.frag.elected);
    end loop;
    data_w_m <= transfer(data_cfg_c,
                         bytes => bytes(in_config_c, in_i(r.frag.elected)),
                         keep => keep(in_config_c, in_i(r.frag.elected)),
                         valid => fc.data_valid,
                         last => fc.data_last);
    desc_w_m <= transfer(desc_cfg_c,
                         bytes => desc_pack(fc.desc),
                         valid => fc.desc_valid);

    out_o <= transfer_defaults(out_config_c);
    data_r_s <= accept(data_cfg_c, false);

    case r.emit.state is
      when EMIT_RESET | EMIT_IDLE =>
        null;

      when EMIT_HEADER =>
        out_o <= transfer(out_config_c,
                          bytes => r.emit.header(0 to w_c-1),
                          last => r.emit.header_left = 0 and not r.emit.has_data);

      when EMIT_DATA =>
        out_o <= transfer(out_config_c,
                          bytes => bytes(data_cfg_c, data_r_m),
                          keep => keep(data_cfg_c, data_r_m),
                          valid => is_valid(data_cfg_c, data_r_m),
                          last => is_last(data_cfg_c, data_r_m));
        data_r_s <= accept(data_cfg_c, is_ready(out_config_c, out_i));
    end case;
  end process;

  data_fifo: nsl_amba.stream_fifo.axi4_stream_fifo
    generic map(
      config_c => data_cfg_c,
      depth_c => data_depth_c,
      clock_count_c => 1
      )
    port map(
      clock_i(0) => clock_i,
      reset_n_i => reset_n_i,

      in_i => data_w_m,
      in_o => data_w_s,

      out_o => data_r_m,
      out_i => data_r_s
      );

  desc_fifo: nsl_amba.stream_fifo.axi4_stream_fifo
    generic map(
      config_c => desc_cfg_c,
      depth_c => 4,
      clock_count_c => 1
      )
    port map(
      clock_i(0) => clock_i,
      reset_n_i => reset_n_i,

      in_i => desc_w_m,
      in_o => desc_w_s,

      out_o => desc_r_m,
      out_i => desc_r_s
      );

end architecture;
