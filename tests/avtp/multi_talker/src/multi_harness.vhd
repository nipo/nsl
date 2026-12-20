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

-- Several sources into one multi-stream talker, into one listener.
-- Every fragment at the listener output is checked against the
-- records sent.  Sources 0 and 1 are told of records dropped upstream
-- before some records, which the listener reports as drop counts.
--
-- With producer_timestamp_c, records carry their timestamp as a
-- prefix and are checked exactly, zero-length records and frames
-- shorter than the prefix are sent too.  Otherwise, timestamp_i
-- counts cycles, and record timestamps of each stream must increase.
entity multi_harness is
  generic(
    w_c: positive;
    producer_timestamp_c: boolean
    );
  port(
    clock_i: in std_ulogic;
    reset_n_i: in std_ulogic;
    done_o: out std_ulogic
    );
end entity;

architecture beh of multi_harness is

  constant cfg_c : config_t := config(w_c, keep => w_c > 1, last => true);

  constant stream_count_c : natural := 3;
  constant max_payload_c : natural := 16;
  constant track_of_stream_c : int_vector(0 to stream_count_c-1) := (2, 0, 1);
  constant stream_of_track_c : int_vector(0 to stream_count_c-1) := (1, 2, 0);

  constant sizes_c : int_vector := (1, 0, 15, 16, 17, 8, 9, 32, 0, 33,
                                    24, 50, 2, 4, 64, 3, 7);

  function name return string
  is
  begin
    if producer_timestamp_c then
      return "W" & integer'image(w_c) & " producer";
    end if;
    return "W" & integer'image(w_c) & " timestamp_i";
  end function;

  -- Zero-length records are only sent with producer timestamps.
  function record_count(stream: natural) return natural
  is
    variable ret: natural := 0;
  begin
    for i in sizes_c'range
    loop
      if sizes_c(i) /= 0 or producer_timestamp_c then
        ret := ret + 1;
      end if;
    end loop;
    return ret;
  end function;

  function record_size(stream, rec: natural) return natural
  is
    variable k: natural := 0;
    variable i: natural;
  begin
    for j in sizes_c'range
    loop
      -- Each stream goes through sizes in its own order.
      i := (j + 5 * stream) mod sizes_c'length;
      if sizes_c(i) /= 0 or producer_timestamp_c then
        if k = rec then
          return sizes_c(i);
        end if;
        k := k + 1;
      end if;
    end loop;
    assert false report "Bad record index" severity failure;
    return 0;
  end function;

  -- Records dropped upstream right before record rec of a stream.
  function drops_before(stream, rec: natural) return natural
  is
  begin
    if stream <= 1 and rec mod 4 = 3 then
      return rec mod 3 + 1;
    end if;
    return 0;
  end function;

  function stream_ids return avtp_stream_id_vector
  is
    variable ret: avtp_stream_id_vector(0 to stream_count_c-1);
  begin
    for i in ret'range
    loop
      ret(i) := avtp_stream_id(from_hex("02a0b0c0d0e0"), 16#100# + i);
    end loop;
    return ret;
  end function;

  constant stream_id_c : avtp_stream_id_vector(0 to stream_count_c-1) := stream_ids;

  function listener_ids return avtp_stream_id_vector
  is
    variable ret: avtp_stream_id_vector(0 to stream_count_c-1);
  begin
    for t in ret'range
    loop
      ret(t) := stream_id_c(stream_of_track_c(t));
    end loop;
    return ret;
  end function;

  constant listener_id_c : avtp_stream_id_vector(0 to stream_count_c-1) := listener_ids;

  signal ts_s : timestamp_t;
  signal drop_s : std_ulogic_vector(0 to stream_count_c-1);
  signal rec_m : master_vector(0 to stream_count_c-1);
  signal rec_s : slave_vector(0 to stream_count_c-1);
  signal talker_m, frag_m : master_t;
  signal talker_s, frag_s : slave_t;
  signal unknown_s, discontinuity_s : std_ulogic;
  signal checked_s : boolean := false;
  signal unknown_count_s, discontinuity_count_s : natural := 0;

begin

  cycles: process(clock_i, reset_n_i)
  begin
    if rising_edge(clock_i) then
      ts_s.nanosecond <= ts_s.nanosecond + 1;
    end if;
    if reset_n_i = '0' then
      ts_s <= timestamp_zero_c;
    end if;
  end process;

  sources: for i in 0 to stream_count_c-1
  generate
    stim: process
      variable lfsr: lfsr_t := to_unsigned(16#1234# + i * 16#777#, 16);
      variable go: boolean;
      constant track: natural := track_of_stream_c(i);
    begin
      rec_m(i) <= transfer_defaults(cfg_c);
      drop_s(i) <= '0';

      wait until reset_n_i = '1';
      wait until falling_edge(clock_i);

      for k in 0 to record_count(i)-1
      loop
        -- Idle time between records, none on stream 2.
        if i /= 2 then
          loop
            lfsr_step(lfsr, go);
            exit when go;
            for c in 0 to 8
            loop
              wait until falling_edge(clock_i);
            end loop;
          end loop;
        end if;

        -- Drops, on consecutive cycles or not
        for d in 1 to drops_before(i, k)
        loop
          drop_s(i) <= '1';
          wait until falling_edge(clock_i);
          if d mod 2 = 0 then
            drop_s(i) <= '0';
            wait until falling_edge(clock_i);
          end if;
        end loop;
        drop_s(i) <= '0';

        if producer_timestamp_c then
          if i = 1 and k mod 5 = 2 then
            -- Shorter than the timestamp prefix, dropped by the talker
            frame_send(cfg_c, clock_i, rec_s(i), rec_m(i),
                       pattern(7, k, 5 + k mod 3), lfsr, gaps => true);
          end if;

          frame_send(cfg_c, clock_i, rec_s(i), rec_m(i),
                     ts_prefix(ts_of(track, k))
                     & pattern(track, k, record_size(i, k)),
                     lfsr, gaps => i = 0);
        else
          frame_send(cfg_c, clock_i, rec_s(i), rec_m(i),
                     pattern(track, k, record_size(i, k)),
                     lfsr, gaps => i = 0);
        end if;
      end loop;

      wait;
    end process;
  end generate;

  talker: nsl_avtp.ef_stream.ef_stream_multi_talker
    generic map(
      in_config_c => cfg_c,
      out_config_c => cfg_c,
      max_payload_c => max_payload_c,
      producer_timestamp_c => producer_timestamp_c,
      stream_count_c => stream_count_c
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_i,

      stream_id_i => stream_id_c,
      timestamp_i => ts_s,
      drop_i => drop_s,

      in_i => rec_m,
      in_o => rec_s,

      out_o => talker_m,
      out_i => talker_s
      );

  listener: nsl_avtp.ef_stream.ef_stream_listener
    generic map(
      in_config_c => cfg_c,
      out_config_c => cfg_c,
      track_count_c => stream_count_c
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_i,

      stream_id_i => listener_id_c,

      in_i => talker_m,
      in_o => talker_s,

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
          report "Unexpected fragment after all records"
          severity failure;
      end if;
    end if;
  end process;

  checker: process
    variable lfsr: lfsr_t := x"beef";
    variable frame: byte_stream;
    variable h: pcapng_fragment_header_t;
    variable rec, off, last_ns: int_vector(0 to stream_count_c-1) := (others => 0);
    variable t, stream, size, len, ns: natural;
    variable remaining: natural;
    variable fragments, switches: natural := 0;
    variable previous: integer := -1;
    variable ts: timestamp_t;
  begin
    done_o <= '0';
    frag_s <= accept(cfg_c, false);

    remaining := 0;
    for i in 0 to stream_count_c-1
    loop
      remaining := remaining + record_count(i);
    end loop;

    wait until reset_n_i = '1';
    wait until falling_edge(clock_i);

    while remaining /= 0
    loop
      frame_receive(cfg_c, clock_i, frag_m, frag_s, frame, lfsr, stalls => true);
      assert frame.all'length >= pcapng_fragment_header_length_c
        report "Short fragment frame"
        severity failure;
      h := pcapng_fragment_header_from_bytes(frame.all(0 to pcapng_fragment_header_length_c-1));
      t := to_integer(h.track);
      assert t < stream_count_c
        report "Bad track"
        severity failure;
      stream := stream_of_track_c(t);
      assert rec(t) < record_count(stream)
        report "Extra fragment on track " & integer'image(t)
        severity failure;
      if previous >= 0 and previous /= t then
        switches := switches + 1;
      end if;
      previous := t;

      size := record_size(stream, rec(t));
      len := size - off(t);
      if len > max_payload_c then
        len := max_payload_c;
      end if;

      if producer_timestamp_c then
        ts := ts_of(t, rec(t));
      else
        ts := h.timestamp;
        if off(t) = 0 then
          ns := to_integer(h.timestamp.nanosecond);
          assert h.timestamp.second = 0 and ns > last_ns(t)
            report name & " track " & integer'image(t)
            & " record " & integer'image(rec(t))
            & ": timestamp does not increase"
            severity failure;
          last_ns(t) := ns;
        end if;
      end if;

      check_fragment(name
                     & " track " & integer'image(t)
                     & " record " & integer'image(rec(t))
                     & " offset " & integer'image(off(t)),
                     frame.all, t,
                     first => off(t) = 0,
                     last => off(t) + len = size,
                     abort => false,
                     drop_count => drops_before(stream, rec(t)),
                     ts => ts,
                     payload => pattern(t, rec(t), size)(off(t) to off(t) + len - 1));
      fragments := fragments + 1;

      if off(t) + len = size then
        off(t) := 0;
        rec(t) := rec(t) + 1;
        remaining := remaining - 1;
      else
        off(t) := off(t) + len;
      end if;
    end loop;

    checked_s <= true;
    for c in 0 to 500
    loop
      wait until falling_edge(clock_i);
    end loop;

    assert_equal(name & " unknown count", unknown_count_s, 0, failure);
    assert_equal(name & " discontinuity count", discontinuity_count_s, 0, failure);
    assert switches >= 10
      report name & ": streams hardly interleaved"
      severity failure;

    report name & " multi talker: "
      & integer'image(fragments) & " fragments checked, "
      & integer'image(switches) & " stream switches";
    done_o <= '1';
    wait;
  end process;

end architecture;
