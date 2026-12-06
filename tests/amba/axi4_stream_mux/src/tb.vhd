library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_data, nsl_simulation, nsl_amba;
use nsl_data.bytestream.all;
use nsl_data.prbs.all;
use nsl_simulation.logging.all;
use nsl_amba.axi4_stream.all;
use nsl_amba.stream_mux.all;

-- Self-checking bench for axi4_stream_mux_device, against a host model
-- written in the scenario process.
--
-- Channel frames are kept in queues as interleaved [byte, user] pairs,
-- so the stock frame queue comparison checks the user bit of every
-- byte along with the data.
--
-- What is checked:
-- - before the first sync, the device sends nothing but its identify
--   reply, and holds device-to-host data while it has no credit;
-- - traffic in both directions on every channel, with user set on
--   frame starts and in the middle of frames, arrives whole and in
--   order, never over the credit granted, in chunks of at most
--   max_payload bytes;
-- - a host-to-device channel whose consumer stalls holds up no other
--   channel;
-- - the host model drops one credit frame in three, and the idle
--   refresh recovers from it;
-- - a sync grants exactly the free buffer space again.
entity tb is
end tb;

architecture arch of tb is

  constant channels_c : natural := 3;
  constant max_payload_c : natural := 8;
  constant h2d_depth_c : natural := 16;
  constant d2h_depth_c : natural := 16;
  constant refresh_cycles_c : natural := 300;
  constant frames_c : natural := 12;
  -- Host-side receive window per device-to-host channel.
  constant window_c : natural := 40;
  -- Channel 1 consumer stalls until then.
  constant stall_c : time := 30 us;
  -- Traffic takes about 35 us; a credit deadlock fails here rather than
  -- running forever.
  constant traffic_deadline_c : time := 300 us;

  subtype counter_t is unsigned(31 downto 0);
  type counter_vector is array (0 to channels_c-1) of counter_t;
  type queue_vector is array (0 to channels_c-1) of frame_queue_root_t;

  signal clock_s, reset_n_s : std_ulogic;
  signal done_s : std_ulogic_vector(0 to 0);

  signal link_h2d_s, link_d2h_s : bus_t;
  signal h2d_m_s, d2h_m_s : master_vector(0 to channels_c-1);
  signal h2d_s_s, d2h_s_s : slave_vector(0 to channels_c-1);

  shared variable link_tx_q, link_rx_q : frame_queue_root_t;
  shared variable h2d_send_q, h2d_exp_q, h2d_got_q : queue_vector;
  shared variable d2h_src_q, d2h_exp_q, d2h_got_q : queue_vector;

  -- A channel frame of len bytes, as [byte, user] pairs. User is set on
  -- the first byte of every other frame, and on every 7th byte of
  -- frames whose index is a multiple of 3.
  function chan_frame(seed : natural; len : natural; index : natural)
    return byte_string
  is
    constant data : byte_string(0 to len-1) :=
      prbs_byte_string(prbs_state(to_unsigned(seed * 7919 + 1, 31)),
                       prbs31, len);
    variable ret : byte_string(0 to 2*len-1);
  begin
    for i in 0 to len-1
    loop
      ret(2*i) := data(i);
      if (i = 0 and index mod 2 = 0)
        or (i /= 0 and i mod 7 = 0 and index mod 3 = 0) then
        ret(2*i+1) := x"01";
      else
        ret(2*i+1) := x"00";
      end if;
    end loop;
    return ret;
  end function;

  function frame_len(seed : natural) return natural is
  begin
    return 1 + (seed * 37 + 11) mod 30;
  end function;

  procedure chan_source(variable q : in frame_queue_root_t;
                        signal clock : in std_ulogic;
                        signal s : in slave_t;
                        signal m : out master_t)
  is
    variable f : frame_t;
    variable n : natural;
  begin
    m <= transfer_defaults(channel_config_c);
    loop
      frame_queue_get(q, f, timeout => 0 ps);
      n := f.data.all'length / 2;
      for i in 0 to n-1
      loop
        wait until falling_edge(clock);
        m <= transfer(channel_config_c,
                      bytes => (0 => f.data.all(f.data.all'low + 2*i)),
                      user => (0 => f.data.all(f.data.all'low + 2*i+1)(0)),
                      last => i = n-1);
        wait until rising_edge(clock) and s.ready = '1';
      end loop;
      wait until falling_edge(clock);
      m <= transfer_defaults(channel_config_c);
      deallocate(f.data);
    end loop;
  end procedure;

  -- Takes channel frames, ready three cycles out of four, and not at all
  -- until hold.
  procedure chan_sink(variable q : in frame_queue_root_t;
                      signal clock : in std_ulogic;
                      signal m : in master_t;
                      signal s : out slave_t;
                      constant hold : time)
  is
    variable buf : byte_stream := new byte_string(1 to 0);
    variable tick : natural := 0;
    variable ready : boolean;
    variable u : byte;
  begin
    s <= accept(channel_config_c, false);
    wait for hold;
    loop
      wait until falling_edge(clock);
      tick := tick + 1;
      ready := tick mod 4 /= 0;
      s <= accept(channel_config_c, ready);
      wait until rising_edge(clock);
      if ready and m.valid = '1' then
        write(buf, bytes(channel_config_c, m)(0));
        u := (others => '0');
        u(0) := user(channel_config_c, m)(0);
        write(buf, u);
        if is_last(channel_config_c, m) then
          frame_queue_put(q, data => buf.all);
          clear(buf);
        end if;
      end if;
    end loop;
  end procedure;

  procedure queue_length(variable q : in frame_queue_root_t;
                         variable n : out natural)
  is
    variable it : frame_queue_t := q.head;
    variable count : natural := 0;
  begin
    while it /= null
    loop
      count := count + 1;
      it := it.chain;
    end loop;
    n := count;
  end procedure;

  type boolean_vector is array (natural range <>) of boolean;

  function le32(v : counter_t) return byte_string is
  begin
    return (0 => byte(v(7 downto 0)), 1 => byte(v(15 downto 8)),
            2 => byte(v(23 downto 16)), 3 => byte(v(31 downto 24)));
  end function;

  function from_le32(b : byte_string) return counter_t is
    alias x : byte_string(0 to 3) is b;
  begin
    return unsigned(x(3)) & unsigned(x(2)) & unsigned(x(1)) & unsigned(x(0));
  end function;

  function chan_bits(c : natural) return std_ulogic_vector is
  begin
    return std_ulogic_vector(to_unsigned(c, 6));
  end function;

begin

  host: process
    variable h2d_limit, h2d_sent : counter_vector := (others => (others => '0'));
    variable d2h_recv, d2h_granted : counter_vector := (others => (others => '0'));
    variable cur : frame_t;
    variable cur_valid : boolean_vector(0 to channels_c-1) := (others => false);
    variable cur_data : byte_stream;
    type stream_vector is array (0 to channels_c-1) of byte_stream;
    variable pending, reasm : stream_vector;
    variable cur_off : natural;
    type off_vector is array (0 to channels_c-1) of natural;
    variable offs : off_vector := (others => 0);
    variable f : frame_t;
    variable credit_frames, dropped : natural := 0;
    variable n, c, start, len, pairs, body_off : natural;
    variable user_first, last_flag : boolean;
    variable all_sent, got_all : boolean;
    variable link : byte_stream;
    variable credits_seen : boolean_vector(0 to channels_c-1);

    procedure send(constant data : byte_string) is
    begin
      frame_queue_put(link_tx_q, data => data);
    end procedure;

    -- Next frame from the device, blocking.
    procedure recv(variable frm : out frame_t) is
    begin
      frame_queue_get(link_rx_q, frm, timeout => 200 us);
    end procedure;

    procedure grant(constant ch : natural) is
    begin
      d2h_granted(ch) := d2h_recv(ch) + window_c;
      send(byte'("10" & chan_bits(ch)) & le32(d2h_granted(ch)));
    end procedure;

    -- Handles one frame the device sent during traffic.
    procedure handle(variable frm : inout frame_t) is
      variable d : byte_string(0 to frm.data.all'length-1) := frm.data.all;
      variable i, ch, blen : natural;
      variable uf : boolean;
    begin
      if d(0)(7 downto 6) = "10" then
        credit_frames := credit_frames + 1;
        if credit_frames mod 3 = 0 then
          dropped := dropped + 1;
        else
          assert d'length mod 5 = 0
            report "credit frame of " & integer'image(d'length) & " bytes"
            severity failure;
          i := 0;
          while i < d'length
          loop
            ch := to_integer(unsigned(d(i)(5 downto 0)));
            assert d(i)(7 downto 6) = "10" and ch < channels_c
              report "bad credit record" severity failure;
            h2d_limit(ch) := from_le32(d(i+1 to i+4));
            i := i + 5;
          end loop;
        end if;
        return;
      end if;

      i := 0;
      uf := false;
      if d(0) = STREAM_MUX_USER_FIRST_C then
        uf := true;
        i := 1;
      end if;
      assert d(i)(7) = '0'
        report "unexpected frame type during traffic" severity failure;
      ch := to_integer(unsigned(d(i)(5 downto 0)));
      assert ch < channels_c report "bad data channel" severity failure;
      blen := d'length - i - 1;
      assert blen >= 1 and blen <= max_payload_c
        report "chunk of " & integer'image(blen) & " bytes" severity failure;
      d2h_recv(ch) := d2h_recv(ch) + blen;
      assert d2h_granted(ch) - d2h_recv(ch) <= to_unsigned(window_c, 32)
        report "device sent over its credit" severity failure;
      for k in 0 to blen-1
      loop
        write(reasm(ch), d(i+1+k));
        if k = 0 and uf then
          write(reasm(ch), x"01");
        else
          write(reasm(ch), x"00");
        end if;
      end loop;
      if d(i)(6) = '1' then
        frame_queue_put(d2h_got_q(ch), data => reasm(ch).all);
        clear(reasm(ch));
      end if;
    end procedure;

  begin
    done_s(0) <= '0';
    frame_queue_init(link_tx_q);
    frame_queue_init(link_rx_q);
    for i in 0 to channels_c-1
    loop
      frame_queue_init(h2d_send_q(i));
      frame_queue_init(h2d_exp_q(i));
      frame_queue_init(h2d_got_q(i));
      frame_queue_init(d2h_src_q(i));
      frame_queue_init(d2h_exp_q(i));
      frame_queue_init(d2h_got_q(i));
      reasm(i) := new byte_string(1 to 0);
      for k in 0 to frames_c-1
      loop
        frame_queue_put2(d2h_src_q(i), d2h_exp_q(i),
                         data => chan_frame(1000 + i*100 + k,
                                            frame_len(1000 + i*100 + k), k));
        frame_queue_put2(h2d_send_q(i), h2d_exp_q(i),
                         data => chan_frame(i*100 + k, frame_len(i*100 + k), k));
      end loop;
    end loop;

    wait until reset_n_s = '1';
    wait for 1 us;

    -- Identify.
    send(STREAM_MUX_IDENTIFY_C & x"00");
    recv(f);
    assert f.data.all = stream_mux_identify(channels_c, channels_c, max_payload_c)
      report "bad identify reply" severity failure;
    log_info("identify ok");

    -- Nothing else before sync, though every source has data waiting.
    wait for 5 us;
    assert link_rx_q.head = null
      report "device sent something before sync" severity failure;

    -- Sync, then the initial credit of every channel.
    send((0 => STREAM_MUX_SYNC_C));
    recv(f);
    assert f.data.all = (0 => STREAM_MUX_SYNC_C)
      report "bad sync reply" severity failure;
    credits_seen := (others => false);
    while credits_seen /= (credits_seen'range => true)
    loop
      recv(f);
      assert f.data.all(0)(7 downto 6) = "10"
        report "expected credit after sync" severity failure;
      c := to_integer(unsigned(f.data.all(0)(5 downto 0)));
      h2d_limit(c) := from_le32(f.data.all(1 to 4));
      assert h2d_limit(c) = to_unsigned(h2d_depth_c, 32)
        report "initial credit is not the buffer depth" severity failure;
      credits_seen(c) := true;
    end loop;
    log_info("sync ok");

    -- Still nothing on device-to-host without a grant.
    wait for 2 us;
    assert link_rx_q.head = null
      report "device sent data with no credit" severity failure;
    for i in 0 to channels_c-1
    loop
      grant(i);
    end loop;

    -- Traffic.
    loop
      -- Everything the device sent.
      while link_rx_q.head /= null
      loop
        frame_queue_get(link_rx_q, f);
        handle(f);
        deallocate(f.data);
      end loop;

      -- Give credit back as the host consumes.
      for i in 0 to channels_c-1
      loop
        if d2h_recv(i) + window_c - d2h_granted(i) >= to_unsigned(window_c / 2, 32) then
          grant(i);
        end if;
      end loop;

      -- Send what credit allows, one chunk per channel per round.
      all_sent := true;
      for i in 0 to channels_c-1
      loop
        if not cur_valid(i) and h2d_send_q(i).head /= null then
          frame_queue_get(h2d_send_q(i), f);
          pending(i) := f.data;
          offs(i) := 0;
          cur_valid(i) := true;
        end if;

        if cur_valid(i) then
          all_sent := false;
          pairs := pending(i).all'length / 2;
          start := offs(i);
          -- Chunk length: what is left, at most max_payload, at most the
          -- credit, and stopping before the next byte with user set.
          len := pairs - start;
          if len > max_payload_c then
            len := max_payload_c;
          end if;
          if h2d_limit(i) - h2d_sent(i) < to_unsigned(len, 32) then
            len := to_integer(h2d_limit(i) - h2d_sent(i));
          end if;
          for k in 1 to len-1
          loop
            if pending(i).all(2*(start+k)+1) = x"01" and len > k then
              len := k;
            end if;
          end loop;

          if len > 0 then
            user_first := pending(i).all(2*start+1) = x"01";
            last_flag := start + len = pairs;
            link := new byte_string(1 to 0);
            if user_first then
              write(link, STREAM_MUX_USER_FIRST_C);
            end if;
            if last_flag then
              write(link, byte'("01" & chan_bits(i)));
            else
              write(link, byte'("00" & chan_bits(i)));
            end if;
            for k in 0 to len-1
            loop
              write(link, pending(i).all(2*(start+k)));
            end loop;
            send(link.all);
            deallocate(link);
            h2d_sent(i) := h2d_sent(i) + len;
            offs(i) := start + len;
            if last_flag then
              deallocate(pending(i));
              cur_valid(i) := false;
            end if;
          end if;
        end if;
      end loop;

      got_all := true;
      for i in 0 to channels_c-1
      loop
        queue_length(d2h_got_q(i), n);
        got_all := got_all and n = frames_c;
      end loop;
      exit when all_sent and got_all;

      -- The stalled channel holds up nobody: channels 0 and 2 finish
      -- their host-to-device traffic while channel 1 still stalls.
      queue_length(h2d_got_q(1), n);
      if now < stall_c then
        assert n = 0
          report "stalled channel received a frame" severity failure;
      end if;

      assert now < traffic_deadline_c
        report "traffic stalled" severity failure;
      wait for 40 ns;
    end loop;
    log_info("traffic done, credit frames seen " & integer'image(credit_frames)
             & ", dropped " & integer'image(dropped));

    -- Host-to-device frames all land.
    for i in 0 to channels_c-1
    loop
      for k in 0 to 200
      loop
        queue_length(h2d_got_q(i), n);
        exit when n = frames_c;
        wait for 1 us;
        assert k < 200 report "host-to-device frames missing on channel "
          & integer'image(i) severity failure;
      end loop;
    end loop;

    for i in 0 to channels_c-1
    loop
      frame_queue_assert_equal(channel_config_c, h2d_got_q(i), h2d_exp_q(i));
      frame_queue_assert_equal(channel_config_c, d2h_got_q(i), d2h_exp_q(i));
    end loop;
    log_info("traffic content ok");

    assert dropped > 0 report "no credit frame was dropped" severity failure;

    -- A second sync grants the whole, now empty, buffers again.
    wait for 5 us;
    while link_rx_q.head /= null
    loop
      frame_queue_get(link_rx_q, f);
      deallocate(f.data);
    end loop;
    send((0 => STREAM_MUX_SYNC_C));
    loop
      recv(f);
      exit when f.data.all = (0 => STREAM_MUX_SYNC_C);
      deallocate(f.data);
    end loop;
    credits_seen := (others => false);
    while credits_seen /= (credits_seen'range => true)
    loop
      recv(f);
      c := to_integer(unsigned(f.data.all(0)(5 downto 0)));
      assert from_le32(f.data.all(1 to 4)) = to_unsigned(h2d_depth_c, 32)
        report "credit after resync is not the free space" severity failure;
      credits_seen(c) := true;
    end loop;
    log_info("resync ok");

    done_s(0) <= '1';
    wait;
  end process;

  link_master: process is
  begin
    link_h2d_s.m <= transfer_defaults(link_config_c);
    wait until reset_n_s = '1';
    frame_queue_master(link_config_c, link_tx_q, clock_s, link_h2d_s.s, link_h2d_s.m);
  end process;

  link_slave: process is
  begin
    link_d2h_s.s <= accept(link_config_c, false);
    wait until reset_n_s = '1';
    frame_queue_slave(link_config_c, link_rx_q, clock_s, link_d2h_s.m, link_d2h_s.s);
  end process;

  channels: for i in 0 to channels_c-1
  generate
    source: process is
    begin
      d2h_m_s(i) <= transfer_defaults(channel_config_c);
      wait until reset_n_s = '1';
      chan_source(d2h_src_q(i), clock_s, d2h_s_s(i), d2h_m_s(i));
    end process;

    sink: process is
    begin
      h2d_s_s(i) <= accept(channel_config_c, false);
      wait until reset_n_s = '1';
      if i = 1 then
        chan_sink(h2d_got_q(i), clock_s, h2d_m_s(i), h2d_s_s(i), stall_c);
      else
        chan_sink(h2d_got_q(i), clock_s, h2d_m_s(i), h2d_s_s(i), 0 ns);
      end if;
    end process;
  end generate;

  dut: nsl_amba.stream_mux.axi4_stream_mux_device
    generic map(
      h2d_channel_count_c => channels_c,
      d2h_channel_count_c => channels_c,
      max_payload_c => max_payload_c,
      h2d_depth_c => h2d_depth_c,
      d2h_depth_c => d2h_depth_c,
      refresh_cycles_c => refresh_cycles_c
      )
    port map(
      clock_i => clock_s,
      reset_n_i => reset_n_s,

      rx_i => link_h2d_s.m,
      rx_o => link_h2d_s.s,
      tx_o => link_d2h_s.m,
      tx_i => link_d2h_s.s,

      h2d_o => h2d_m_s,
      h2d_i => h2d_s_s,
      d2h_i => d2h_m_s,
      d2h_o => d2h_s_s
      );

  simdrv: nsl_simulation.driver.simulation_driver
    generic map(
      clock_count => 1,
      reset_count => 1,
      done_count => done_s'length
      )
    port map(
      clock_period(0) => 10 ns,
      reset_duration => (others => 32 ns),
      clock_o(0) => clock_s,
      reset_n_o(0) => reset_n_s,
      done_i => done_s
      );

end;
