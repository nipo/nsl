library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_avtp, nsl_data, nsl_logic, nsl_pcapng, nsl_time;
use nsl_amba.axi4_stream.all;
use nsl_avtp.avtp.all;
use nsl_data.bytestream.all;
use nsl_logic.bool.all;
use nsl_pcapng.pcapng.all;
use nsl_time.timestamp.all;

entity ef_stream_listener is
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
end entity;

-- Frames are handled one at a time: header collection, stream id
-- lookup, decision (reads the track state), prefix emission (abort
-- and/or fragment), payload forwarding, then state write-back.
--
-- Track state is read in ST_DECIDE and written back in ST_COMMIT
-- only, at the index held in r.track, so that the track array can
-- become a RAM.  Since a truncated frame is only detected during
-- payload forwarding, the decision prepares both the state to commit
-- on success (r.cur) and the record sequence accounting to commit if
-- the fragment turns out short (r.fail_*).
architecture beh of ef_stream_listener is

  constant w_c : natural := in_config_c.data_width;
  constant header_beats_c : natural := avtp_ef_header_length_c / w_c;
  constant prefix_beats_c : natural := pcapng_fragment_header_length_c / w_c;
  constant prefix_pad_c : byte_string(0 to w_c-1) := (others => dontcare_byte_c);

  subtype track_t is natural range 0 to track_count_c-1;

  type track_state_t is
  record
    -- Expected frame sequence is known
    fseq_valid: boolean;
    expected_fseq: unsigned(15 downto 0);
    -- A record is open, with record sequence open_rseq
    is_open: boolean;
    open_rseq: unsigned(31 downto 0);
    -- Record sequence following the last delivered record, or
    -- record sequence of the first record seen after reset.
    rseq_valid: boolean;
    next_rseq: unsigned(31 downto 0);
  end record;

  constant track_state_init_c : track_state_t := (
    fseq_valid => false,
    expected_fseq => (others => '0'),
    is_open => false,
    open_rseq => (others => '0'),
    rseq_valid => false,
    next_rseq => (others => '0')
    );

  type track_state_vector is array(track_t) of track_state_t;

  type state_t is (
    ST_RESET,
    ST_HEADER,
    ST_LOOKUP,
    ST_DECIDE,
    ST_ABORT,
    ST_PREFIX,
    ST_PAYLOAD,
    ST_DRAIN,
    ST_COMMIT
    );

  type regs_t is
  record
    state: state_t;

    header: avtp_ef_header_bytes_t;
    header_left: natural range 0 to header_beats_c-1;
    -- Input frame ended with its header
    frame_ended: boolean;
    hdr: avtp_ef_header_t;

    track: track_t;
    track_found: boolean;
    tracks: track_state_vector;

    commit: boolean;
    cur: track_state_t;
    fail_rseq_valid: boolean;
    fail_next_rseq: unsigned(31 downto 0);

    -- Fragment to emit after the abort, if any
    emit: boolean;
    frag: pcapng_fragment_header_t;
    prefix: pcapng_fragment_header_bytes_t;
    prefix_left: natural range 0 to prefix_beats_c-1;
    remaining: unsigned(15 downto 0);

    unknown: boolean;
    disc: boolean;
  end record;

  signal r, rin: regs_t;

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

  function abort_prefix(track: track_t) return pcapng_fragment_header_bytes_t
  is
    variable h: pcapng_fragment_header_t := pcapng_fragment_header_null_c;
  begin
    h.track := to_unsigned(track, h.track'length);
    h.abort := true;
    return to_bytes(h);
  end function;

  -- Prefix of an accepted fragment, given the track state before
  -- this fragment.
  function fragment_header(track: track_t;
                           h: avtp_ef_header_t;
                           st: track_state_t) return pcapng_fragment_header_t
  is
    variable ret: pcapng_fragment_header_t := pcapng_fragment_header_null_c;
    variable gap: unsigned(31 downto 0);
  begin
    ret.track := to_unsigned(track, ret.track'length);
    ret.first := h.first;
    ret.last := h.last;
    ret.length := h.length;
    if h.first and st.rseq_valid then
      gap := h.record_sequence - st.next_rseq;
      -- A record sequence going backwards is a talker restart
      if gap(gap'left) = '0' then
        ret.drop_count := gap;
      end if;
    end if;
    if h.first and h.tv then
      ret.timestamp := h.timestamp;
    end if;
    return ret;
  end function;

  function payload_keep(m: master_t; remaining: unsigned) return std_ulogic_vector
  is
    variable ret: std_ulogic_vector(0 to w_c-1);
  begin
    for i in ret'range
    loop
      if in_config_c.has_keep then
        ret(i) := m.keep(i);
      else
        ret(i) := '1';
      end if;
      if remaining <= i then
        ret(i) := '0';
      end if;
    end loop;
    return ret;
  end function;

begin

  assert w_c = out_config_c.data_width
    report "Input and output data widths must match"
    severity failure;
  assert w_c = 1 or w_c = 2 or w_c = 4
    report "Data width must divide 4"
    severity failure;
  assert track_count_c <= 2**16
    report "Track number does not fit fragment prefix"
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
      r.state <= ST_RESET;
      r.track <= 0;
      r.unknown <= false;
      r.disc <= false;
    end if;
  end process;

  transition: process(r, in_i, out_i, stream_id_i) is
    variable h: avtp_ef_header_t;
    variable st: track_state_t;
    variable fseq_bad, still_open, short, rseq_bad: boolean;
    variable accept_first, accept_cont, emit, need_abort: boolean;
    variable fail_rseq_valid: boolean;
    variable fail_next_rseq: unsigned(31 downto 0);
    variable n: natural range 0 to w_c;
    variable frag: pcapng_fragment_header_t;
  begin
    rin <= r;

    rin.unknown <= false;
    rin.disc <= false;

    case r.state is
      when ST_RESET =>
        rin.tracks(r.track) <= track_state_init_c;
        rin.header_left <= header_beats_c-1;
        if r.track = track_count_c-1 then
          rin.state <= ST_HEADER;
        else
          rin.track <= r.track + 1;
        end if;

      when ST_HEADER =>
        if is_valid(in_config_c, in_i) then
          rin.header <= r.header(w_c to avtp_ef_header_length_c-1) & bytes(in_config_c, in_i);
          if is_last(in_config_c, in_i) then
            if r.header_left = 0 and beat_bytes(in_config_c, in_i) = w_c then
              rin.frame_ended <= true;
              rin.state <= ST_LOOKUP;
            else
              rin.unknown <= true;
              rin.header_left <= header_beats_c-1;
            end if;
          elsif r.header_left = 0 then
            rin.frame_ended <= false;
            rin.state <= ST_LOOKUP;
          else
            rin.header_left <= r.header_left - 1;
          end if;
        end if;

      when ST_LOOKUP =>
        h := avtp_ef_header_from_bytes(r.header);
        rin.hdr <= h;
        rin.track_found <= false;
        for i in track_count_c-1 downto 0
        loop
          if stream_id_i(i) = h.stream_id then
            rin.track <= i;
            rin.track_found <= is_valid(h);
          end if;
        end loop;
        rin.state <= ST_DECIDE;

      when ST_DECIDE =>
        st := r.tracks(r.track);
        fseq_bad := st.fseq_valid and r.hdr.frame_sequence /= st.expected_fseq;
        still_open := st.is_open and not fseq_bad;
        short := r.frame_ended and r.hdr.length /= 0;
        rseq_bad := not r.hdr.first and still_open
                    and r.hdr.record_sequence /= st.open_rseq;
        accept_first := r.hdr.first and not short;
        accept_cont := not r.hdr.first and still_open and not rseq_bad and not short;
        emit := accept_first or accept_cont;
        need_abort := st.is_open and not accept_cont;
        fail_rseq_valid := st.rseq_valid or accept_first;
        frag := fragment_header(r.track, r.hdr, st);
        if accept_first and not st.rseq_valid then
          fail_next_rseq := r.hdr.record_sequence;
        else
          fail_next_rseq := st.next_rseq;
        end if;

        rin.commit <= r.track_found;
        rin.emit <= emit;
        rin.remaining <= r.hdr.length;
        rin.prefix_left <= prefix_beats_c-1;

        rin.cur.fseq_valid <= true;
        rin.cur.expected_fseq <= r.hdr.frame_sequence + 1;
        rin.cur.is_open <= emit and not r.hdr.last;
        rin.cur.open_rseq <= st.open_rseq;
        if accept_first then
          rin.cur.open_rseq <= r.hdr.record_sequence;
        end if;
        rin.fail_rseq_valid <= fail_rseq_valid;
        rin.fail_next_rseq <= fail_next_rseq;
        rin.cur.rseq_valid <= fail_rseq_valid;
        rin.cur.next_rseq <= fail_next_rseq;
        if accept_first and r.hdr.last then
          rin.cur.rseq_valid <= true;
          rin.cur.next_rseq <= r.hdr.record_sequence + 1;
        elsif accept_cont and r.hdr.last then
          rin.cur.rseq_valid <= true;
          rin.cur.next_rseq <= st.open_rseq + 1;
        end if;

        rin.frag <= frag;

        if not r.track_found then
          rin.unknown <= true;
          rin.emit <= false;
          if r.frame_ended then
            rin.state <= ST_COMMIT;
          else
            rin.state <= ST_DRAIN;
          end if;
        else
          rin.disc <= fseq_bad or rseq_bad or (r.hdr.first and still_open) or short;
          if need_abort then
            rin.prefix <= abort_prefix(r.track);
            rin.state <= ST_ABORT;
          elsif emit then
            rin.prefix <= to_bytes(frag);
            rin.state <= ST_PREFIX;
          elsif r.frame_ended then
            rin.state <= ST_COMMIT;
          else
            rin.state <= ST_DRAIN;
          end if;
        end if;

      when ST_ABORT =>
        if is_ready(out_config_c, out_i) then
          rin.prefix <= r.prefix(w_c to pcapng_fragment_header_length_c-1) & prefix_pad_c;
          if r.prefix_left /= 0 then
            rin.prefix_left <= r.prefix_left - 1;
          elsif r.emit then
            rin.prefix <= to_bytes(r.frag);
            rin.prefix_left <= prefix_beats_c-1;
            rin.state <= ST_PREFIX;
          elsif r.frame_ended then
            rin.state <= ST_COMMIT;
          else
            rin.state <= ST_DRAIN;
          end if;
        end if;

      when ST_PREFIX =>
        if is_ready(out_config_c, out_i) then
          rin.prefix <= r.prefix(w_c to pcapng_fragment_header_length_c-1) & prefix_pad_c;
          if r.prefix_left /= 0 then
            rin.prefix_left <= r.prefix_left - 1;
          elsif r.remaining /= 0 then
            rin.state <= ST_PAYLOAD;
          elsif r.frame_ended then
            rin.state <= ST_COMMIT;
          else
            rin.state <= ST_DRAIN;
          end if;
        end if;

      when ST_PAYLOAD =>
        if is_valid(in_config_c, in_i) and is_ready(out_config_c, out_i) then
          n := beat_bytes(in_config_c, in_i);
          rin.remaining <= r.remaining - w_c;
          if r.remaining <= n then
            if is_last(in_config_c, in_i) then
              rin.state <= ST_COMMIT;
            else
              rin.state <= ST_DRAIN;
            end if;
          elsif is_last(in_config_c, in_i) then
            rin.disc <= true;
            rin.cur.is_open <= false;
            rin.cur.rseq_valid <= r.fail_rseq_valid;
            rin.cur.next_rseq <= r.fail_next_rseq;
            rin.prefix <= abort_prefix(r.track);
            rin.prefix_left <= prefix_beats_c-1;
            rin.emit <= false;
            rin.frame_ended <= true;
            rin.state <= ST_ABORT;
          end if;
        end if;

      when ST_DRAIN =>
        if is_valid(in_config_c, in_i) and is_last(in_config_c, in_i) then
          rin.state <= ST_COMMIT;
        end if;

      when ST_COMMIT =>
        if r.commit then
          rin.tracks(r.track) <= r.cur;
        end if;
        rin.header_left <= header_beats_c-1;
        rin.state <= ST_HEADER;
    end case;
  end process;

  moore: process(r) is
  begin
    unknown_o <= to_logic(r.unknown);
    discontinuity_o <= to_logic(r.disc);
  end process;

  mealy: process(r, in_i, out_i) is
  begin
    in_o <= accept(in_config_c, false);
    out_o <= transfer_defaults(out_config_c);

    case r.state is
      when ST_RESET | ST_LOOKUP | ST_DECIDE | ST_COMMIT =>
        null;

      when ST_HEADER | ST_DRAIN =>
        in_o <= accept(in_config_c, true);

      when ST_ABORT =>
        out_o <= transfer(out_config_c,
                          bytes => r.prefix(0 to w_c-1),
                          last => r.prefix_left = 0);

      when ST_PREFIX =>
        out_o <= transfer(out_config_c,
                          bytes => r.prefix(0 to w_c-1),
                          last => r.prefix_left = 0 and r.remaining = 0);

      when ST_PAYLOAD =>
        out_o <= transfer(out_config_c,
                          bytes => bytes(in_config_c, in_i),
                          keep => payload_keep(in_i, r.remaining),
                          valid => is_valid(in_config_c, in_i),
                          last => is_last(in_config_c, in_i) or r.remaining <= w_c);
        in_o <= accept(in_config_c, is_ready(out_config_c, out_i));
    end case;
  end process;

end architecture;
