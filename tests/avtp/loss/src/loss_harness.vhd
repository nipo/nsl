library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_avtp, nsl_data, nsl_pcapng, nsl_simulation, nsl_time, work;
use nsl_amba.axi4_stream.all;
use nsl_avtp.avtp.all;
use nsl_data.bytestream.all;
use nsl_pcapng.pcapng.all;
use nsl_simulation.assertions.all;
use nsl_time.timestamp.all;
use work.ef_stream_tb.all;

-- A talker feeds a listener through a relay that drops, pads and
-- truncates selected AVTPDUs, and injects crafted ones (unknown
-- stream, invalid header, short frame, second stream, first
-- fragment while a record is open, record sequence mismatch, talker
-- restart).  The listener output is checked
-- against an explicit list of expected fragments.
entity loss_harness is
  generic(
    w_c: positive
    );
  port(
    clock_i: in std_ulogic;
    reset_n_i: in std_ulogic;
    done_o: out std_ulogic
    );
end entity;

architecture beh of loss_harness is

  constant cfg_c : config_t := config(w_c, keep => w_c > 1, last => true);
  constant max_payload_c : natural := 8;

  -- Talker frames: R0 F0, R1 F1-F3, R2 F4, R3 F5-F6, R4 F7-F8, R5 F9,
  -- R6 F10-F12, R7 F13, R8 F14.
  constant sizes_c : int_vector := (5, 20, 3, 16, 12, 1, 17, 8, 2);
  constant talker_frame_count_c : natural := 15;

  constant id_a_c : avtp_stream_id_t := avtp_stream_id(from_hex("02a0b0c0d0e0"), 1);
  constant id_b_c : avtp_stream_id_t := avtp_stream_id(from_hex("02a0b0c0d0e1"), 2);
  constant id_unknown_c : avtp_stream_id_t := avtp_stream_id(from_hex("02a0b0c0d0e0"), 3);
  constant listener_id_c : avtp_stream_id_vector(0 to 1) := (id_a_c, id_b_c);

  -- Crafted frame timestamps and payloads use track 5+ patterns.
  function crafted(id: avtp_stream_id_t;
                   fseq, rseq: natural;
                   first, last: boolean;
                   payload: byte_string) return byte_string
  is
    variable h: avtp_ef_header_t := avtp_ef_header_null_c;
  begin
    h.tv := first;
    h.frame_sequence := to_unsigned(fseq, 16);
    h.stream_id := id;
    h.timestamp := ts_of(5, rseq);
    h.length := to_unsigned(payload'length, 16);
    h.first := first;
    h.last := last;
    h.record_sequence := to_unsigned(rseq, 32);
    return to_bytes(h) & payload;
  end function;

  function bad_subtype(frame: byte_string) return byte_string
  is
    variable ret: byte_string(0 to frame'length-1) := frame;
  begin
    ret(0) := x"00";
    return ret;
  end function;

  function padded(frame: byte_string; length: natural) return byte_string
  is
    constant pad: byte_string(0 to length-frame'length-1) := (others => x"a5");
  begin
    return frame & pad;
  end function;

  signal ts_s : timestamp_t;
  signal rec_m, talker_m, relay_m, frag_m : master_t;
  signal rec_s, talker_s, relay_s, frag_s : slave_t;
  signal unknown_s, discontinuity_s : std_ulogic;
  signal checked_s : boolean := false;
  signal unknown_count_s, discontinuity_count_s : natural := 0;

begin

  stim: process
    variable lfsr: lfsr_t := x"4321";
  begin
    rec_m <= transfer_defaults(cfg_c);
    ts_s <= timestamp_zero_c;

    wait until reset_n_i = '1';
    wait until falling_edge(clock_i);

    for k in sizes_c'range
    loop
      ts_s <= ts_of(0, k);
      frame_send(cfg_c, clock_i, rec_s, rec_m,
                 pattern(0, k, sizes_c(k)), lfsr, gaps => true);
    end loop;

    wait;
  end process;

  talker: nsl_avtp.ef_stream.ef_stream_talker
    generic map(
      in_config_c => cfg_c,
      out_config_c => cfg_c,
      max_payload_c => max_payload_c
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_i,

      stream_id_i => id_a_c,
      timestamp_i => ts_s,

      in_i => rec_m,
      in_o => rec_s,

      out_o => talker_m,
      out_i => talker_s
      );

  relay: process
    variable rx_lfsr: lfsr_t := x"1111";
    variable tx_lfsr: lfsr_t := x"2222";
    variable frame: byte_stream;

    procedure put(data: byte_string) is
    begin
      frame_send(cfg_c, clock_i, relay_s, relay_m, data, tx_lfsr, gaps => true);
    end procedure;
  begin
    relay_m <= transfer_defaults(cfg_c);
    talker_s <= accept(cfg_c, false);

    wait until reset_n_i = '1';
    wait until falling_edge(clock_i);

    for k in 0 to talker_frame_count_c-1
    loop
      frame_receive(cfg_c, clock_i, talker_m, talker_s, frame, rx_lfsr, stalls => true);

      case k is
        when 2 | 5 =>
          -- Lost
          null;

        when 0 | 4 =>
          put(padded(frame.all, 46));

        when 13 =>
          put(padded(frame.all, 60));

        when 9 =>
          -- Header only
          put(frame.all(0 to avtp_ef_header_length_c-1));

        when 10 =>
          put(frame.all(0 to avtp_ef_header_length_c+2));

        when 14 =>
          put(frame.all(0 to avtp_ef_header_length_c));

        when others =>
          put(frame.all);
      end case;

      case k is
        when 0 =>
          put(crafted(id_unknown_c, 0, 0, true, true, pattern(5, 0, 4)));
          -- Continuation while no record is open on a fresh track
          put(crafted(id_b_c, 499, 76, false, true, pattern(5, 76, 4)));
          put(crafted(id_b_c, 500, 77, true, true, pattern(5, 77, 4)));

        when 3 =>
          put(bad_subtype(crafted(id_a_c, 4, 2, true, true, pattern(5, 2, 4))));
          put(from_hex("7f800000020000000000"));

        when 14 =>
          put(crafted(id_a_c, 15, 9, true, false, pattern(5, 9, 4)));
          -- First fragment while a record is open
          put(crafted(id_a_c, 16, 10, true, true, pattern(5, 10, 4)));
          put(crafted(id_a_c, 17, 11, true, false, pattern(5, 11, 4)));
          -- Record sequence mismatch
          put(crafted(id_a_c, 18, 12, false, false, pattern(5, 12, 4)));
          put(crafted(id_a_c, 19, 11, false, true, pattern(5, 11, 4)));
          put(padded(crafted(id_a_c, 20, 13, true, true, pattern(5, 13, 4)), 46));
          -- Talker restart, sequences back to 0, then R1 lost
          put(crafted(id_a_c, 0, 0, true, true, pattern(5, 0, 4)));
          put(crafted(id_a_c, 1, 2, true, true, pattern(5, 2, 4)));

        when others =>
          null;
      end case;
    end loop;

    wait;
  end process;

  listener: nsl_avtp.ef_stream.ef_stream_listener
    generic map(
      in_config_c => cfg_c,
      out_config_c => cfg_c,
      track_count_c => 2
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_i,

      stream_id_i => listener_id_c,

      in_i => relay_m,
      in_o => relay_s,

      out_o => frag_m,
      out_i => frag_s,

      unknown_o => unknown_s,
      discontinuity_o => discontinuity_s
      );

  counters: process(clock_i)
  begin
    if rising_edge(clock_i) then
      if unknown_s = '1' then
        unknown_count_s <= unknown_count_s + 1;
      end if;
      if discontinuity_s = '1' then
        discontinuity_count_s <= discontinuity_count_s + 1;
      end if;
      if checked_s then
        assert frag_m.valid /= '1'
          report "Unexpected fragment after the scenario"
          severity failure;
      end if;
    end if;
  end process;

  checker: process
    variable lfsr: lfsr_t := x"beef";
    variable frame: byte_stream;
    variable index: natural := 0;

    procedure expect(track: natural;
                     first, last: boolean;
                     drop_count: natural;
                     ts: timestamp_t;
                     payload: byte_string;
                     stated_length: integer := -1) is
    begin
      frame_receive(cfg_c, clock_i, frag_m, frag_s, frame, lfsr, stalls => true);
      check_fragment("W" & integer'image(w_c) & " output " & integer'image(index),
                     frame.all, track, first, last, false, drop_count, ts, payload,
                     stated_length);
      index := index + 1;
    end procedure;

    procedure expect_abort(track: natural) is
    begin
      frame_receive(cfg_c, clock_i, frag_m, frag_s, frame, lfsr, stalls => true);
      check_fragment("W" & integer'image(w_c) & " output " & integer'image(index),
                     frame.all, track, false, false, true, 0, timestamp_zero_c,
                     null_byte_string);
      index := index + 1;
    end procedure;
  begin
    done_o <= '0';
    frag_s <= accept(cfg_c, false);

    wait until reset_n_i = '1';
    wait until falling_edge(clock_i);

    -- F0, padded
    expect(0, true, true, 0, ts_of(0, 0), pattern(0, 0, 5));
    -- Second track; the continuation before was dropped
    expect(1, true, true, 0, ts_of(5, 77), pattern(5, 77, 4));
    -- F1; F2 lost, F3 is a frame sequence gap
    expect(0, true, false, 0, ts_of(0, 1), pattern(0, 1, 20)(0 to 7));
    expect_abort(0);
    -- F4, padded: R1 aborted
    expect(0, true, true, 1, ts_of(0, 2), pattern(0, 2, 3));
    -- F5 lost, F6 is a gap with no open record; F7 resumes, R3 lost
    expect(0, true, false, 1, ts_of(0, 4), pattern(0, 4, 12)(0 to 7));
    expect(0, false, true, 0, ts_of(0, 4), pattern(0, 4, 12)(8 to 11));
    -- F9 cut at header end; F10 cut after 3 bytes, R5 lost
    -- Length field still says 8: malformed downstream
    expect(0, true, false, 1, ts_of(0, 6), pattern(0, 6, 17)(0 to 2), 8);
    expect_abort(0);
    -- F11, F12 dropped; F13 padded, R5 and R6 lost
    expect(0, true, true, 2, ts_of(0, 7), pattern(0, 7, 8));
    -- F14 cut after 1 byte, last fragment: length field still says 2,
    -- so the record cannot be stored short downstream
    expect(0, true, true, 0, ts_of(0, 8), pattern(0, 8, 2)(0 to 0), 2);
    expect_abort(0);
    -- Crafted: R8 truncated, counted lost
    expect(0, true, false, 1, ts_of(5, 9), pattern(5, 9, 4));
    -- First fragment while a record is open
    expect_abort(0);
    expect(0, true, true, 2, ts_of(5, 10), pattern(5, 10, 4));
    expect(0, true, false, 0, ts_of(5, 11), pattern(5, 11, 4));
    -- Record sequence mismatch, following continuation dropped
    expect_abort(0);
    expect(0, true, true, 2, ts_of(5, 13), pattern(5, 13, 4));
    -- Talker restart, then a gap
    expect(0, true, true, 0, ts_of(5, 0), pattern(5, 0, 4));
    expect(0, true, true, 1, ts_of(5, 2), pattern(5, 2, 4));

    checked_s <= true;
    for c in 0 to 500
    loop
      wait until falling_edge(clock_i);
    end loop;

    -- Unknown stream, bad subtype, short frame
    assert_equal("W" & integer'image(w_c) & " unknown count", unknown_count_s, 3, failure);
    -- F3, F6 gaps, F9, F10, F14 short, open record restart, record
    -- sequence mismatch, talker restart
    assert_equal("W" & integer'image(w_c) & " discontinuity count", discontinuity_count_s, 8, failure);

    report "W" & integer'image(w_c) & " loss: " & integer'image(index) & " frames checked";
    done_o <= '1';
    wait;
  end process;

end architecture;
