library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_simulation, nsl_bnoc, nsl_mii, nsl_data;
use nsl_data.bytestream.all;
use nsl_simulation.logging.all;

-- mii_flit_to_committed fed with a flit stream, one flit every
-- period_c cycles, frames separated by the minimum inter-frame gap.
--
-- Checked, on the committed side:
-- - frames of 1, 2 and 64 bytes, after a long frame and after each
--   other, come out on their own, intact, then a status beat with
--   bit 0 set,
-- - a preamble of a single 0x55 is enough,
-- - carrier extension (0x0f) after the data is ignored,
-- - an error flit in the data, or carrier extension with error
--   (0x1f), gives a status beat with bit 0 clear,
-- - a frame whose preamble is broken never comes out,
-- - a frame ending right after its SFD gives one byte, then a status
--   beat with bit 0 clear,
-- - backpressure long enough to overflow the frame gives a status
--   beat with bit 0 clear, and the next frame is intact,
-- - nothing comes out after the last frame.
entity tb is
end tb;

architecture arch of tb is

  type kind_t is (
    -- Plain frame, must come out intact with a good status.
    GOOD,
    -- Preamble of a single 0x55 before the SFD.
    SHORT_PREAMBLE,
    -- One data flit in the middle carries error.
    DATA_ERROR,
    -- Followed by carrier extension flits (0x0f).
    CARRIER_EXTEND,
    -- Followed by carrier extension with error flits (0x1f).
    CARRIER_EXTEND_ERROR,
    -- Preamble broken before the SFD: the frame never comes out.
    BAD_PREAMBLE,
    -- Ends right after its SFD, without any data byte: one byte then a
    -- bad status. The length is ignored.
    ZERO_LENGTH,
    -- The checker stalls the committed side long enough to overflow.
    OVERFLOW
    );

  type frame_t is
  record
    kind : kind_t;
    length : positive;
    -- Cycles per flit, valid_i is asserted on the first one.
    period : positive;
  end record;

  type frame_vector is array (natural range <>) of frame_t;

  constant frames_c : frame_vector := (
    (GOOD, 64, 1),
    (GOOD, 1, 1),
    (GOOD, 2, 1),
    (GOOD, 64, 1),
    (GOOD, 2, 1),
    (GOOD, 1, 1),
    (SHORT_PREAMBLE, 20, 1),
    (DATA_ERROR, 30, 1),
    (GOOD, 10, 1),
    (CARRIER_EXTEND, 10, 1),
    (CARRIER_EXTEND_ERROR, 10, 1),
    (BAD_PREAMBLE, 20, 1),
    (GOOD, 5, 1),
    (ZERO_LENGTH, 1, 1),
    (GOOD, 1, 1),
    (ZERO_LENGTH, 1, 1),
    (ZERO_LENGTH, 1, 1),
    (GOOD, 7, 1),
    (OVERFLOW, 40, 1),
    (GOOD, 60, 1),
    (GOOD, 64, 4),
    (GOOD, 1, 4),
    (GOOD, 2, 4),
    (DATA_ERROR, 10, 4),
    (ZERO_LENGTH, 1, 4),
    (GOOD, 3, 4)
    );

  constant pre_count_c : natural := 7;
  -- Idle flits between frames: 96 bit times.
  constant ipg_flits_c : natural := 12;
  -- Committed side stall for OVERFLOW frames, in cycles. The DUT
  -- buffers 2 bytes and takes one per cycle at period 1.
  constant stall_cycles_c : natural := 8;

  constant watchdog_c : time := 200 us;

  signal clock_s, reset_n_s : std_ulogic;
  signal done_s : std_ulogic_vector(0 to 1);
  signal flit_s : nsl_mii.flit.mii_flit_t;
  signal valid_s : std_ulogic;
  signal committed_s : nsl_bnoc.committed.committed_bus;

  function frame_byte(f, i : natural) return byte is
  begin
    return to_byte((f * 7 + i * 13 + 5) mod 256);
  end function;

  -- Frames that come out with their data intact.
  function data_checked(k : kind_t) return boolean is
  begin
    return k = GOOD or k = SHORT_PREAMBLE or k = CARRIER_EXTEND
      or k = CARRIER_EXTEND_ERROR;
  end function;

  function status_good(k : kind_t) return boolean is
  begin
    return k = GOOD or k = SHORT_PREAMBLE or k = CARRIER_EXTEND;
  end function;

  function frame_label(f : natural) return string is
  begin
    return "Frame " & integer'image(f) & " ("
      & kind_t'image(frames_c(f).kind) & ", "
      & integer'image(frames_c(f).length) & " bytes, period "
      & integer'image(frames_c(f).period) & ")";
  end function;

