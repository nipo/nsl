library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_data, nsl_pcapng;
use nsl_data.bytestream.all;
use nsl_data.endian.all;
use nsl_pcapng.pcapng.all;
use nsl_pcapng.ring_writer_priv.all;

-- Fragment processing side of ring_writer.
--
-- One fragment is handled at a time.  Its prefix is gathered,
-- then the context of its track (pointers, lengths, open/drop state,
-- timestamp, drop counts) is loaded in working registers, the fragment
-- is processed, and the context is stored back.  Contexts are only
-- accessed at fragment boundaries, by track index, so that they could
-- live in a memory.
--
-- Bytes to write (payload, block trailers, back-filled headers,
-- padding blocks) go through an assembler that places them on AXI byte
-- lanes at the write pointer and forms bursts.  A beat is pushed to
-- the beat fifo once complete, or when flushed.  A burst is closed
-- when it reaches the maximum length, a burst window end (no 4 kB
-- crossing), the ring end, or on flush; its descriptor is then pushed
-- to the descriptor fifo, after all its beats, so the AXI engine never
-- waits for a beat of a burst it started.  Beat fifo must hold at
-- least a burst.
--
-- A record is written from 28 bytes after its start: payload as it
-- comes, then on its last fragment, padding, options and trailer.
-- The assembler is then flushed, rewound to record start, and the
-- header is written.  The last descriptor of the header carries the
-- commit of the block.
--
-- Free space is tracked from the limit (release pointer + ring size)
-- in a register loaded when a fragment starts, decremented as bytes
-- are written, and recomputed while waiting for space.
--
-- Record timestamp is converted to nanoseconds by a three-stage
-- pipeline started when a first fragment prefix is decoded; it is done
-- before the header is written.
entity ring_writer_frontend is
  generic(
    in_config_c : nsl_amba.axi4_stream.config_t;
    axi_config_c : nsl_amba.axi4_mm.config_t;
    track_count_c : positive;
    alignment_l2_c : natural;
    pen_c : natural
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;

    in_i : in nsl_amba.axi4_stream.master_t;
    in_o : out nsl_amba.axi4_stream.slave_t;

    enable_i : in std_ulogic;
    start_i : in std_ulogic;
    config_i : in track_config_vector(0 to track_count_c-1);
    status_o : out track_status_vector(0 to track_count_c-1);
    event_o : out event_t;
    idle_o : out std_ulogic;
    pushed_o : out unsigned(7 downto 0);

    beat_o : out std_ulogic_vector(beat_width(2**axi_config_c.data_bus_width_l2)-1 downto 0);
    beat_valid_o : out std_ulogic;
    beat_ready_i : in std_ulogic;

    desc_o : out std_ulogic_vector(desc_width(axi_config_c.address_width)-1 downto 0);
    desc_valid_o : out std_ulogic;
    desc_ready_i : in std_ulogic
    );
end entity;

