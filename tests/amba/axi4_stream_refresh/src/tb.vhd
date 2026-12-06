library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_data, nsl_logic, nsl_amba;
use nsl_data.bytestream.all;
use nsl_data.endian.all;
use nsl_data.text.all;
use nsl_logic.bool.all;
use nsl_amba.axi4_stream.all;

-- One packer and one unpacker back to back, on a stream of pseudo-random
-- frames whose metadata changes at random beats. The packed side is checked
-- byte by byte against a model of the refresh encoding, the unpacked side
-- beat by beat against the stream sent. Source and sink stall at random.
entity chain is
  generic(
    cfg_c : config_t;
    refresh_every_frame_c : boolean;
    frames_c : positive;
    salt_c : natural
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;
    done_o : out std_ulogic
    );
end entity;

architecture sim of chain is

  constant packed_cfg_c : config_t := config(bytes => 1, user => 1,
                                             last => cfg_c.has_last);
  constant meta_bits_c : natural := vector_length(cfg_c, "ious");
  constant meta_bytes_c : natural := (meta_bits_c + 7) / 8;
  constant width_c : positive := cfg_c.data_width;

  signal input_s, packed_s, output_s : bus_t;
  signal error_s : std_ulogic;
  signal done_s : std_ulogic_vector(0 to 2) := (others => '0');

  function mix(a, b : natural) return natural
  is
    variable x : unsigned(31 downto 0);
  begin
    x := to_unsigned(a, 32) xor rotate_left(to_unsigned(b + 16#5bd1#, 32), 16);
    x := resize(x * to_unsigned(16#045d9f3b#, 32), 32);
    x := x xor shift_right(x, 16);
    x := resize(x * to_unsigned(16#045d9f3b#, 32), 32);
    x := x xor shift_right(x, 16);
    return to_integer(x(30 downto 0));
  end function;

  function frame_beats(frame : natural) return positive
  is
  begin
    return 1 + mix(frame, salt_c + 1) mod 6;
  end function;

  -- Walks the stream: frame by frame, beat by beat, with the metadata held
  -- since its last change. Every process walks it the same way.
  type walker_t is
  record
    frame : natural;
    beat : natural;
    seq : natural;
    meta : std_ulogic_vector(meta_bits_c - 1 downto 0);
  end record;

  constant walker_init_c : walker_t := (0, 0, 0, (others => '0'));

  function done(w : walker_t) return boolean
  is
  begin
    return w.frame = frames_c;
  end function;

  -- The beat the walker stands on, as sent.
  procedure beat_at(variable w : inout walker_t; variable ret : out master_t)
  is
    variable data : byte_string(0 to width_c - 1);
    variable kept : std_ulogic_vector(0 to width_c - 1) := (others => '1');
    variable m : master_t;
    constant last : boolean := w.beat = frame_beats(w.frame) - 1;
  begin
    if w.seq = 0 or mix(w.seq, salt_c + 3) mod 4 = 0 then
      for i in w.meta'range
      loop
        w.meta(i) := to_logic(mix(w.seq * 97 + i, salt_c + 4) mod 2 = 1);
      end loop;
    end if;

    for i in data'range
    loop
      data(i) := to_byte(mix(w.seq * 64 + i, salt_c + 2) mod 256);
    end loop;

    if cfg_c.has_keep and last then
      for i in kept'range
      loop
        kept(i) := to_logic(mix(w.seq * 32 + i, salt_c + 5) mod 2 = 1);
      end loop;
      if kept = (kept'range => '0') then
        kept(width_c - 1) := '1';
      end if;
    end if;

    m := transfer_defaults(cfg_c);
    if meta_bits_c /= 0 then
      m := vector_unpack(cfg_c, "ious", w.meta);
    end if;
    m.data(0 to width_c - 1) := data;
    m.keep(0 to width_c - 1) := kept;
    m.valid := '1';
    m.last := to_logic(last);
    ret := m;
  end procedure;

  procedure advance(variable w : inout walker_t)
  is
  begin
    w.seq := w.seq + 1;
    if w.beat = frame_beats(w.frame) - 1 then
      w.beat := 0;
      w.frame := w.frame + 1;
    else
      w.beat := w.beat + 1;
    end if;
  end procedure;

  function kept_count(beat : master_t) return natural
  is
    variable count : natural := 0;
  begin
    for i in 0 to width_c - 1
    loop
      if not cfg_c.has_keep or beat.keep(i) = '1' then
        count := count + 1;
      end if;
    end loop;
    return count;
  end function;

  function kept_bytes(beat : master_t) return byte_string
  is
    variable ret : byte_string(0 to width_c - 1);
    variable count : natural := 0;
  begin
    for i in 0 to width_c - 1
    loop
      if not cfg_c.has_keep or beat.keep(i) = '1' then
        ret(count) := beat.data(i);
        count := count + 1;
      end if;
    end loop;
    return ret(0 to count - 1);
  end function;

  procedure idle(signal clock : in std_ulogic; cycles : natural)
  is
  begin
    for i in 1 to cycles
    loop
      wait until falling_edge(clock);
    end loop;
  end procedure;

begin

  source: process
    variable w : walker_t := walker_init_c;
    variable beat : master_t;
  begin
    input_s.m <= transfer_defaults(cfg_c);
    wait until reset_n_i = '1';
    wait until falling_edge(clock_i);
    while not done(w)
    loop
      beat_at(w, beat);
      send(cfg_c, clock_i, input_s.s, input_s.m, beat);
      idle(clock_i, mix(w.seq, salt_c + 6) mod 3);
      advance(w);
    end loop;
    done_s(0) <= '1';
    wait;
  end process;

  monitor: process
    variable w : walker_t := walker_init_c;
    variable beat : master_t;
    variable meta : std_ulogic_vector(meta_bytes_c * 8 - 1 downto 0);
    variable sent : std_ulogic_vector(meta_bytes_c * 8 - 1 downto 0);
    variable sent_valid : boolean := false;
    variable first : boolean := true;

    procedure expect(b : byte; user, last : boolean)
    is
    begin
      loop
        wait until rising_edge(clock_i);
        exit when packed_s.m.valid = '1' and packed_s.s.ready = '1';
      end loop;
      assert packed_s.m.data(0) = b and packed_s.m.user(0) = to_logic(user)
        and (not cfg_c.has_last or packed_s.m.last = to_logic(last))
        report "packed byte " & to_string(packed_cfg_c, packed_s.m)
        & " at frame " & integer'image(w.frame)
        & " beat " & integer'image(w.beat)
        & ", expected " & to_hex_string(b)
        & " user " & boolean'image(user) & " last " & boolean'image(last)
        severity failure;
    end procedure;
  begin
    while not done(w)
    loop
      beat_at(w, beat);
      meta := (others => '0');
      if meta_bits_c /= 0 then
        meta(meta_bits_c - 1 downto 0) := vector_pack(cfg_c, "ious", beat);
      end if;

      if meta_bytes_c /= 0
        and (not sent_valid or sent /= meta
             or (refresh_every_frame_c and first)) then
        for i in 0 to meta_bytes_c - 1
        loop
          expect(to_be(unsigned(meta))(i), i = 0, false);
        end loop;
        sent := meta;
        sent_valid := true;
      end if;

      for i in 0 to kept_count(beat) - 1
      loop
        expect(kept_bytes(beat)(i), false,
               beat.last = '1' and i = kept_count(beat) - 1);
      end loop;

      first := beat.last = '1';
      advance(w);
    end loop;
    done_s(1) <= '1';
    wait;
  end process;

  sink: process
    variable w : walker_t := walker_init_c;
    variable sent, got : master_t;
    variable count : natural;
  begin
    output_s.s <= accept(cfg_c, false);
    wait until reset_n_i = '1';
    wait until falling_edge(clock_i);
    while not done(w)
    loop
      beat_at(w, sent);
      idle(clock_i, mix(w.seq, salt_c + 7) mod 3);
      receive(cfg_c, clock_i, output_s.m, output_s.s, got);

      count := kept_count(sent);
      assert bytes(cfg_c, got)(0 to count - 1) = kept_bytes(sent)
        and id(cfg_c, got) = id(cfg_c, sent)
        and dest(cfg_c, got) = dest(cfg_c, sent)
        and user(cfg_c, got) = user(cfg_c, sent)
        and (not cfg_c.has_last or got.last = sent.last)
        and (not cfg_c.has_keep
             or got.keep(0 to width_c - 1)
             = (0 to count - 1 => '1') & (count to width_c - 1 => '0'))
        -- Strobe tells lanes of the beat sent, which only the beats keeping
        -- every byte share with the beat received.
        and (not cfg_c.has_strobe or count /= width_c
             or strobe(cfg_c, got) = strobe(cfg_c, sent))
        report "frame " & integer'image(w.frame)
        & " beat " & integer'image(w.beat)
        & ": got " & to_string(cfg_c, got)
        & ", sent " & to_string(cfg_c, sent)
        severity failure;
      advance(w);
    end loop;
    done_s(2) <= '1';
    wait;
  end process;

  assert reset_n_i /= '1' or error_s /= '1'
    report "unpacker flagged an error"
    severity failure;

  done_o <= done_s(0) and done_s(1) and done_s(2);

  packer: nsl_amba.stream_meta.axi4_stream_refresh_packer
    generic map(
      in_config_c => cfg_c,
      out_config_c => packed_cfg_c,
      refresh_every_frame_c => refresh_every_frame_c
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_i,
      in_i => input_s.m,
      in_o => input_s.s,
      out_o => packed_s.m,
      out_i => packed_s.s
      );

  unpacker: nsl_amba.stream_meta.axi4_stream_refresh_unpacker
    generic map(
      in_config_c => packed_cfg_c,
      out_config_c => cfg_c
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_i,
      in_i => packed_s.m,
      in_o => packed_s.s,
      out_o => output_s.m,
      out_i => output_s.s,
      error_o => error_s
      );

end architecture;

library ieee;
use ieee.std_logic_1164.all;

library nsl_simulation, nsl_amba;
use nsl_amba.axi4_stream.all;

entity tb is
end entity;

architecture sim of tb is

  type case_t is
  record
    cfg : config_t;
    every_frame : boolean;
  end record;

  type case_vector is array (natural range <>) of case_t;

  constant cases_c : case_vector := (
    -- Every kind of metadata, three refresh bytes, null bytes in last beats.
    (config(bytes => 4, id => 3, dest => 5, user => 9, strobe => true,
            keep => true, last => true), false),
    (config(bytes => 4, id => 3, dest => 5, user => 9, strobe => true,
            keep => true, last => true), true),
    -- No frames: the packed side has none either.
    (config(bytes => 2, user => 1), false),
    -- No metadata: data bytes alone.
    (config(bytes => 3, last => true), false),
    -- Metadata filling one byte exactly.
    (config(bytes => 1, id => 8, last => true), true)
    );

  signal clock_s, reset_n_s : std_ulogic;
  signal done_s : std_ulogic_vector(cases_c'range);

begin

  chains: for i in cases_c'range
  generate
    chain: entity work.chain
      generic map(
        cfg_c => cases_c(i).cfg,
        refresh_every_frame_c => cases_c(i).every_frame,
        frames_c => 200,
        salt_c => i * 1000
        )
      port map(
        clock_i => clock_s,
        reset_n_i => reset_n_s,
        done_o => done_s(i)
        );
  end generate;

  watchdog: process
  begin
    wait for 2 ms;
    assert false report "timeout" severity failure;
    wait;
  end process;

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

end architecture;
