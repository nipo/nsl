library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_ntdp, nsl_data, nsl_clocking, nsl_simulation;
use nsl_ntdp.ntdp.all;
use nsl_ntdp.framer.all;
use nsl_data.bytestream.all;
use nsl_data.crc.all;
use nsl_data.text.all;
use nsl_simulation.logging.all;

entity tb is
end tb;

architecture arch of tb is

  -- Byte-slot period on the simulated link, in clock cycles.
  constant byte_period_c : positive := 4;

  function make_frame(time_valid : std_ulogic;
                      sec : unsigned(47 downto 0);
                      ns : natural;
                      seq : natural;
                      sideband : byte_string) return frame_t is
    variable r : frame_t := frame_zero_c;
  begin
    r.time_valid      := time_valid;
    r.second          := sec;
    r.nanosecond      := to_unsigned(ns, r.nanosecond'length);
    r.sequence        := to_unsigned(seq, 8);
    r.sideband_length := sideband'length;
    for i in 0 to sideband'length-1 loop
      r.sideband(i) := sideband(sideband'left + i);
    end loop;
    return r;
  end function;

  -- Golden vector, packed by an independent Python model of the spec.
  constant golden_frame_c : frame_t := make_frame(
    '1', x"0123456789ab", 999_999_999, 16#42#, from_hex("deadbe"));
  constant golden_bytes_c : byte_string := from_hex(
    "100123456789ab3b9ac9ff4203deadbe00000000000000000000000059e9");

  type frame_array_t is array (natural range <>) of frame_t;

  constant frames_c : frame_array_t(0 to 4) := (
    0 => golden_frame_c,
    1 => make_frame('1', x"000065a1b2c3", 0, 16#43#, null_byte_string),
    2 => make_frame('0', x"000000000000", 0, 16#44#, from_hex("00112233445566778899aabbccddee")),
    3 => make_frame('1', x"ffffffffffff", 999_999_999, 16#ff#, from_hex("5a")),
    4 => make_frame('1', x"000065a1b2c4", 500_000_000, 16#00#, from_hex("0102030405"))
    );

  -- Stream disturbances, per frame index.
  --  corrupt: one bit of byte 17 is flipped on the link -> error_o.
  --  truncate: frame is cut after 10 bytes, next frame restarts -> nothing.
  constant corrupt_c  : std_ulogic_vector(frames_c'range) := "00100";
  constant truncate_c : std_ulogic_vector(frames_c'range) := "00010";

  signal s_clk          : std_ulogic_vector(0 to 0);
  signal s_resetn_clk   : std_ulogic;
  signal s_resetn_async : std_ulogic;
  signal s_done         : std_ulogic_vector(0 to 0);

  signal s_tx_frame : frame_t := frame_zero_c;
  signal s_tx_valid, s_tx_ready : std_ulogic;
  signal s_tx_byte : byte;
  signal s_tx_last, s_tx_bvalid, s_tx_bready : std_ulogic;

  signal s_rx_byte : byte;
  signal s_rx_first, s_rx_valid : std_ulogic;
  signal s_abort : std_ulogic := '0';
  signal s_frame_index : natural := 0;

  signal s_rx_frame : frame_t;
  signal s_rx_fvalid, s_rx_ferror : std_ulogic;

  signal s_verifier_done : std_ulogic := '0';

  procedure check(cond : boolean; msg : string) is
  begin
    assert cond report msg severity failure;
  end procedure;

begin

  rs0 : nsl_clocking.async.async_edge port map(
    data_i  => s_resetn_async,
    data_o  => s_resetn_clk,
    clock_i => s_clk(0));

  -- Pure function checks against the spec, before any simulation
  -- time elapses.
  statics : process
    constant p : frame_bytes_t := pack(golden_frame_c);
    variable b : frame_bytes_t;
    variable f : frame_t;
    constant check_value : byte_string := crc_spill(
      crc_params_c,
      crc_update(crc_params_c, crc_init(crc_params_c),
                 to_byte_string("123456789")));
  begin
    check(check_value = from_hex("8d32"),
          "CRC check value mismatch: " & to_string(check_value));

    check(p = golden_bytes_c,
          "pack does not match golden vector: " & to_string(p));
    check(frame_is_valid(p), "golden frame not valid");
    check(unpack(p) = golden_frame_c, "unpack(pack(f)) /= f");

    for i in frames_c'range loop
      check(unpack(pack(frames_c(i))) = frames_c(i),
            "round trip failed for frame " & integer'image(i));
    end loop;

    -- Every single bit flip is detected.
    for i in 0 to frame_size_c * 8 - 1 loop
      b := p;
      b(i / 8)(i mod 8) := not b(i / 8)(i mod 8);
      check(not frame_is_valid(b),
            "bit flip " & integer'image(i) & " not detected");
    end loop;

    -- Field-level validity.
    b := golden_bytes_c;
    b(header_offset_c)(0) := '1';
    check(not payload_is_valid(b(0 to payload_size_c-1)), "bad version accepted");

    b := golden_bytes_c;
    b(length_offset_c) := x"10";
    check(not payload_is_valid(b(0 to payload_size_c-1)), "length 16 accepted");

    f := golden_frame_c;
    b := pack(f);
    b(nanosecond_offset_c to nanosecond_offset_c+3) := from_hex("3b9aca00");
    check(not payload_is_valid(b(0 to payload_size_c-1)), "ns = 1e9 accepted");
    b(header_offset_c)(header_time_valid_c) := '0';
    check(payload_is_valid(b(0 to payload_size_c-1)),
          "ns ignored when time invalid, should be accepted");

    -- Sideband bytes beyond length are zeroed.
    f := make_frame('1', x"000000000001", 1, 1, from_hex("aa"));
    f.sideband(1) := x"55";
    b := pack(f);
    check(b(sideband_offset_c + 1) = x"00", "sideband tail not zeroed");

    log_info("statics", "OK");
    wait;
  end process;

  framer : nsl_ntdp.framer.ntdp_framer
    port map(
      clock_i   => s_clk(0),
      reset_n_i => s_resetn_clk,
      frame_i   => s_tx_frame,
      valid_i   => s_tx_valid,
      ready_o   => s_tx_ready,
      byte_o    => s_tx_byte,
      last_o    => s_tx_last,
      valid_o   => s_tx_bvalid,
      ready_i   => s_tx_bready
      );

  -- Simulated transport: takes one byte every byte_period_c cycles,
  -- flags the first byte of each frame, optionally corrupts or
  -- truncates.
  link : process(s_clk(0)) is
    variable counter : natural range 0 to byte_period_c-1 := 0;
    variable index : natural range 0 to frame_size_c-1 := 0;
    variable b : byte;
  begin
    if rising_edge(s_clk(0)) then
      s_tx_bready <= '0';
      s_rx_valid <= '0';

      if s_resetn_clk = '0' then
        counter := 0;
        index := 0;
      elsif counter /= byte_period_c-1 then
        counter := counter + 1;
      elsif s_tx_bvalid = '1' and s_tx_bready = '0' then
        counter := 0;
        s_tx_bready <= '1';

        b := s_tx_byte;
        if corrupt_c(s_frame_index) = '1' and index = 17 then
          b(3) := not b(3);
        end if;

        -- Truncated frame: bytes past 10 are consumed from the framer
        -- but never reach the unframer.
        if not (truncate_c(s_frame_index) = '1' and index >= 10) then
          s_rx_byte <= b;
          s_rx_valid <= '1';
          if index = 0 then
            s_rx_first <= '1';
          else
            s_rx_first <= '0';
          end if;
        end if;

        if s_tx_last = '1' then
          index := 0;
        else
          index := index + 1;
        end if;
      end if;
    end if;
  end process;

  unframer : nsl_ntdp.framer.ntdp_unframer
    port map(
      clock_i   => s_clk(0),
      reset_n_i => s_resetn_clk,
      byte_i    => s_rx_byte,
      first_i   => s_rx_first,
      valid_i   => s_rx_valid,
      frame_o   => s_rx_frame,
      valid_o   => s_rx_fvalid,
      error_o   => s_rx_ferror
      );

  stim : process
  begin
    s_tx_valid <= '0';

    wait until rising_edge(s_clk(0)) and s_resetn_clk = '1';

    -- Garbage bytes without first: must be ignored.
    for i in 0 to 5 loop
      wait until rising_edge(s_clk(0));
    end loop;

    for i in frames_c'range loop
      s_frame_index <= i;
      s_tx_frame <= frames_c(i);
      s_tx_valid <= '1';
      wait until rising_edge(s_clk(0)) and s_tx_ready = '1';
      s_tx_valid <= '0';
      wait until rising_edge(s_clk(0));
      -- Keep frame index until this frame is fully consumed.
      wait until rising_edge(s_clk(0)) and s_tx_ready = '1';
    end loop;

    while s_verifier_done /= '1' loop
      wait until rising_edge(s_clk(0));
    end loop;

    s_done <= "1";
    wait;
  end process;

  verifier : process
    variable idx : natural := 0;
    variable errors : natural := 0;
  begin
    s_verifier_done <= '0';

    while idx <= frames_c'high loop
      -- Skip frames that should not come out.
      if truncate_c(idx) = '1' then
        idx := idx + 1;
        next;
      end if;

      wait until rising_edge(s_clk(0)) and (s_rx_fvalid = '1' or s_rx_ferror = '1');

      if corrupt_c(idx) = '1' then
        check(s_rx_ferror = '1', "frame " & integer'image(idx) & ": expected error");
        log_info("frame", "#" & integer'image(idx) & " rejected as expected");
        errors := errors + 1;
      else
        check(s_rx_fvalid = '1', "frame " & integer'image(idx) & ": unexpected error");
        check(s_rx_frame = frames_c(idx), "frame " & integer'image(idx) & ": mismatch");
        log_info("frame", "#" & integer'image(idx) & " OK");
      end if;
      idx := idx + 1;
    end loop;

    -- Nothing more must come out.
    for i in 0 to frame_size_c * byte_period_c * 2 loop
      wait until rising_edge(s_clk(0));
      check(s_rx_fvalid = '0' and s_rx_ferror = '0', "spurious unframer output");
    end loop;

    s_verifier_done <= '1';
    wait;
  end process;

  driver : nsl_simulation.driver.simulation_driver
    generic map(
      clock_count => 1,
      reset_count => 1,
      done_count  => s_done'length
      )
    port map(
      clock_period(0)   => 10 ns,
      reset_duration(0) => 100 ns,
      reset_n_o(0)      => s_resetn_async,
      clock_o           => s_clk,
      done_i            => s_done
      );

end;