architecture beh of ring_writer_frontend is

  constant iw_c : natural := in_config_c.data_width;
  constant bus_l2_c : natural := axi_config_c.data_bus_width_l2;
  constant aw_c : natural := 2**bus_l2_c;
  constant hdr_beats_c : natural := pcapng_fragment_header_length_c / iw_c;
  constant burst_beats_l2_c : natural := burst_beats_l2(axi_config_c);
  constant burst_beats_c : natural := 2**burst_beats_l2_c;
  constant window_l2_c : natural := burst_beats_l2_c + bus_l2_c;
  constant gap_w_c : natural := alignment_l2_c + 1;
  constant ns_per_s_c : unsigned(29 downto 0) := to_unsigned(1000000000, 30);

  subtype drop_t is unsigned(39 downto 0);
  subtype lane_t is unsigned(bus_l2_c-1 downto 0);
  subtype n_t is natural range 0 to aw_c;
  subtype chunk_t is byte_string(0 to aw_c-1);
  subtype strb_t is std_ulogic_vector(0 to aw_c-1);

  type ctx_t is
  record
    wp: ptr_t;
    rs: ptr_t;
    len: unsigned(31 downto 0);
    is_open: boolean;
    discard: boolean;
    ts: unsigned(63 downto 0);
    -- Drop count to report for the open record
    rec_drop: drop_t;
    -- Records lost by the writer since the last written record
    wdrop: drop_t;
  end record;

  type ctx_vector is array(natural range <>) of ctx_t;

  constant ctx_reset_c : ctx_t := (
    wp => (others => '0'),
    rs => (others => '0'),
    len => (others => '0'),
    is_open => false,
    discard => false,
    ts => (others => '0'),
    rec_drop => (others => '0'),
    wdrop => (others => '0'));

  -- Fragment prefix, decoded
  type frag_t is
  record
    track_valid: boolean;
    first: boolean;
    last: boolean;
    abort: boolean;
    drop_count: unsigned(31 downto 0);
  end record;

  type asm_t is
  record
    data: chunk_t;
    strb: strb_t;
    -- Burst has beats pushed, no descriptor yet
    burst_open: boolean;
    len_m1: unsigned(7 downto 0);
    addr: addr_t;
    -- Address of the beat being assembled
    beat_abs: addr_t;
  end record;

  type beat_t is
  record
    valid: boolean;
    data: chunk_t;
    strb: strb_t;
  end record;

  type asm_result_t is
  record
    asm: asm_t;
    beat: beat_t;
    desc: desc_t;
  end record;

  type state_t is (
    ST_RESET,
    ST_HEADER,
    ST_DECODE,
    ST_START,
    ST_HDRCHK,
    ST_RESPACE,
    ST_ABS,
    ST_PAYLOAD,
    ST_DISCARD,
    ST_DISC_END,
    ST_END0,
    ST_END1,
    ST_END_CHECK,
    ST_EMIT,
    ST_FLUSH,
    ST_HABS,
    ST_FIN,
    ST_STORE,
    ST_CUT0,
    ST_CUT1,
    ST_CUT2,
    ST_CUT3,
    ST_CUT4,
    ST_MARKER,
    ST_EMPTY_CHECK,
    ST_MALF
    );

  type seq_t is (
    SEQ_TAIL,
    SEQ_HEAD,
    SEQ_PAD
    );

  type regs_t is
  record
    state: state_t;
    -- Where ST_RESPACE, ST_ABS, ST_EMIT and ST_FLUSH go next
    resume: state_t;
    resume2: state_t;
    enable: boolean;

    hdr: pcapng_fragment_header_bytes_t;
    hdr_cnt: natural range 0 to hdr_beats_c-1;
    -- Frame ended with the beat completing the prefix
    frame_end: boolean;
    -- Fragment is not attached to a track context
    no_ctx: boolean;
    frag: frag_t;
    -- Payload bytes still expected according to the prefix
    frag_left: unsigned(16 downto 0);
    -- Payload length differs from the prefix length
    malformed: boolean;
    -- Malformed fragment action applied
    handled: boolean;

    ti: track_t;
    cur: ctx_t;
    ctx: ctx_vector(0 to track_count_c-1);
    space: ptr_t;

    cut_issued: std_ulogic_vector(0 to track_count_c-1);
    cut_valid: boolean;
    cut_track: track_t;
    prefer_input: boolean;
    gap: unsigned(gap_w_c-1 downto 0);
    fill: unsigned(gap_w_c-1 downto 0);
    -- fill is at least a beat
    fill_big: boolean;

    -- Record end
    plen: unsigned(31 downto 0);
    total: unsigned(31 downto 0);
    pad: unsigned(1 downto 0);
    drop_nz: boolean;
    tail: unsigned(4 downto 0);
    end_wp: ptr_t;

    seq: seq_t;
    idx: natural range 0 to 7;

    -- Commit attached to the next flush
    flush_commit: boolean;
    flush_epb: boolean;
    flush_cut: boolean;

    asm: asm_t;
    bo: beat_t;
    do: desc_t;
    do_valid: boolean;
    pushed: unsigned(7 downto 0);

    -- Timestamp pipeline
    ts_v: std_ulogic_vector(1 to 3);
    ts_hi: unsigned(45 downto 0);
    ts_lo: unsigned(45 downto 0);
    ts_ns1: unsigned(29 downto 0);
    ts_sum: unsigned(63 downto 0);
    ts_ns2: unsigned(29 downto 0);

    ev: event_t;
  end record;

  signal r, rin: regs_t;

  function lanes_ge(lane : lane_t) return strb_t is
    variable ret : strb_t;
  begin
    for j in ret'range
    loop
      if j >= to_integer(lane) then
        ret(j) := '1';
      else
        ret(j) := '0';
      end if;
    end loop;
    return ret;
  end function;

  -- Lanes lane to lane + n - 1, modulo bus width
  function lanes_rot(lane : lane_t; n : n_t) return strb_t is
    variable therm, ret : strb_t;
  begin
    for k in therm'range
    loop
      if k < n then
        therm(k) := '1';
      else
        therm(k) := '0';
      end if;
    end loop;
    for j in ret'range
    loop
      ret(j) := therm(to_integer(to_unsigned(j, bus_l2_c) - lane));
    end loop;
    return ret;
  end function;

  -- Lane j takes chunk byte j - lane, modulo bus width
  function rotate(chunk : chunk_t; lane : lane_t) return chunk_t is
    variable ret : chunk_t;
  begin
    for j in ret'range
    loop
      ret(j) := chunk(to_integer(to_unsigned(j, bus_l2_c) - lane));
    end loop;
    return ret;
  end function;

  function all_ones(v : unsigned) return boolean is
  begin
    return v = (v'range => '1');
  end function;

  function any(v : strb_t) return boolean is
  begin
    return v /= (v'range => '0');
  end function;

  function lane_of(wp : ptr_t) return lane_t is
  begin
    if bus_l2_c = 0 then
      return (others => '0');
    end if;
    return wp(bus_l2_c-1 downto 0);
  end function;

  function lane_mask_c return ptr_t is
  begin
    return to_unsigned(aw_c - 1, 32);
  end function;

  -- Assembler: place n bytes of chunk at the write pointer
  function asm_push(a : asm_t; wp : ptr_t; cfg : track_config_t;
                    chunk : chunk_t; n : n_t) return asm_result_t
  is
    variable ret : asm_result_t;
    variable lane : lane_t;
    variable rot : chunk_t;
    variable m, cur_m, next_m : strb_t;
    variable merged : chunk_t;
    variable complete, ring_end, window_end, full : boolean;
  begin
    lane := lane_of(wp);
    rot := rotate(chunk, lane);
    m := lanes_rot(lane, n);
    cur_m := m and lanes_ge(lane);
    next_m := m and not lanes_ge(lane);
    complete := m(aw_c-1) = '1';
    ring_end := all_ones(((wp or lane_mask_c) and cfg.ring_mask) or not cfg.ring_mask);
    window_end := all_ones(a.beat_abs(window_l2_c-1 downto bus_l2_c));
    full := (a.burst_open and a.len_m1 = burst_beats_c-2) or (not a.burst_open and burst_beats_c = 1);

    for j in merged'range
    loop
      if cur_m(j) = '1' then
        merged(j) := rot(j);
      else
        merged(j) := a.data(j);
      end if;
    end loop;

    ret.asm := a;
    ret.beat.valid := false;
    ret.beat.data := merged;
    ret.beat.strb := a.strb or cur_m;
    ret.desc := desc_none_c;

    if not complete then
      ret.asm.data := merged;
      ret.asm.strb := a.strb or cur_m;
    else
      ret.beat.valid := true;
      ret.asm.data := rot;
      ret.asm.strb := next_m;
      if ring_end then
        ret.asm.beat_abs := cfg.base;
      else
        ret.asm.beat_abs := a.beat_abs + aw_c;
      end if;

      if ring_end or window_end or full then
        ret.asm.burst_open := false;
        ret.desc.burst := true;
        if a.burst_open then
          ret.desc.addr := a.addr;
          ret.desc.len_m1 := a.len_m1 + 1;
        else
          ret.desc.addr := a.beat_abs;
          ret.desc.len_m1 := (others => '0');
        end if;
      else
        ret.asm.burst_open := true;
        if a.burst_open then
          ret.asm.len_m1 := a.len_m1 + 1;
        else
          ret.asm.addr := a.beat_abs;
          ret.asm.len_m1 := (others => '0');
        end if;
      end if;
    end if;

    return ret;
  end function;

  -- Assembler: close the beat and burst in progress.  If commit is
  -- set, the last descriptor carries it, a marker descriptor is
  -- emitted if there is nothing to write.
  function asm_flush(a : asm_t; commit, epb, cut : boolean;
                     track : track_t; ptr : ptr_t) return asm_result_t
  is
    variable ret : asm_result_t;
  begin
    ret.asm := a;
    ret.asm.strb := (others => '0');
    ret.asm.burst_open := false;
    ret.beat.valid := any(a.strb);
    ret.beat.data := a.data;
    ret.beat.strb := a.strb;
    ret.desc := desc_none_c;
    ret.desc.commit := commit;
    ret.desc.epb := epb;
    ret.desc.cut := cut;
    ret.desc.track := track;
    ret.desc.ptr := ptr;

    if any(a.strb) then
      ret.desc.burst := true;
      if a.burst_open then
        ret.desc.addr := a.addr;
        ret.desc.len_m1 := a.len_m1 + 1;
      else
        ret.desc.addr := a.beat_abs;
        ret.desc.len_m1 := (others => '0');
      end if;
    elsif a.burst_open then
      ret.desc.burst := true;
      ret.desc.addr := a.addr;
      ret.desc.len_m1 := a.len_m1;
    end if;

    return ret;
  end function;

  function asm_reset(a : asm_t; beat_abs : addr_t) return asm_t is
    variable ret : asm_t := a;
  begin
    ret.strb := (others => '0');
    ret.burst_open := false;
    ret.beat_abs := beat_abs;
    return ret;
  end function;

  function word_chunk(w : unsigned(31 downto 0)) return chunk_t is
    variable ret : chunk_t := (others => x"00");
  begin
    ret(0 to 3) := to_le(w);
    return ret;
  end function;

  function header_ready(r : regs_t) return boolean is
  begin
    return r.state = ST_HEADER
      and (r.hdr_cnt /= 0 or (r.enable and (not r.cut_valid or r.prefer_input)));
  end function;

  function outputs_free(r : regs_t; beat_ready, desc_ready : std_ulogic) return boolean is
  begin
    return (not r.bo.valid or beat_ready = '1')
      and (not r.do_valid or desc_ready = '1');
  end function;

  -- A payload beat may be taken this cycle
  function payload_ready(r : regs_t; beat_ready, desc_ready : std_ulogic) return boolean is
  begin
    return r.state = ST_PAYLOAD and outputs_free(r, beat_ready, desc_ready)
      and r.space >= iw_c;
  end function;

  -- Chunk and its length emitted by ST_EMIT
  procedure emit_chunk(r : in regs_t; chunk : out chunk_t; n : out n_t) is
    variable zero : chunk_t := (others => x"00");
  begin
    chunk := zero;
    n := 4;
    case r.seq is
      when SEQ_TAIL =>
        case r.idx is
          when 0 => n := to_integer(r.pad);
          when 1 =>
            chunk := word_chunk(to_unsigned(pcapng_opt_epb_dropcount_c + 8 * 65536, 32));
          when 2 => chunk := word_chunk(r.cur.rec_drop(31 downto 0));
          when 3 => chunk := word_chunk(resize(r.cur.rec_drop(39 downto 32), 32));
          when 4 => chunk := word_chunk(to_unsigned(pcapng_opt_endofopt_c, 32));
          when others => chunk := word_chunk(r.total);
        end case;

      when SEQ_HEAD =>
        case r.idx is
          when 0 => chunk := word_chunk(to_unsigned(pcapng_block_epb_c, 32));
          when 1 => chunk := word_chunk(r.total);
          when 2 => chunk := word_chunk(to_unsigned(r.ti, 32));
          when 3 => chunk := word_chunk(r.cur.ts(63 downto 32));
          when 4 => chunk := word_chunk(r.cur.ts(31 downto 0));
          when others => chunk := word_chunk(r.cur.len);
        end case;

      when SEQ_PAD =>
        case r.idx is
          when 0 => chunk := word_chunk(pcapng_block_custom_nocopy_c);
          when 1 => chunk := word_chunk(resize(r.gap, 32));
          when 2 => chunk := word_chunk(to_unsigned(pen_c, 32));
          when 3 => chunk := word_chunk(to_unsigned(pcapng_custom_padding_c, 32));
          when 4 =>
            if r.fill_big then
              n := aw_c;
            else
              n := to_integer(r.fill);
            end if;
          when others => chunk := word_chunk(resize(r.gap, 32));
        end case;
    end case;
  end procedure;

  -- Next index in ST_EMIT, 7 when done
  function emit_next(r : regs_t) return natural is
  begin
    case r.seq is
      when SEQ_TAIL =>
        if r.idx = 0 and not r.drop_nz then
          return 5;
        elsif r.idx = 5 then
          return 7;
        end if;
        return r.idx + 1;

      when SEQ_HEAD =>
        -- Original length is the captured length, written twice
        if r.idx = 6 then
          return 7;
        end if;
        return r.idx + 1;

      when SEQ_PAD =>
        if r.idx = 3 and r.fill = 0 then
          return 5;
        elsif r.idx = 4 and r.fill > aw_c then
          return 4;
        elsif r.idx = 4 then
          return 5;
        elsif r.idx = 5 then
          return 7;
        end if;
        return r.idx + 1;
    end case;
  end function;

  -- Lowest track with a cut to perform, track_count_c if none
  function cut_candidate(r : regs_t; cfg : track_config_vector) return natural is
  begin
    for t in 0 to track_count_c-1
    loop
      if cfg(t).cut_request and r.cut_issued(t) = '0'
        and not r.ctx(t).is_open and not r.ctx(t).discard then
        return t;
      end if;
    end loop;
    return track_count_c;
  end function;

  -- Bytes in a beat, packed from lane 0: a priority encoder on keep
  function keep_count(m : nsl_amba.axi4_stream.master_t) return n_t is
    constant keep : std_ulogic_vector(0 to iw_c-1) := nsl_amba.axi4_stream.keep(in_config_c, m);
  begin
    if not in_config_c.has_keep then
      return iw_c;
    end if;
    for i in iw_c-1 downto 0
    loop
      if keep(i) = '1' then
        return i + 1;
      end if;
    end loop;
    return 0;
  end function;

  function bool_bit(b : boolean) return std_ulogic is
  begin
    if b then
      return '1';
    end if;
    return '0';
  end function;

begin

  assert bus_l2_c >= 2
    report "ring_writer needs an AXI data bus of 32 bits or more"
    severity failure;

  assert iw_c >= 1 and iw_c <= aw_c and pcapng_fragment_header_length_c mod iw_c = 0
    report "ring_writer fragment stream width must divide 16 and be at most the AXI data width"
    severity failure;

  assert in_config_c.has_last
    report "ring_writer fragment stream needs last"
    severity failure;

  assert iw_c = 1 or in_config_c.has_keep
    report "ring_writer fragment stream needs keep when wider than a byte"
    severity failure;

  assert alignment_l2_c >= bus_l2_c and alignment_l2_c >= 5 and alignment_l2_c <= 30
    report "ring_writer alignment must be at least 32 bytes and the AXI data width"
    severity failure;

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;

    if reset_n_i = '0' then
      r.state <= ST_RESET;
      r.enable <= false;
      r.hdr_cnt <= 0;
      r.cut_valid <= false;
      r.prefer_input <= false;
      r.bo.valid <= false;
      r.do_valid <= false;
      r.pushed <= (others => '0');
      r.ts_v <= (others => '0');
      r.ev <= event_none_c;
    end if;
  end process;

  transition: process(r, in_i, enable_i, start_i, config_i,
                      beat_ready_i, desc_ready_i) is
    variable cfg : track_config_t;
    variable hdr : pcapng_fragment_header_t;
    variable in_valid, in_last : boolean;
    variable in_n : n_t;
    variable in_chunk : chunk_t;
    variable e_chunk : chunk_t;
    variable e_n : n_t;
    variable free : boolean;
    variable push_in, push_emit, flush : asm_result_t;
    variable cand : natural;
    variable bwp : ptr_t;
  begin
    rin <= r;

    cfg := config_i(r.ti);
    hdr := pcapng_fragment_header_from_bytes(r.hdr);
    in_valid := nsl_amba.axi4_stream.is_valid(in_config_c, in_i);
    in_last := nsl_amba.axi4_stream.is_last(in_config_c, in_i);
    in_n := keep_count(in_i);
    in_chunk := (others => x"00");
    in_chunk(0 to iw_c-1) := nsl_amba.axi4_stream.bytes(in_config_c, in_i);
    emit_chunk(r, e_chunk, e_n);
    free := outputs_free(r, beat_ready_i, desc_ready_i);
    push_in := asm_push(r.asm, r.cur.wp, cfg, in_chunk, in_n);
    push_emit := asm_push(r.asm, r.cur.wp, cfg, e_chunk, e_n);
    flush := asm_flush(r.asm, r.flush_commit, r.flush_epb, r.flush_cut, r.ti, r.end_wp);
    if r.cur.is_open then
      bwp := r.cur.rs;
    else
      bwp := r.cur.wp;
    end if;

    cand := cut_candidate(r, config_i);

    rin.enable <= enable_i = '1';
    rin.cut_valid <= cand < track_count_c and r.enable;
    if cand < track_count_c then
      rin.cut_track <= cand;
    end if;
    rin.ev <= event_none_c;
    rin.ev.track <= r.ti;

    for t in 0 to track_count_c-1
    loop
      if not config_i(t).cut_request then
        rin.cut_issued(t) <= '0';
      end if;
    end loop;

    -- Output registers
    if r.bo.valid and beat_ready_i = '1' then
      rin.bo.valid <= false;
    end if;
    if r.do_valid and desc_ready_i = '1' then
      rin.do_valid <= false;
      rin.pushed <= r.pushed + 1;
    end if;

    -- Timestamp pipeline, no cascaded adders: two products, their sum,
    -- then nanoseconds.
    rin.ts_v <= '0' & r.ts_v(1 to 2);
    rin.ts_hi <= hdr.timestamp.second(31 downto 16) * ns_per_s_c;
    rin.ts_lo <= hdr.timestamp.second(15 downto 0) * ns_per_s_c;
    rin.ts_ns1 <= hdr.timestamp.nanosecond;
    rin.ts_sum <= shift_left(resize(r.ts_hi, 64), 16) + resize(r.ts_lo, 64);
    rin.ts_ns2 <= r.ts_ns1;
    if r.ts_v(3) = '1' then
      rin.cur.ts <= r.ts_sum + resize(r.ts_ns2, 64);
    end if;

    case r.state is
      when ST_RESET =>
        rin.ctx <= (others => ctx_reset_c);
        rin.cut_issued <= (others => '0');
        rin.ti <= 0;
        rin.state <= ST_HEADER;

      when ST_HEADER =>
        if r.hdr_cnt = 0 and start_i = '1' then
          rin.ctx <= (others => ctx_reset_c);
          rin.cut_issued <= (others => '0');
        end if;

        if header_ready(r) then
          if in_valid then
            rin.hdr <= r.hdr(iw_c to r.hdr'right) & in_chunk(0 to iw_c-1);
            if r.hdr_cnt = hdr_beats_c-1 then
              rin.hdr_cnt <= 0;
              rin.frame_end <= in_last;
              rin.state <= ST_DECODE;
            elsif in_last then
              -- Shorter than the prefix
              rin.hdr_cnt <= 0;
              rin.ev.stray <= true;
            else
              rin.hdr_cnt <= r.hdr_cnt + 1;
            end if;
          end if;
        elsif r.hdr_cnt = 0 and r.enable and r.cut_valid then
          rin.ti <= r.cut_track;
          rin.state <= ST_CUT0;
        end if;

      when ST_DECODE =>
        rin.prefer_input <= false;
        rin.frag.track_valid <= hdr.track < track_count_c;
        rin.frag.first <= hdr.first;
        rin.frag.last <= hdr.last;
        rin.frag.abort <= hdr.abort;
        rin.frag.drop_count <= hdr.drop_count;
        rin.frag_left <= resize(hdr.length, 17);
        rin.malformed <= false;
        rin.handled <= false;
        rin.no_ctx <= true;
        if hdr.track < track_count_c then
          rin.ti <= to_integer(hdr.track);
          rin.cur <= r.ctx(to_integer(hdr.track));
          rin.no_ctx <= false;
          if hdr.first and not hdr.abort then
            rin.ts_v(1) <= '1';
          end if;
        end if;
        rin.state <= ST_START;

      when ST_START =>
        rin.resume2 <= ST_STORE;
        if r.no_ctx then
          rin.ev.stray <= true;
          if r.frame_end then
            rin.state <= ST_HEADER;
          else
            rin.state <= ST_DISCARD;
          end if;

        elsif r.frag.abort then
          if r.cur.is_open and not r.cur.discard then
            rin.ev.abort <= true;
            rin.cur.wp <= r.cur.rs;
          elsif not r.cur.is_open then
            rin.ev.stray <= true;
          end if;
          rin.cur.is_open <= false;
          rin.cur.discard <= false;
          if r.frame_end then
            rin.state <= ST_STORE;
          else
            rin.state <= ST_DISCARD;
          end if;

        elsif r.frag.first then
          if r.cur.is_open and not r.cur.discard then
            rin.ev.abort <= true;
          end if;
          rin.cur.rs <= bwp;
          rin.cur.wp <= bwp;
          rin.cur.len <= (others => '0');
          rin.cur.is_open <= true;
          rin.cur.discard <= false;
          rin.cur.rec_drop <= r.cur.wdrop + r.frag.drop_count;
          rin.space <= (cfg.limit - bwp) and cfg.ptr_mask;
          rin.state <= ST_HDRCHK;

        elsif not r.cur.is_open then
          rin.ev.stray <= true;
          rin.no_ctx <= true;
          if r.frame_end then
            rin.state <= ST_HEADER;
          else
            rin.state <= ST_DISCARD;
          end if;

        elsif r.cur.discard then
          if r.frame_end then
            rin.state <= ST_DISC_END;
          else
            rin.state <= ST_DISCARD;
          end if;

        else
          rin.space <= (cfg.limit - r.cur.wp) and cfg.ptr_mask;
          rin.state <= ST_ABS;
          if not r.frame_end then
            rin.resume <= ST_PAYLOAD;
          else
            rin.resume <= ST_EMPTY_CHECK;
          end if;
        end if;

      when ST_HDRCHK =>
        if r.space >= pcapng_epb_header_length_c then
          rin.cur.wp <= (r.cur.wp + pcapng_epb_header_length_c) and cfg.ptr_mask;
          rin.space <= r.space - pcapng_epb_header_length_c;
          rin.state <= ST_ABS;
          if not r.frame_end then
            rin.resume <= ST_PAYLOAD;
          else
            rin.resume <= ST_EMPTY_CHECK;
          end if;
        elsif cfg.drop_policy then
          rin.ev.drop <= true;
          rin.cur.discard <= true;
          if r.frame_end then
            rin.state <= ST_DISC_END;
          else
            rin.state <= ST_DISCARD;
          end if;
        else
          rin.resume <= ST_HDRCHK;
          rin.state <= ST_RESPACE;
        end if;

      when ST_RESPACE =>
        rin.space <= (cfg.limit - r.cur.wp) and cfg.ptr_mask;
        rin.state <= r.resume;

      when ST_ABS =>
        rin.asm <= asm_reset(r.asm, cfg.base + resize(r.cur.wp and cfg.ring_mask and not lane_mask_c, 64));
        rin.state <= r.resume;

      when ST_PAYLOAD =>
        if in_valid then
          if payload_ready(r, beat_ready_i, desc_ready_i)
            and (in_n > r.frag_left or (in_last and in_n /= r.frag_left)) then
            rin.frame_end <= in_last;
            rin.state <= ST_MALF;
          elsif payload_ready(r, beat_ready_i, desc_ready_i) then
            rin.frag_left <= r.frag_left - in_n;
            rin.asm <= push_in.asm;
            if push_in.beat.valid then
              rin.bo <= push_in.beat;
            end if;
            if push_in.desc.burst then
              rin.do <= push_in.desc;
              rin.do_valid <= true;
            end if;
            rin.cur.wp <= (r.cur.wp + in_n) and cfg.ptr_mask;
            rin.space <= r.space - in_n;
            rin.cur.len <= r.cur.len + in_n;
            if in_last then
              if r.frag.last then
                rin.state <= ST_END0;
              else
                rin.flush_commit <= false;
                rin.resume <= ST_STORE;
                rin.state <= ST_FLUSH;
              end if;
            end if;
          elsif r.space < iw_c then
            if cfg.drop_policy then
              rin.ev.drop <= true;
              rin.cur.discard <= true;
              rin.cur.wp <= r.cur.rs;
              rin.flush_commit <= false;
              rin.resume <= ST_DISCARD;
              rin.state <= ST_FLUSH;
            else
              rin.resume <= ST_PAYLOAD;
              rin.state <= ST_RESPACE;
            end if;
          end if;
        end if;

      when ST_DISCARD =>
        if in_valid then
          rin.frag_left <= r.frag_left - in_n;
          if in_n > r.frag_left or (in_last and in_n /= r.frag_left) then
            rin.malformed <= true;
          end if;
        end if;
        if in_valid and in_last then
          if r.no_ctx then
            rin.state <= ST_HEADER;
          else
            rin.state <= ST_DISC_END;
          end if;
        end if;

      when ST_DISC_END =>
        if not r.frag.abort and not r.handled and (r.malformed or r.frag_left /= 0) then
          -- Malformed fragment of a record being dropped
          rin.ev.stray <= true;
          rin.cur.is_open <= false;
          rin.cur.discard <= false;
        elsif r.frag.last and not r.frag.abort and r.cur.discard then
          -- The record was delivered complete to the writer, and lost
          rin.cur.wdrop <= r.cur.rec_drop + 1;
          rin.cur.is_open <= false;
          rin.cur.discard <= false;
        end if;
        rin.state <= ST_STORE;

      when ST_END0 =>
        rin.plen <= (r.cur.len + 3) and not to_unsigned(3, 32);
        rin.pad <= unsigned'("00") - r.cur.len(1 downto 0);
        rin.drop_nz <= r.cur.rec_drop /= 0;
        rin.state <= ST_END1;

      when ST_END1 =>
        if r.drop_nz then
          rin.total <= r.plen + 48;
          rin.tail <= resize(r.pad, 5) + 20;
        else
          rin.total <= r.plen + 32;
          rin.tail <= resize(r.pad, 5) + 4;
        end if;
        rin.state <= ST_END_CHECK;

      when ST_END_CHECK =>
        -- Padding (up to 3), options and trailer
        if r.space >= r.tail then
          rin.seq <= SEQ_TAIL;
          rin.idx <= 0;
          rin.flush_commit <= false;
          rin.resume2 <= ST_HABS;
          rin.state <= ST_EMIT;
        elsif cfg.drop_policy then
          rin.ev.drop <= true;
          rin.cur.wp <= r.cur.rs;
          rin.cur.is_open <= false;
          rin.cur.wdrop <= r.cur.rec_drop + 1;
          rin.flush_commit <= false;
          rin.resume <= ST_STORE;
          rin.state <= ST_FLUSH;
        else
          rin.resume <= ST_END_CHECK;
          rin.state <= ST_RESPACE;
        end if;

      when ST_EMIT =>
        if free then
          rin.asm <= push_emit.asm;
          if push_emit.beat.valid then
            rin.bo <= push_emit.beat;
          end if;
          if push_emit.desc.burst then
            rin.do <= push_emit.desc;
            rin.do_valid <= true;
          end if;
          rin.cur.wp <= (r.cur.wp + e_n) and cfg.ptr_mask;
          rin.space <= r.space - e_n;
          if r.seq = SEQ_PAD and r.idx = 4 then
            if r.fill_big then
              rin.fill <= r.fill - aw_c;
            else
              rin.fill <= (others => '0');
            end if;
            rin.fill_big <= r.fill >= 2 * aw_c;
          end if;
          if emit_next(r) = 7 then
            rin.state <= ST_FLUSH;
            rin.resume <= r.resume2;
          else
            rin.idx <= emit_next(r);
          end if;
        end if;

      when ST_FLUSH =>
        if free then
          rin.asm <= flush.asm;
          if flush.beat.valid then
            rin.bo <= flush.beat;
          end if;
          if flush.desc.burst or flush.desc.commit then
            rin.do <= flush.desc;
            rin.do_valid <= true;
          end if;
          rin.state <= r.resume;
        end if;

      when ST_HABS =>
        assert r.ts_v = "000"
          report "Timestamp conversion not done"
          severity failure;
        rin.end_wp <= r.cur.wp;
        rin.cur.wp <= r.cur.rs;
        rin.seq <= SEQ_HEAD;
        rin.idx <= 0;
        rin.flush_commit <= true;
        rin.flush_epb <= true;
        rin.flush_cut <= false;
        rin.asm <= asm_reset(r.asm, cfg.base + resize(r.cur.rs and cfg.ring_mask and not lane_mask_c, 64));
        rin.resume2 <= ST_FIN;
        rin.state <= ST_EMIT;

      when ST_FIN =>
        rin.cur.wp <= r.end_wp;
        rin.cur.is_open <= false;
        rin.cur.wdrop <= (others => '0');
        rin.state <= ST_STORE;

      when ST_STORE =>
        rin.ctx(r.ti) <= r.cur;
        rin.state <= ST_HEADER;

      when ST_CUT0 =>
        rin.cur <= r.ctx(r.ti);
        rin.state <= ST_CUT1;

      when ST_CUT1 =>
        if r.cur.is_open or r.cur.discard or not cfg.cut_request then
          rin.state <= ST_HEADER;
        else
          rin.gap <= resize(to_unsigned(0, alignment_l2_c) - r.cur.wp(alignment_l2_c-1 downto 0), gap_w_c);
          rin.space <= (cfg.limit - r.cur.wp) and cfg.ptr_mask;
          rin.state <= ST_CUT2;
        end if;

      when ST_CUT2 =>
        if r.gap /= 0 and r.gap < pcapng_padding_min_length_c then
          rin.gap(alignment_l2_c) <= '1';
        end if;
        rin.state <= ST_CUT3;

      when ST_CUT3 =>
        if r.gap = 0 then
          rin.end_wp <= r.cur.wp;
          rin.cut_issued(r.ti) <= '1';
          rin.state <= ST_MARKER;
        elsif r.space >= r.gap then
          rin.cut_issued(r.ti) <= '1';
          rin.fill <= r.gap - pcapng_padding_min_length_c;
          rin.end_wp <= (r.cur.wp + r.gap) and cfg.ptr_mask;
          rin.seq <= SEQ_PAD;
          rin.idx <= 0;
          rin.flush_commit <= true;
          rin.flush_epb <= false;
          rin.flush_cut <= true;
          rin.resume <= ST_EMIT;
          rin.resume2 <= ST_STORE;
          rin.state <= ST_CUT4;
        else
          rin.prefer_input <= true;
          rin.state <= ST_HEADER;
        end if;

      when ST_EMPTY_CHECK =>
        if r.frag_left /= 0 then
          rin.state <= ST_MALF;
        elsif r.frag.last then
          rin.state <= ST_END0;
        else
          rin.state <= ST_STORE;
        end if;

      when ST_MALF =>
        -- Fragment length differs from its prefix: the fragment is
        -- discarded, the record it belongs to aborted.
        rin.ev.stray <= true;
        if r.cur.is_open and not r.cur.discard then
          rin.ev.abort <= true;
        end if;
        rin.cur.wp <= r.cur.rs;
        rin.cur.is_open <= false;
        rin.cur.discard <= false;
        rin.handled <= true;
        rin.flush_commit <= false;
        if r.frame_end then
          rin.resume <= ST_STORE;
        else
          rin.resume <= ST_DISCARD;
        end if;
        rin.state <= ST_FLUSH;

      when ST_CUT4 =>
        rin.fill_big <= r.fill >= aw_c;
        rin.state <= ST_ABS;

      when ST_MARKER =>
        if not r.do_valid or desc_ready_i = '1' then
          rin.do <= asm_flush(r.asm, true, false, true, r.ti, r.end_wp).desc;
          rin.do_valid <= true;
          rin.state <= ST_HEADER;
        end if;
    end case;
  end process;

  moore: process(r) is
  begin
    beat_o <= beat_pack(r.bo.data, r.bo.strb);
    beat_valid_o <= bool_bit(r.bo.valid);
    desc_o <= desc_pack(r.do, axi_config_c.address_width);
    desc_valid_o <= bool_bit(r.do_valid);
    pushed_o <= r.pushed;
    event_o <= r.ev;
    idle_o <= bool_bit(r.state = ST_HEADER and r.hdr_cnt = 0 and not r.enable
                       and not r.bo.valid and not r.do_valid);

    for t in 0 to track_count_c-1
    loop
      status_o(t).is_open <= r.ctx(t).is_open;
      status_o(t).discard <= r.ctx(t).discard;
    end loop;
  end process;

  mealy: process(r, beat_ready_i, desc_ready_i) is
    variable ready : boolean;
  begin
    ready := header_ready(r)
             or payload_ready(r, beat_ready_i, desc_ready_i)
             or r.state = ST_DISCARD;
    in_o <= nsl_amba.axi4_stream.accept(in_config_c, ready);
  end process;

end architecture;
