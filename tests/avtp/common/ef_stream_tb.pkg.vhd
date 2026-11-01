library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_data, nsl_pcapng, nsl_simulation, nsl_time;
use nsl_amba.axi4_stream.all;
use nsl_data.bytestream.all;
use nsl_data.endian.all;
use nsl_pcapng.pcapng.all;
use nsl_simulation.assertions.all;
use nsl_time.timestamp.all;

-- Helpers shared by the AVTP EF_STREAM benches.
package ef_stream_tb is

  type int_vector is array(natural range <>) of integer;

  subtype lfsr_t is unsigned(15 downto 0);

  -- Advances a maximal-length LFSR, returns true with probability
  -- 3/4.
  procedure lfsr_step(s: inout lfsr_t; mostly: out boolean);

  -- Payload of record rec of track track.
  function pattern(track, rec, length: natural) return byte_string;

  -- Timestamp of record rec of track track.
  function ts_of(track, rec: natural) return timestamp_t;

  -- Producer timestamp prefix: seconds, nanoseconds, big endian.
  function ts_prefix(ts: timestamp_t) return byte_string;

  -- Sends a packed frame, with random idle cycles between beats if
  -- gaps is set.  Must be called after a falling edge.
  procedure frame_send(constant cfg: config_t;
                       signal clock: in std_ulogic;
                       signal stream_i: in slave_t;
                       signal stream_o: out master_t;
                       constant data: byte_string;
                       variable lfsr: inout lfsr_t;
                       constant gaps: boolean);

  -- Receives a frame, with random ready deassertion if stalls is
  -- set.  Must be called after a falling edge.
  procedure frame_receive(constant cfg: config_t;
                          signal clock: in std_ulogic;
                          signal stream_i: in master_t;
                          signal stream_o: out slave_t;
                          variable data: inout byte_stream;
                          variable lfsr: inout lfsr_t;
                          constant stalls: boolean);

  -- Checks a record fragment stream frame.  Drop count and timestamp
  -- are only checked on first fragments.  The prefix length field is
  -- checked against stated_length, or against the payload length when
  -- stated_length is negative.
  procedure check_fragment(constant what: string;
                           constant frame: byte_string;
                           constant track: natural;
                           constant first, last, abort: boolean;
                           constant drop_count: natural;
                           constant ts: timestamp_t;
                           constant payload: byte_string;
                           constant stated_length: integer := -1);

end package;

