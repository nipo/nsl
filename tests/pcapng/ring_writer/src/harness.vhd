library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_data, nsl_pcapng, nsl_time, nsl_simulation;
use nsl_data.binary_io.all;
use nsl_data.bytestream.all;
use nsl_data.endian.all;
use nsl_data.text.all;
use nsl_pcapng.pcapng.all;
use nsl_pcapng.ring.all;
use nsl_simulation.logging.all;

-- Every block the software model reads is also appended to
-- <name>.pcapng, behind a section header and one interface
-- description per track, so that the ring contents can be inspected
-- with pcapng tools.
--
-- One ring_writer against a bench memory model, driven by a stimulus
-- process sending fragments and a software model consuming and
-- checking blocks from memory.
--
-- The memory model accepts bursts with random ready patterns, applies
-- a burst to memory only when it sends its write response, after a
-- random delay, so that a block committed before its writes completed
-- reads back stale.  It fails on bursts crossing 4 kB, rings, or
-- writing in the area software did not release.
entity harness is
  generic(
    name_c : string;
    in_width_c : positive;
    axi_width_c : positive;
    max_length_c : positive;
    seed_c : natural
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;
    done_o : out std_ulogic
    );
end entity;

architecture beh of harness is

  constant in_cfg_c : nsl_amba.axi4_stream.config_t :=
    nsl_amba.axi4_stream.config(in_width_c, keep => in_width_c > 1, last => true);
  constant axi_cfg_c : nsl_amba.axi4_mm.config_t :=
    nsl_amba.axi4_mm.config(address_width => 32, data_bus_width => axi_width_c,
                            max_length => max_length_c, burst => true);
  constant apb_cfg_c : nsl_amba.apb.config_t :=
    nsl_amba.apb.config(address_width => 12, data_bus_width => 32);

  constant bus_bytes_c : natural := axi_width_c / 8;
  constant alignment_l2_c : natural := 8;
  constant track_count_c : natural := 3;
  constant mem_size_c : natural := 16#4000#;

  type nat_vector is array(natural range <>) of natural;
  type bool_vector is array(natural range <>) of boolean;
  constant base_c : nat_vector(0 to track_count_c-1) := (16#0100#, 16#0f00#, 16#2000#);
  constant size_l2_c : nat_vector(0 to track_count_c-1) := (9, 9, 10);

  subtype word_t is unsigned(31 downto 0);
  type word_vector is array(natural range <>) of word_t;

  signal in_m : nsl_amba.axi4_stream.master_t;
  signal in_s : nsl_amba.axi4_stream.slave_t;
  signal axi_m : nsl_amba.axi4_mm.master_t;
  signal axi_s : nsl_amba.axi4_mm.slave_t;
  signal apb_m : nsl_amba.apb.master_t;
  signal apb_s : nsl_amba.apb.slave_t;
  signal irq_s : std_ulogic;

  -- Area the memory model must not be written, per track: from release
  -- pointer to the last committed pointer software saw.
  signal prot_lo_s, prot_hi_s : word_vector(0 to track_count_c-1) := (others => (others => '0'));

  -- Scenario sequencing
  signal phase_s : natural := 0;
  signal stim_done_s : natural := 0;

  -- Memory contents, as visible once write responses are sent
  shared variable mem : byte_string(0 to mem_size_c-1) := (others => x"ee");

  -- Expected Enhanced Packet Blocks, per track
  type block_t;
  type block_ptr is access block_t;
  type block_t is
  record
    data: byte_stream;
    next_block: block_ptr;
  end record;

  type queue_t is
  record
    head: block_ptr;
    tail: block_ptr;
    count: natural;
  end record;

  type queue_vector is array(natural range <>) of queue_t;

  shared variable expected : queue_vector(0 to track_count_c-1) := (others => (null, null, 0));

  procedure q_put(t : natural; data : byte_string) is
    variable b : block_ptr;
  begin
    b := new block_t;
    b.data := new byte_string(0 to data'length-1);
    b.data.all := data;
    b.next_block := null;
    if expected(t).tail = null then
      expected(t).head := b;
    else
      expected(t).tail.next_block := b;
    end if;
    expected(t).tail := b;
    expected(t).count := expected(t).count + 1;
  end procedure;

  impure function q_count(t : natural) return natural is
  begin
    return expected(t).count;
  end function;

  impure function q_total return natural is
    variable ret : natural := 0;
  begin
    for t in 0 to track_count_c-1
    loop
      ret := ret + expected(t).count;
    end loop;
    return ret;
  end function;

  function ring_bytes(t : natural) return natural is
  begin
    return 2**size_l2_c(t);
  end function;

  function ptr_mod(t : natural; v : integer) return natural is
  begin
    return v mod (2 * ring_bytes(t));
  end function;

  impure function ring_byte(t : natural; ptr : natural) return byte is
  begin
    return mem(base_c(t) + (ptr mod ring_bytes(t)));
  end function;

  impure function ring_word(t : natural; ptr : natural) return word_t is
    variable b : byte_string(0 to 3);
  begin
    for i in b'range
    loop
      b(i) := ring_byte(t, ptr + i);
    end loop;
    return from_le(b);
  end function;

  function payload(seed, len : natural) return byte_string is
    variable ret : byte_string(0 to len-1);
  begin
    for i in ret'range
    loop
      ret(i) := to_byte((seed * 37 + i * 13 + i / 7) mod 256);
    end loop;
    return ret;
  end function;

  function ns_time(sec : word_t; ns : natural) return unsigned is
  begin
    return resize(sec * to_unsigned(1000000000, 30), 64) + to_unsigned(ns, 64);
  end function;

  function epb(track : natural; sec : word_t; ns : natural;
               data : byte_string; drop : unsigned) return byte_string
  is
    constant plen : natural := ((data'length + 3) / 4) * 4;
    constant zeros : byte_string(0 to plen - data'length - 1) := (others => x"00");
    constant ts : unsigned(63 downto 0) := ns_time(sec, ns);
    constant drop64 : unsigned(63 downto 0) := resize(drop, 64);
    function total return natural is
    begin
      if drop64 = 0 then
        return 32 + plen;
      end if;
      return 48 + plen;
    end function;
    constant head : byte_string := to_le(to_unsigned(pcapng_block_epb_c, 32))
                                   & to_le(to_unsigned(total, 32))
                                   & to_le(to_unsigned(track, 32))
                                   & to_le(ts(63 downto 32))
                                   & to_le(ts(31 downto 0))
                                   & to_le(to_unsigned(data'length, 32))
                                   & to_le(to_unsigned(data'length, 32));
  begin
    if drop64 = 0 then
      return head & data & zeros & to_le(to_unsigned(total, 32));
    end if;
    return head & data & zeros
      & from_hex("04000800") & to_le(drop64)
      & from_hex("00000000")
      & to_le(to_unsigned(total, 32));
  end function;

begin

  dut: nsl_pcapng.ring.ring_writer
    generic map(
      in_config_c => in_cfg_c,
      axi_config_c => axi_cfg_c,
      apb_config_c => apb_cfg_c,
      track_count_c => track_count_c,
      alignment_l2_c => alignment_l2_c
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_i,

      in_i => in_m,
      in_o => in_s,

      axi_o => axi_m,
      axi_i => axi_s,

      apb_i => apb_m,
      apb_o => apb_s,

      irq_o => irq_s
      );

  mem_model: process
    use nsl_amba.axi4_mm.all;

    constant max_beats_c : natural := 256;
    constant qdepth_c : natural := 4;

    type burst_t is
    record
      addr: natural;
      beats: natural;
      data: byte_string(0 to max_beats_c*8-1);
      strb: std_ulogic_vector(0 to max_beats_c*8-1);
      due: natural;
    end record;

    type burst_vector is array(0 to qdepth_c-1) of burst_t;

    variable bq : burst_vector;
    variable bq_rd, bq_wr, bq_cnt : natural := 0;
    variable cur : burst_t;
    variable in_burst : boolean := false;
    variable beat : natural;
    variable aw_rdy, w_rdy, b_vld : boolean := false;
    variable lfsr : unsigned(31 downto 0) := to_unsigned(seed_c * 7919 + 1, 32);
    variable cycle : natural := 0;
    variable a, track, off, d, span : natural;
    variable wb : byte_string(0 to bus_bytes_c-1);
    variable ws : std_ulogic_vector(0 to bus_bytes_c-1);
    variable found : boolean;

    impure function rnd(mask : natural) return natural is
    begin
      lfsr := lfsr(30 downto 0) & (lfsr(31) xor lfsr(21) xor lfsr(1) xor lfsr(0));
      return to_integer(lfsr(15 downto 0)) mod (mask + 1);
    end function;

  begin
    axi_s <= (aw => accept(axi_cfg_c, false),
              w => accept(axi_cfg_c, false),
              b => write_response_defaults(axi_cfg_c),
              ar => accept(axi_cfg_c, false),
              r => read_data_defaults(axi_cfg_c));

    wait until reset_n_i = '1';

    loop
      wait until rising_edge(clock_i);
      cycle := cycle + 1;

      assert not is_valid(axi_cfg_c, axi_m.ar)
        report name_c & ": read issued"
        severity failure;

      if b_vld and is_ready(axi_cfg_c, axi_m.b) then
        for i in 0 to bq(bq_rd).beats * bus_bytes_c - 1
        loop
          if bq(bq_rd).strb(i) = '1' then
            mem(bq(bq_rd).addr + i) := bq(bq_rd).data(i);
          end if;
        end loop;
        bq_rd := (bq_rd + 1) mod qdepth_c;
        bq_cnt := bq_cnt - 1;
      end if;

      if in_burst and w_rdy and is_valid(axi_cfg_c, axi_m.w) then
        wb := bytes(axi_cfg_c, axi_m.w);
        ws := strb(axi_cfg_c, axi_m.w);
        assert is_last(axi_cfg_c, axi_m.w) = (beat = cur.beats - 1)
          report name_c & ": bad wlast"
          severity failure;
        assert ws /= (ws'range => '0')
          report name_c & ": beat without strobe"
          severity failure;
        for i in 0 to bus_bytes_c-1
        loop
          cur.data(beat * bus_bytes_c + i) := wb(i);
          cur.strb(beat * bus_bytes_c + i) := ws(i);
          if ws(i) = '1' then
            a := cur.addr + beat * bus_bytes_c + i;
            for t in 0 to track_count_c-1
            loop
              if a >= base_c(t) and a < base_c(t) + ring_bytes(t) then
                off := a - base_c(t);
                d := (off - to_integer(prot_lo_s(t))) mod ring_bytes(t);
                span := (to_integer(prot_hi_s(t)) - to_integer(prot_lo_s(t))) mod (2 * ring_bytes(t));
                assert d >= span
                  report name_c & ": write to unreleased area, track " & to_string(t)
                  & " offset " & to_string(off)
                  severity failure;
              end if;
            end loop;
          end if;
        end loop;
        if beat = cur.beats - 1 then
          cur.due := cycle + rnd(15);
          bq(bq_wr) := cur;
          bq_wr := (bq_wr + 1) mod qdepth_c;
          bq_cnt := bq_cnt + 1;
          in_burst := false;
        end if;
        beat := beat + 1;
      end if;

      if aw_rdy and is_valid(axi_cfg_c, axi_m.aw) then
        cur.addr := to_integer(address(axi_cfg_c, axi_m.aw));
        cur.beats := to_integer(length_m1(axi_cfg_c, axi_m.aw, 8)) + 1;
        beat := 0;
        in_burst := true;
        assert burst(axi_cfg_c, axi_m.aw) = BURST_INCR
          report name_c & ": burst not INCR"
          severity failure;
        assert cur.addr mod bus_bytes_c = 0
          report name_c & ": unaligned burst"
          severity failure;
        assert cur.beats <= max_length_c and cur.beats <= 16
          report name_c & ": burst too long"
          severity failure;
        assert (cur.addr mod 4096) + cur.beats * bus_bytes_c <= 4096
          report name_c & ": burst crosses 4 kB"
          severity failure;
        found := false;
        for t in 0 to track_count_c-1
        loop
          if cur.addr >= base_c(t)
            and cur.addr + cur.beats * bus_bytes_c <= base_c(t) + ring_bytes(t) then
            found := true;
          end if;
        end loop;
        assert found
          report name_c & ": burst outside rings at " & to_string(cur.addr)
          severity failure;
      end if;

      wait until falling_edge(clock_i);

      aw_rdy := not in_burst and bq_cnt < qdepth_c and rnd(3) /= 0;
      w_rdy := in_burst and rnd(3) /= 0;
      b_vld := bq_cnt > 0 and cycle >= bq(bq_rd).due;

      axi_s.aw <= accept(axi_cfg_c, aw_rdy);
      axi_s.w <= accept(axi_cfg_c, w_rdy);
      axi_s.b <= write_response(axi_cfg_c, resp => RESP_OKAY, valid => b_vld);
    end loop;
  end process;

  stim: process
    use nsl_amba.axi4_stream.all;

    type int_vector is array(natural range <>) of integer;

    procedure frag(track : natural;
                   first, last, abort : boolean;
                   drop : natural;
                   sec : word_t; ns : natural;
                   data : byte_string;
                   length : integer := -1) is
      variable h : pcapng_fragment_header_t := pcapng_fragment_header_null_c;
    begin
      if length < 0 then
        h.length := to_unsigned(data'length, 16);
      else
        h.length := to_unsigned(length, 16);
      end if;
      h.track := to_unsigned(track, 16);
      h.first := first;
      h.last := last;
      h.abort := abort;
      h.drop_count := to_unsigned(drop, 32);
      h.timestamp.second := sec;
      h.timestamp.nanosecond := to_unsigned(ns, 30);
      packet_send(in_cfg_c, clock_i, in_s, in_m, to_bytes(h) & data);
    end procedure;

    -- One record of len bytes, split in fragments of the given sizes,
    -- the last fragment taking the rest.
    procedure rec(track, len, seed : natural;
                  sec : word_t; ns : natural;
                  fdrop : natural;
                  split : int_vector;
                  expect : boolean;
                  exp_drop : natural) is
      constant data : byte_string(0 to len-1) := payload(seed, len);
      variable pos, n : natural;
    begin
      if expect then
        q_put(track, epb(track, sec, ns, data, to_unsigned(exp_drop, 64)));
      end if;
      pos := 0;
      for i in split'range
      loop
        n := split(i);
        frag(track, i = split'left, false, false, fdrop, sec, ns, data(pos to pos + n - 1));
        pos := pos + n;
      end loop;
      frag(track, split'length = 0, true, false, fdrop, sec, ns, data(pos to len - 1));
    end procedure;

    procedure rec1(track, len, seed : natural; exp_drop : natural := 0; fdrop : natural := 0) is
      constant none : int_vector(1 to 0) := (others => 0);
    begin
      rec(track, len, seed, to_unsigned(seed * 1000, 32), seed * 7, fdrop, none, true, exp_drop);
    end procedure;

    procedure lost(track, len, seed : natural; fdrop : natural := 0) is
      constant none : int_vector(1 to 0) := (others => 0);
    begin
      rec(track, len, seed, to_unsigned(seed, 32), 0, fdrop, none, false, 0);
    end procedure;

    procedure done(p : natural) is
    begin
      stim_done_s <= p;
      wait until phase_s > p;
    end procedure;

    constant none : int_vector(1 to 0) := (others => 0);
    variable len, track : natural;
    variable lfsr : unsigned(31 downto 0) := to_unsigned(seed_c * 104729 + 3, 32);

    impure function rnd(modulo : natural) return natural is
    begin
      lfsr := lfsr(30 downto 0) & (lfsr(31) xor lfsr(21) xor lfsr(1) xor lfsr(0));
      return to_integer(lfsr(23 downto 0)) mod modulo;
    end function;

    constant d0 : byte_string := payload(100, 30);
    constant d1 : byte_string := payload(101, 21);
    constant d2 : byte_string := payload(102, 40);
    constant sec_max : word_t := x"ffffffff";

  begin
    in_m <= transfer_defaults(in_cfg_c);
    wait until phase_s = 1;
    wait until falling_edge(clock_i);

    -- Phase 1: single and multi-fragment records, timestamps
    for l in 0 to 9
    loop
      rec1(0, l, l);
    end loop;
    rec1(0, 64, 20);
    rec1(0, 1, 21);
    rec(0, 37, 22, sec_max, 999999999, 0, (7, 1, 10), true, 0);
    rec(0, 100, 23, x"80000000", 1, 0, (0, 50, 0), true, 0);
    rec(0, 3, 24, x"00000001", 0, 0, (1, 1), true, 0);
    rec(1, 17, 25, x"12345678", 123456789, 0, none, true, 0);
    done(1);

    -- Phase 2: interleaved tracks
    q_put(0, epb(0, x"00000010", 1, d0, to_unsigned(0, 64)));
    q_put(1, epb(1, x"00000011", 2, d1, to_unsigned(0, 64)));
    q_put(2, epb(2, x"00000012", 3, d2, to_unsigned(0, 64)));
    frag(0, true, false, false, 0, x"00000010", 1, d0(0 to 9));
    frag(1, true, false, false, 0, x"00000011", 2, d1(0 to 4));
    frag(2, true, false, false, 0, x"00000012", 3, d2(0 to 0));
    frag(1, false, false, false, 0, x"00000000", 0, d1(5 to 14));
    frag(0, false, false, false, 0, x"00000000", 0, d0(10 to 22));
    frag(2, false, false, false, 0, x"00000000", 0, d2(1 to 38));
    frag(1, false, true, false, 0, x"00000000", 0, d1(15 to 20));
    rec1(1, 5, 30);
    frag(0, false, true, false, 0, x"00000000", 0, d0(23 to 29));
    frag(2, false, true, false, 0, x"00000000", 0, d2(39 to 39));
    done(2);

    -- Phase 3: drop count from the fragment stream
    rec1(0, 12, 40, exp_drop => 1, fdrop => 1);
    rec1(1, 13, 41, exp_drop => 16#7fffffff#, fdrop => 16#7fffffff#);
    rec1(2, 0, 42, exp_drop => 3, fdrop => 3);
    done(3);

    -- Phase 4: aborts and stray fragments.  Abort fragment, first
    -- fragment while open, continuation with no record open, unknown
    -- track, short prefix, abort with no record open.
    frag(0, true, false, false, 0, x"00000001", 0, payload(50, 20));
    frag(0, false, false, false, 0, x"00000000", 0, payload(51, 9));
    frag(0, false, false, true, 0, x"00000000", 0, null_byte_string);
    rec1(0, 11, 52);
    frag(0, true, false, false, 0, x"00000001", 0, payload(53, 33));
    rec1(0, 14, 54);
    frag(2, false, true, false, 0, x"00000000", 0, payload(55, 5));
    frag(7, true, true, false, 0, x"00000000", 0, payload(56, 5));
    packet_send(in_cfg_c, clock_i, in_s, in_m, from_hex("0000c00000000000"));
    frag(1, false, false, true, 0, x"00000000", 0, null_byte_string);
    rec1(2, 6, 57);
    -- Middle fragment shorter than its prefix length, then the last
    -- fragment is stray
    frag(0, true, false, false, 0, x"00000001", 0, payload(58, 20));
    frag(0, false, false, false, 0, x"00000000", 0, payload(58, 25), length => 30);
    frag(0, false, true, false, 0, x"00000000", 0, payload(58, 8));
    -- Middle fragment longer
    frag(0, true, false, false, 0, x"00000001", 0, payload(59, 20));
    frag(0, false, false, false, 0, x"00000000", 0, payload(59, 15), length => 10);
    frag(0, false, true, false, 0, x"00000000", 0, payload(59, 8));
    -- Last fragment shorter
    frag(0, true, false, false, 0, x"00000001", 0, payload(60, 20));
    frag(0, false, true, false, 0, x"00000000", 0, payload(60, 10), length => 20);
    -- Single fragment longer
    frag(0, true, true, false, 0, x"00000001", 0, payload(61, 9), length => 5);
    -- Last fragment with no payload, length not zero
    frag(0, true, false, false, 0, x"00000001", 0, payload(62, 20));
    frag(0, false, true, false, 0, x"00000000", 0, null_byte_string, length => 4);
    rec1(0, 19, 63);
    done(4);

    -- Phase 5: volume on small rings, many wraps
    for i in 0 to 59
    loop
      track := rnd(2);
      len := rnd(200);
      if rnd(3) = 0 then
        rec(track, len, 60 + i, to_unsigned(i, 32), i, 0, (len / 3, len / 4), true, 0);
      else
        rec1(track, len, 60 + i);
      end if;
    end loop;
    done(5);

    -- Phase 6: stall policy, software holds track 2 release
    for i in 0 to 23
    loop
      rec1(2, 50 + rnd(150), 200 + i);
    end loop;
    done(6);

    -- Phase 7: drop policy on track 2, after restart.  1 kB ring,
    -- release held at 0: eight 128-byte blocks fill it.
    for i in 0 to 7
    loop
      rec1(2, 96, 300 + i);
    end loop;
    -- No room for the header
    lost(2, 96, 308);
    lost(2, 40, 309, fdrop => 2);
    done(7);
    -- Ring released: 1 + (2 + 1) records lost
    rec1(2, 96, 310, exp_drop => 4);
    done(8);
    -- Release held at 1024, write pointer at 1168: 880 bytes free.
    for i in 0 to 5
    loop
      rec1(2, 96, 320 + i);
    end loop;
    -- 112 bytes left: payload overflows on the second fragment
    rec(2, 100, 326, x"00000000", 0, 0, (0 => 40), false, 0);
    -- Trailer and drop count option do not fit
    lost(2, 80, 327);
    -- Header and drop count option fit
    rec1(2, 0, 328, exp_drop => 2);
    done(9);
    rec1(2, 20, 329);
    done(10);

    -- Phase 11: cut alignment on track 0, from the pointer software
    -- knows; gap below 20 bytes
    rec1(0, 212, 400);
    done(11);
    -- Already aligned: software requests a cut twice in a row
    done(12);
    -- Gap above 20 bytes
    rec1(0, 96, 401);
    done(13);
    -- Cut requested while a record is open
    q_put(1, epb(1, x"00000005", 5, payload(402, 30), to_unsigned(0, 64)));
    frag(1, true, false, false, 0, x"00000005", 5, payload(402, 30)(0 to 9));
    done(14);
    frag(1, false, true, false, 0, x"00000000", 0, payload(402, 30)(10 to 29));
    done(15);

    wait;
  end process;

  sw: process
    use nsl_amba.apb.all;

    variable rd : nat_vector(0 to track_count_c-1) := (others => 0);
    variable release : nat_vector(0 to track_count_c-1) := (others => 0);
    variable hold : bool_vector(0 to track_count_c-1) := (others => false);
    variable epb_seen : nat_vector(0 to track_count_c-1) := (others => 0);
    variable pad_seen : nat_vector(0 to track_count_c-1) := (others => 0);
    variable wraps, hdr_wraps : natural := 0;
    variable v : word_t;
    variable last_committed : natural;
    variable still : natural;

    file capture_f : binary_file open WRITE_MODE is name_c & ".pcapng";

    function le32(v : natural) return byte_string is
    begin
      return to_le(to_unsigned(v, 32));
    end function;

    -- Little-endian section, unknown section length.
    procedure capture_section_header is
    begin
      write(capture_f, le32(pcapng_block_shb_c) & le32(28)
            & le32(16#1A2B3C4D#) & to_le(to_unsigned(1, 16))
            & to_le(to_unsigned(0, 16))
            & from_hex("ffffffffffffffff") & le32(28));
    end procedure;

    -- LINKTYPE_USER0, no snap length, if_tsresol = 9 (nanoseconds).
    procedure capture_interface_description is
    begin
      write(capture_f, le32(pcapng_block_idb_c) & le32(32)
            & to_le(to_unsigned(147, 16)) & to_le(to_unsigned(0, 16))
            & le32(0)
            & to_le(to_unsigned(9, 16)) & to_le(to_unsigned(1, 16))
            & from_hex("09000000")
            & le32(pcapng_opt_endofopt_c)
            & le32(32));
    end procedure;

    procedure capture_block(t, ptr, len : natural) is
      variable blk : byte_string(0 to len-1);
    begin
      for i in blk'range
      loop
        blk(i) := ring_byte(t, ptr + i);
      end loop;
      write(capture_f, blk);
    end procedure;

    function log2(n : natural) return natural is
    begin
      for i in 0 to 30
      loop
        if 2**i >= n then
          return i;
        end if;
      end loop;
      return 31;
    end function;

    procedure wr(off : natural; val : natural) is
    begin
      apb_write(apb_cfg_c, clock_i, apb_s, apb_m,
                reg => off / 4, reg_lsb => 2, val => to_unsigned(val, 32));
    end procedure;

    procedure rd32(off : natural; val : out word_t) is
      variable err : boolean;
      variable ret : unsigned(31 downto 0);
    begin
      apb_read(apb_cfg_c, clock_i, apb_s, apb_m,
               reg => off / 4, reg_lsb => 2, val => ret, err => err);
      assert not err
        report name_c & ": APB error"
        severity failure;
      val := ret;
    end procedure;

    procedure check(off : natural; val : natural; what : string) is
      variable got : word_t;
    begin
      rd32(off, got);
      assert got = to_unsigned(val, 32)
        report name_c & ": " & what & " is " & to_string(to_integer(got))
        & ", expected " & to_string(val)
        severity failure;
    end procedure;

    function treg(t, off : natural) return natural is
    begin
      return ring_reg_track_base_c + t * ring_reg_track_stride_c + off;
    end function;

    procedure set_release(t : natural; val : natural) is
    begin
      release(t) := val;
      prot_lo_s(t) <= to_unsigned(val, 32);
      wr(treg(t, ring_reg_release_c), val);
    end procedure;

    -- Software consumer: reads and checks every block below the
    -- committed pointer, releases them unless held.
    procedure consume(t : natural) is
      variable c, typ, len, off, avail, gap, want : natural;
      variable blk : block_ptr;
      variable b : byte;
      variable w : word_t;
    begin
      rd32(treg(t, ring_reg_committed_c), v);
      c := to_integer(v);
      prot_hi_s(t) <= v;
      while rd(t) /= c
      loop
        avail := ptr_mod(t, c - rd(t));
        assert avail <= ring_bytes(t)
          report name_c & ": committed pointer out of range"
          severity failure;
        w := ring_word(t, rd(t));
        assert w(31) = '0'
          report name_c & ": track " & to_string(t) & " bad block type "
          & to_hex_string(std_ulogic_vector(w)) & " at " & to_string(rd(t))
          severity failure;
        typ := to_integer(w);
        w := ring_word(t, rd(t) + 4);
        assert w < 65536
          report name_c & ": track " & to_string(t) & " bad block length "
          & to_hex_string(std_ulogic_vector(w)) & " at " & to_string(rd(t))
          severity failure;
        len := to_integer(w);
        off := rd(t) mod ring_bytes(t);
        assert len >= 20 and len mod 4 = 0 and len <= avail
          report name_c & ": track " & to_string(t) & " bad block length "
          & to_string(len) & " at " & to_string(rd(t))
          & ", committed " & to_string(c)
          severity failure;
        assert ring_word(t, rd(t) + len - 4) = to_unsigned(len, 32)
          report name_c & ": track " & to_string(t) & " bad trailing length"
          severity failure;

        if typ = pcapng_block_epb_c then
          assert expected(t).head /= null
            report name_c & ": track " & to_string(t) & " unexpected block at "
            & to_string(rd(t))
            severity failure;
          blk := expected(t).head;
          assert blk.data'length = len
            report name_c & ": track " & to_string(t) & " block length "
            & to_string(len) & ", expected " & to_string(blk.data'length)
            & " at " & to_string(rd(t))
            severity failure;
          for i in 0 to len-1
          loop
            b := ring_byte(t, rd(t) + i);
            assert b = blk.data(i)
              report name_c & ": track " & to_string(t) & " block at "
              & to_string(rd(t)) & " byte " & to_string(i) & " is "
              & to_hex_string(b) & ", expected " & to_hex_string(blk.data(i))
              severity failure;
          end loop;
          expected(t).head := blk.next_block;
          if blk.next_block = null then
            expected(t).tail := null;
          end if;
          expected(t).count := expected(t).count - 1;
          deallocate(blk.data);
          deallocate(blk);
          epb_seen(t) := epb_seen(t) + 1;
          if off + len > ring_bytes(t) then
            wraps := wraps + 1;
          end if;
          if off + pcapng_epb_header_length_c > ring_bytes(t) then
            hdr_wraps := hdr_wraps + 1;
          end if;

        elsif typ = 16#40000bad# then
          gap := (2**alignment_l2_c - (rd(t) mod 2**alignment_l2_c)) mod 2**alignment_l2_c;
          if gap < pcapng_padding_min_length_c then
            want := gap + 2**alignment_l2_c;
          else
            want := gap;
          end if;
          assert len = want
            report name_c & ": track " & to_string(t) & " padding of "
            & to_string(len) & " at " & to_string(rd(t))
            & ", expected " & to_string(want)
            severity failure;
          assert ring_word(t, rd(t) + 8) = to_unsigned(pcapng_pen_default_c, 32)
            and ring_word(t, rd(t) + 12) = to_unsigned(pcapng_custom_padding_c, 32)
            report name_c & ": bad padding block header"
            severity failure;
          for i in 16 to len - 5
          loop
            assert ring_byte(t, rd(t) + i) = x"00"
              report name_c & ": padding not zero"
              severity failure;
          end loop;
          pad_seen(t) := pad_seen(t) + 1;

        else
          assert false
            report name_c & ": track " & to_string(t) & " unknown block type "
            & to_string(typ) & " at " & to_string(rd(t))
            severity failure;
        end if;

        capture_block(t, rd(t), len);
        rd(t) := ptr_mod(t, rd(t) + len);
      end loop;

      if not hold(t) and release(t) /= rd(t) then
        set_release(t, rd(t));
      end if;
    end procedure;

    procedure consume_all is
    begin
      for t in 0 to track_count_c-1
      loop
        consume(t);
      end loop;
    end procedure;

    -- Runs a stimulus phase and consumes its blocks
    procedure run(p : natural) is
      variable n : natural := 0;
    begin
      phase_s <= p;
      loop
        consume_all;
        exit when stim_done_s >= p and q_total = 0;
        n := n + 1;
        assert n < 20000
          report name_c & ": phase " & to_string(p) & " timeout, "
          & to_string(q_total) & " blocks missing"
          severity failure;
      end loop;
    end procedure;

    -- Runs a stimulus phase that leaves expected blocks pending
    procedure run_nowait(p : natural) is
      variable n : natural := 0;
    begin
      phase_s <= p;
      loop
        consume_all;
        exit when stim_done_s >= p;
        n := n + 1;
        assert n < 20000
          report name_c & ": phase " & to_string(p) & " timeout"
          severity failure;
      end loop;
    end procedure;

    procedure wait_value(off : natural; val : natural; what : string) is
      variable n : natural := 0;
    begin
      loop
        rd32(off, v);
        exit when v = to_unsigned(val, 32);
        n := n + 1;
        assert n < 10000
          report name_c & ": timeout waiting for " & what
          severity failure;
      end loop;
    end procedure;

    procedure restart is
    begin
      wr(ring_reg_control_c, 0);
      wait_value(ring_reg_status_c, 1, "idle");
      for t in 0 to track_count_c-1
      loop
        rd(t) := 0;
        release(t) := 0;
        epb_seen(t) := 0;
        pad_seen(t) := 0;
        prot_lo_s(t) <= (others => '0');
        prot_hi_s(t) <= (others => '0');
      end loop;
      wr(ring_reg_control_c, 1);
      check(ring_reg_status_c, 0, "status after start");
      check(ring_reg_stray_count_c, 0, "stray count after start");
      for t in 0 to track_count_c-1
      loop
        check(treg(t, ring_reg_committed_c), 0, "committed after start");
        check(treg(t, ring_reg_release_c), 0, "release after start");
        check(treg(t, ring_reg_record_count_c), 0, "record count after start");
      end loop;
    end procedure;

    procedure cut(t : natural; ptr : natural) is
    begin
      wr(treg(t, ring_reg_cut_c), 1);
      wait_value(treg(t, ring_reg_cut_c), 2, "cut done");
      check(treg(t, ring_reg_cut_pointer_c), ptr, "cut pointer");
      check(treg(t, ring_reg_committed_c), ptr, "committed after cut");
    end procedure;

  begin
    capture_section_header;
    for t in 0 to track_count_c-1
    loop
      capture_interface_description;
    end loop;

    done_o <= '0';
    apb_m <= transfer_idle(apb_cfg_c);
    wait until reset_n_i = '1';
    for i in 0 to 3
    loop
      wait until rising_edge(clock_i);
    end loop;
    wait until falling_edge(clock_i);

    -- Configuration
    check(ring_reg_info_c,
          track_count_c + alignment_l2_c * 256 + log2(bus_bytes_c) * 65536,
          "info");
    check(ring_reg_status_c, 1, "status at reset");
    for t in 0 to track_count_c-1
    loop
      wr(treg(t, ring_reg_base_low_c), base_c(t));
      wr(treg(t, ring_reg_base_high_c), 0);
      wr(treg(t, ring_reg_size_l2_c), size_l2_c(t));
      check(treg(t, ring_reg_size_l2_c), size_l2_c(t), "size");
    end loop;
    wr(ring_reg_irq_mask_c, 7);
    wr(ring_reg_control_c, 1);
    check(ring_reg_control_c, 1, "control");
    -- Ignored while enabled
    wr(treg(0, ring_reg_base_low_c), 16#3000#);
    check(treg(0, ring_reg_base_low_c), base_c(0), "base written while enabled");

    log_info(name_c & ": records");
    run(1);
    log_info(name_c & ": interleaving");
    run(2);
    log_info(name_c & ": drop counts");
    run(3);
    log_info(name_c & ": aborts, stray and malformed fragments");
    run(4);
    check(treg(0, ring_reg_abort_count_c), 7, "track 0 abort count");
    check(treg(1, ring_reg_abort_count_c), 0, "track 1 abort count");
    check(treg(2, ring_reg_abort_count_c), 0, "track 2 abort count");
    check(ring_reg_stray_count_c, 11, "stray count");
    check(treg(0, ring_reg_track_status_c), 0, "track 0 status");
    log_info(name_c & ": wrapping");
    run(5);
    assert wraps > 0
      report name_c & ": no block wrapped"
      severity failure;
    log_info(name_c & ": " & to_string(wraps) & " wrapped blocks, "
             & to_string(hdr_wraps) & " wrapped headers");

    log_info(name_c & ": stall policy");
    hold(2) := true;
    phase_s <= 6;
    last_committed := 0;
    still := 0;
    while still < 40
    loop
      consume_all;
      if rd(2) = last_committed then
        still := still + 1;
      else
        still := 0;
        last_committed := rd(2);
      end if;
    end loop;
    assert stim_done_s < 6
      report name_c & ": ring filled without stalling"
      severity failure;
    assert ptr_mod(2, rd(2) - release(2)) > ring_bytes(2) - 480
      report name_c & ": stalled with room left"
      severity failure;
    hold(2) := false;
    run(6);
    for t in 0 to track_count_c-1
    loop
      check(treg(t, ring_reg_drop_count_c), 0, "drop count");
      check(treg(t, ring_reg_record_count_c), epb_seen(t), "record count");
    end loop;

    log_info(name_c & ": drop policy");
    restart;
    wr(treg(2, ring_reg_policy_c), ring_policy_drop_c);
    hold(2) := true;
    run(7);
    wait_value(treg(2, ring_reg_drop_count_c), 2, "drops");
    check(treg(2, ring_reg_committed_c), 1024, "full ring");
    set_release(2, rd(2));
    run(8);
    run(9);
    wait_value(treg(2, ring_reg_drop_count_c), 4, "drops");
    hold(2) := false;
    run(10);
    check(treg(2, ring_reg_drop_count_c), 4, "drop count");
    check(treg(2, ring_reg_record_count_c), epb_seen(2), "record count");

    log_info(name_c & ": cut alignment");
    restart;
    cut(0, 0);
    run(11);
    cut(0, 512);
    run(12);
    cut(0, 512);
    run(13);
    cut(0, 768);
    run_nowait(14);
    wr(treg(1, ring_reg_cut_c), 1);
    for i in 0 to 50
    loop
      consume_all;
    end loop;
    check(treg(1, ring_reg_cut_c), 1, "cut while open");
    check(treg(1, ring_reg_track_status_c), 1, "record open");
    run(15);
    wait_value(treg(1, ring_reg_cut_c), 2, "cut done");
    check(treg(1, ring_reg_cut_pointer_c), 256, "cut pointer");
    consume_all;
    assert pad_seen(0) = 2 and pad_seen(1) = 1
      report name_c & ": padding blocks seen: " & to_string(pad_seen(0))
      & ", " & to_string(pad_seen(1))
      severity failure;
    check(treg(0, ring_reg_record_count_c), epb_seen(0), "record count");
    check(treg(1, ring_reg_record_count_c), epb_seen(1), "record count");

    log_info(name_c & ": interrupts");
    check(ring_reg_irq_pending_c, 3, "pending");
    assert irq_s = '1'
      report name_c & ": irq not raised"
      severity failure;
    wr(ring_reg_irq_mask_c, 4);
    wait until falling_edge(clock_i);
    wait until falling_edge(clock_i);
    assert irq_s = '0'
      report name_c & ": masked irq raised"
      severity failure;
    wr(ring_reg_irq_pending_c, 1);
    check(ring_reg_irq_pending_c, 2, "pending after clear");
    check(ring_reg_status_c, 0, "status");

    assert q_total = 0
      report name_c & ": blocks not seen"
      severity failure;

    log_info(name_c & ": done");
    done_o <= '1';
    wait;
  end process;

end architecture;