begin

  source: process
    procedure put(d : byte; v, e : std_ulogic; period : positive) is
    begin
      for c in 0 to period - 1
      loop
        wait until falling_edge(clock_s);
        flit_s.data <= d;
        flit_s.valid <= v;
        flit_s.error <= e;
        if c = 0 then
          valid_s <= '1';
        else
          valid_s <= '0';
        end if;
      end loop;
    end procedure;

    variable p : positive;
    variable k : kind_t;
  begin
    done_s(0) <= '0';
    flit_s.data <= x"00";
    flit_s.valid <= '0';
    flit_s.error <= '0';
    valid_s <= '0';
    wait until reset_n_s = '1';

    for i in 0 to ipg_flits_c - 1
    loop
      put(x"00", '0', '0', 1);
    end loop;

    for f in frames_c'range
    loop
      p := frames_c(f).period;
      k := frames_c(f).kind;

      if k = SHORT_PREAMBLE then
        put(x"55", '1', '0', p);
      elsif k = BAD_PREAMBLE then
        for i in 0 to 2
        loop
          put(x"55", '1', '0', p);
        end loop;
        put(x"aa", '1', '0', p);
      else
        for i in 0 to pre_count_c - 1
        loop
          put(x"55", '1', '0', p);
        end loop;
      end if;

      if k /= BAD_PREAMBLE then
        put(x"d5", '1', '0', p);
      end if;

      for i in 0 to frames_c(f).length - 1
      loop
        exit when k = ZERO_LENGTH;
        if k = BAD_PREAMBLE then
          -- Below 0x80, so never an SFD the DUT could resync on.
          put(to_byte(i mod 128), '1', '0', p);
        elsif k = DATA_ERROR and i = frames_c(f).length / 2 then
          put(frame_byte(f, i), '1', '1', p);
        else
          put(frame_byte(f, i), '1', '0', p);
        end if;
      end loop;

      if k = CARRIER_EXTEND then
        for i in 0 to 2
        loop
          put(x"0f", '0', '1', p);
        end loop;
      elsif k = CARRIER_EXTEND_ERROR then
        for i in 0 to 2
        loop
          put(x"1f", '0', '1', p);
        end loop;
      end if;

      for i in 0 to ipg_flits_c - 1
      loop
        put(x"00", '0', '0', p);
      end loop;
    end loop;

    wait until falling_edge(clock_s);
    valid_s <= '0';
    done_s(0) <= '1';
    wait;
  end process;

  dut: nsl_mii.flit.mii_flit_to_committed
    port map(
      clock_i => clock_s,
      reset_n_i => reset_n_s,
      flit_i => flit_s,
      valid_i => valid_s,
      committed_o => committed_s.req,
      committed_i => committed_s.ack
      );

  checker: process
    procedure get_beat(variable data : out byte; variable last : out std_ulogic) is
    begin
      loop
        wait until rising_edge(clock_s);
        exit when committed_s.req.valid = '1' and committed_s.ack.ready = '1';
      end loop;
      data := committed_s.req.data;
      last := committed_s.req.last;
    end procedure;

    variable d : byte;
    variable l : std_ulogic;
    variable count : natural;
    variable k : kind_t;
  begin
    done_s(1) <= '0';
    committed_s.ack.ready <= '0';
    wait until reset_n_s = '1';
    wait until falling_edge(clock_s);
    committed_s.ack.ready <= '1';

    for f in frames_c'range
    loop
      k := frames_c(f).kind;
      next when k = BAD_PREAMBLE;

      count := 0;
      loop
        get_beat(d, l);
        exit when l = '1';

        if data_checked(k) then
          assert count < frames_c(f).length
            report frame_label(f) & ": longer than expected"
            severity failure;
          assert d = frame_byte(f, count)
            report frame_label(f) & ": byte " & integer'image(count) & " is "
            & integer'image(to_integer(unsigned(d))) & ", expected "
            & integer'image(to_integer(unsigned(frame_byte(f, count))))
            severity failure;
        end if;
        count := count + 1;

        if k = OVERFLOW and count = 1 then
          wait until falling_edge(clock_s);
          committed_s.ack.ready <= '0';
          for c in 1 to stall_cycles_c
          loop
            wait until falling_edge(clock_s);
          end loop;
          committed_s.ack.ready <= '1';
        end if;
      end loop;

      if data_checked(k) then
        assert count = frames_c(f).length
          report frame_label(f) & ": " & integer'image(count) & " bytes"
          severity failure;
      elsif k = ZERO_LENGTH then
        assert count = 1
          report frame_label(f) & ": " & integer'image(count)
          & " bytes, expected 1"
          severity failure;
      end if;

      if status_good(k) then
        assert d(0) = '1'
          report frame_label(f) & ": status bad, expected good"
          severity failure;
      else
        assert d(0) = '0'
          report frame_label(f) & ": status good, expected bad"
          severity failure;
      end if;
    end loop;

    -- Nothing more may come out once the source is done.
    if done_s(0) /= '1' then
      wait until done_s(0) = '1';
    end if;
    for c in 1 to 100
    loop
      wait until rising_edge(clock_s);
      assert committed_s.req.valid = '0'
        report "Extra beat after the last frame"
        severity failure;
    end loop;

    log_info("mii_flit_to_committed: " & integer'image(frames_c'length)
             & " frames checked");
    done_s(1) <= '1';
    wait;
  end process;

  watchdog: process
  begin
    wait for watchdog_c;
    assert false
      report "timeout, not every frame came out"
      severity failure;
    wait;
  end process;

  simdrv: nsl_simulation.driver.simulation_driver
    generic map(clock_count => 1, reset_count => 1, done_count => 2)
    port map(clock_period(0) => 8 ns, reset_duration(0) => 32 ns,
             reset_n_o(0) => reset_n_s, clock_o(0) => clock_s, done_i => done_s);

end architecture;