package body ef_stream_tb is

  procedure lfsr_step(s: inout lfsr_t; mostly: out boolean)
  is
    variable fb: std_ulogic;
  begin
    fb := s(15) xor s(13) xor s(12) xor s(10);
    s := s(14 downto 0) & fb;
    mostly := s(1 downto 0) /= "00";
  end procedure;

  function pattern(track, rec, length: natural) return byte_string
  is
    variable ret: byte_string(0 to length-1);
  begin
    for i in ret'range
    loop
      ret(i) := to_byte((track * 89 + rec * 37 + i * 13 + i / 251) mod 256);
    end loop;
    return ret;
  end function;

  function ts_of(track, rec: natural) return timestamp_t
  is
    variable ret: timestamp_t;
  begin
    ret.abs_change := '0';
    ret.second := to_unsigned(1000 * track + rec + 1, 32);
    ret.nanosecond := to_unsigned(12345 * rec + 7 * track + 3, 30);
    return ret;
  end function;

  function ts_prefix(ts: timestamp_t) return byte_string
  is
  begin
    return to_be(ts.second) & to_be(resize(ts.nanosecond, 32));
  end function;

  procedure frame_send(constant cfg: config_t;
                       signal clock: in std_ulogic;
                       signal stream_i: in slave_t;
                       signal stream_o: out master_t;
                       constant data: byte_string;
                       variable lfsr: inout lfsr_t;
                       constant gaps: boolean)
  is
    constant w: natural := cfg.data_width;
    alias xd: byte_string(0 to data'length-1) is data;
    variable beat: byte_string(0 to w-1);
    variable k: std_ulogic_vector(0 to w-1);
    variable idx: natural := 0;
    variable go: boolean;
  begin
    assert data'length /= 0
      report "Cannot send an empty frame"
      severity failure;

    while idx < xd'length
    loop
      if gaps then
        loop
          lfsr_step(lfsr, go);
          exit when go;
          stream_o <= transfer_defaults(cfg);
          wait until falling_edge(clock);
        end loop;
      end if;

      for i in 0 to w-1
      loop
        if idx + i < xd'length then
          beat(i) := xd(idx + i);
          k(i) := '1';
        else
          beat(i) := dontcare_byte_c;
          k(i) := '0';
        end if;
      end loop;

      send(cfg, clock, stream_i, stream_o,
           bytes => beat,
           keep => k,
           last => idx + w >= xd'length);
      idx := idx + w;
    end loop;
  end procedure;

  procedure frame_receive(constant cfg: config_t;
                          signal clock: in std_ulogic;
                          signal stream_i: in master_t;
                          signal stream_o: out slave_t;
                          variable data: inout byte_stream;
                          variable lfsr: inout lfsr_t;
                          constant stalls: boolean)
  is
    variable ready, done, seen_partial: boolean;
    variable beat: master_t;
  begin
    clear(data);
    done := false;
    seen_partial := false;

    while not done
    loop
      if stalls then
        lfsr_step(lfsr, ready);
      else
        ready := true;
      end if;
      stream_o <= accept(cfg, ready);

      wait until rising_edge(clock);
      beat := stream_i;
      if ready and is_valid(cfg, beat) then
        assert not seen_partial
          report "Partial beat in the middle of a frame"
          severity failure;
        for i in 0 to cfg.data_width-1
        loop
          if not cfg.has_keep or beat.keep(i) = '1' then
            assert not seen_partial
              report "Keep is not a prefix"
              severity failure;
            write(data, beat.data(i));
          else
            seen_partial := true;
          end if;
        end loop;
        done := is_last(cfg, beat);
      end if;

      wait until falling_edge(clock);
    end loop;

    stream_o <= accept(cfg, false);
  end procedure;

  procedure check_fragment(constant what: string;
                           constant frame: byte_string;
                           constant track: natural;
                           constant first, last, abort: boolean;
                           constant drop_count: natural;
                           constant ts: timestamp_t;
                           constant payload: byte_string;
                           constant stated_length: integer := -1)
  is
    alias xf: byte_string(0 to frame'length-1) is frame;
    variable h: pcapng_fragment_header_t;
  begin
    assert frame'length >= pcapng_fragment_header_length_c
      report what & ": frame shorter than prefix"
      severity failure;

    h := pcapng_fragment_header_from_bytes(xf(0 to pcapng_fragment_header_length_c-1));
    assert_equal(what & " track", to_integer(h.track), track, failure);
    assert_equal(what & " first", h.first, first, failure);
    assert_equal(what & " last", h.last, last, failure);
    assert_equal(what & " abort", h.abort, abort, failure);
    assert_equal(what & " reserved", xf(3 to 3), from_hex("00"), failure);
    assert_equal(what & " reserved", xf(18 to 23), from_hex("000000000000"), failure);
    if stated_length < 0 then
      assert_equal(what & " length", to_integer(h.length), payload'length, failure);
    else
      assert_equal(what & " length", to_integer(h.length), stated_length, failure);
    end if;
    if first then
      assert_equal(what & " drop count", to_integer(h.drop_count), drop_count, failure);
      assert_equal(what & " seconds", h.timestamp.second, ts.second, failure);
      assert_equal(what & " nanoseconds", h.timestamp.nanosecond, ts.nanosecond, failure);
    end if;
    assert_equal(what & " payload length",
                 frame'length - pcapng_fragment_header_length_c,
                 payload'length, failure);
    assert_equal(what & " payload",
                 xf(pcapng_fragment_header_length_c to xf'length-1),
                 payload, failure);
  end procedure;

end package body;
