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

-- Crafted AVTPDUs of several streams go through a recorder: valid
-- frames, a padded one, a zero-length record, frames with an invalid
-- header, a frame shorter than the header, a frame ending right after
-- its header, a frame stating a payload too long for a fragment and a
-- truncated frame.  The output is checked against an explicit list
-- of expected records, and the invalid_o pulses are counted.
entity recorder_harness is
  generic(
    w_c: positive
    );
  port(
    clock_i: in std_ulogic;
    reset_n_i: in std_ulogic;
    done_o: out std_ulogic
    );
end entity;

architecture beh of recorder_harness is

  constant cfg_c : config_t := config(w_c, keep => w_c > 1, last => true);
  constant track_c : natural := 3;

  constant id_a_c : avtp_stream_id_t := avtp_stream_id(from_hex("02a0b0c0d0e0"), 1);
  constant id_b_c : avtp_stream_id_t := avtp_stream_id(from_hex("02a0b0c0d0e1"), 2);
  constant none_c : byte_string(0 to -1) := (others => x"00");

  function crafted(id: avtp_stream_id_t;
                   fseq, rseq: natural;
                   first, last: boolean;
                   length: natural;
                   payload: byte_string) return byte_string
  is
    variable h: avtp_ef_header_t := avtp_ef_header_null_c;
  begin
    h.tv := first;
    h.frame_sequence := to_unsigned(fseq, 16);
    h.stream_id := id;
    h.timestamp := ts_of(7, rseq);
    h.length := to_unsigned(length, 16);
    h.first := first;
    h.last := last;
    h.record_sequence := to_unsigned(rseq, 32);
    return to_bytes(h) & payload;
  end function;

  function crafted(id: avtp_stream_id_t;
                   fseq, rseq: natural;
                   first, last: boolean;
                   payload: byte_string) return byte_string
  is
  begin
    return crafted(id, fseq, rseq, first, last, payload'length, payload);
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

  -- Frames sent, in order, and what the recorder gives of them
  constant f0_c : byte_string := crafted(id_a_c, 0, 0, true, true, pattern(0, 0, 5));
  constant f1_c : byte_string := crafted(id_b_c, 7, 3, true, false, pattern(1, 0, 9));
  constant f2_c : byte_string := crafted(id_a_c, 1, 1, false, true, pattern(0, 1, 6));
  constant f3_c : byte_string := bad_subtype(crafted(id_a_c, 2, 2, true, true, pattern(0, 2, 4)));
  constant f4_c : byte_string := pattern(2, 0, 10);
  constant f5_c : byte_string := crafted(id_b_c, 8, 3, false, false, 4, none_c);
  constant f6_c : byte_string := crafted(id_a_c, 2, 2, true, true, none_c);
  constant f7_c : byte_string := crafted(id_b_c, 9, 3, false, true, 12, pattern(1, 1, 5));
  constant f8_c : byte_string := crafted(id_a_c, 3, 3, true, true, 65535, pattern(0, 3, 8));
  constant f9_c : byte_string := crafted(id_b_c, 10, 4, true, true, pattern(1, 2, 13));

  signal ts_s : timestamp_t;
  signal in_m, out_m : master_t;
  signal in_s, out_s : slave_t;
  signal invalid_s : std_ulogic;
  signal invalid_count_s : natural := 0;

begin

  stim: process
    variable lfsr: lfsr_t := x"4321";

    procedure put(k: natural; data: byte_string) is
    begin
      ts_s <= ts_of(5, k);
      frame_send(cfg_c, clock_i, in_s, in_m, data, lfsr, gaps => true);
    end procedure;
  begin
    in_m <= transfer_defaults(cfg_c);
    ts_s <= timestamp_zero_c;

    wait until reset_n_i = '1';
    wait until falling_edge(clock_i);

    put(0, f0_c);
    put(1, f1_c);
    put(2, padded(f2_c, 64));
    put(3, f3_c);
    put(4, f4_c);
    put(5, f5_c);
    put(6, f6_c);
    put(7, f7_c);
    put(8, f8_c);
    put(9, f9_c);

    wait;
  end process;

  dut: nsl_avtp.ef_stream.ef_stream_recorder
    generic map(
      in_config_c => cfg_c,
      out_config_c => cfg_c,
      track_c => track_c
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_i,

      timestamp_i => ts_s,

      in_i => in_m,
      in_o => in_s,

      out_o => out_m,
      out_i => out_s,

      invalid_o => invalid_s
      );

  counter: process(clock_i)
  begin
    if rising_edge(clock_i) and invalid_s = '1' then
      invalid_count_s <= invalid_count_s + 1;
    end if;
  end process;

  check: process
    variable lfsr: lfsr_t := x"8765";
    variable frame: byte_stream;

    procedure expect(what: string; k: natural; record_data: byte_string;
                     stated: integer := -1) is
    begin
      frame_receive(cfg_c, clock_i, out_m, out_s, frame, lfsr, stalls => true);
      check_fragment(what, frame.all, track_c, true, true, false, 0,
                     ts_of(5, k), record_data, stated);
    end procedure;
  begin
    done_o <= '0';
    out_s <= accept(cfg_c, false);

    wait until reset_n_i = '1';
    wait until falling_edge(clock_i);

    expect("stream a", 0, f0_c);
    expect("stream b", 1, f1_c);
    expect("padded", 2, f2_c);
    expect("zero length", 6, f6_c);
    expect("truncated", 7, f7_c, avtp_ef_header_length_c + 12);
    expect("after errors", 9, f9_c);

    for i in 0 to 15
    loop
      wait until falling_edge(clock_i);
    end loop;

    assert_equal("invalid pulses", invalid_count_s, 5, failure);

    report "Recorder W=" & integer'image(w_c) & " done";
    done_o <= '1';
    wait;
  end process;

end architecture;
