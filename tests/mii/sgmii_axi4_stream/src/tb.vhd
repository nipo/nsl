library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_mii, nsl_amba, nsl_simulation, nsl_data, nsl_line_coding;
use nsl_amba.axi4_stream.all;
use nsl_data.bytestream.all;
use nsl_data.text.all;
use nsl_mii.flit.axi4_flit_cfg;
use nsl_line_coding.ibm_8b10b."=";

-- Two sgmii_axi4_stream_driver instances, linked symbol to symbol.
--
-- Checked:
-- - a frame offered before the link is up is accepted without
--   stalling and never reaches the other end,
-- - frames of 1 to 300 bytes cross in both directions, in order,
--   intact, user(0) low,
-- - a frame corrupted on the line (/V/ in place of a data byte)
--   arrives with user(0) high on its last beat, and the next one
--   is clean again,
-- - SFD strobes pulse once per frame on the line, the cycle after the
--   SFD symbol is sent or received, and never otherwise: the frame
--   dropped before link up gives none.
entity tb is
end entity;

architecture arch of tb is

  constant cfg_c : config_t := axi4_flit_cfg;

  type length_vector is array (natural range <>) of positive;
  -- Frames sent once the link is up, per direction.
  constant ab_lengths_c : length_vector := (1, 2, 60, 64, 300, 64, 17);
  constant ba_lengths_c : length_vector := (64, 5, 128);
  -- Frame on the A to B line, counted from 0 on the first start of
  -- packet, that gets one data byte replaced by /V/. The frame
  -- offered before link up never reaches the line, so this is
  -- ab_lengths_c index 3.
  constant corrupt_frame_c : natural := 3;
  constant corrupt_byte_c : natural := 20;

  constant watchdog_c : time := 400 us;

  signal clock_s, reset_n_s : std_ulogic;
  signal done_s : std_ulogic_vector(0 to 3);

  signal a_m2p_s, b_m2p_s : nsl_mii.sgmii.sgmii_m2p_t;
  signal a_p2m_s, b_p2m_s : nsl_mii.sgmii.sgmii_p2m_t;
  signal a_link_up_s, b_link_up_s : std_ulogic;

  signal a_tx_m_s, a_rx_m_s, b_tx_m_s, b_rx_m_s : master_t;
  -- SFD strobes, then their counts: A transmit, B receive, B
  -- transmit, A receive.
  signal sfd_s : std_ulogic_vector(0 to 3);
  type count_vector is array (natural range <>) of natural;
  signal sfd_count_s : count_vector(0 to 3);
  signal a_tx_s_s, a_rx_s_s, b_tx_s_s, b_rx_s_s : slave_t;

  function frame_data(seed, len : natural) return byte_string is
    variable ret : byte_string(0 to len - 1);
  begin
    for i in ret'range loop
      ret(i) := std_ulogic_vector(to_unsigned((seed * 37 + i * 13 + 5) mod 256, 8));
    end loop;
    return ret;
  end function;

  procedure frame_expect(constant label_c : string;
                         signal clock : in std_ulogic;
                         signal stream_i : in master_t;
                         signal stream_o : out slave_t;
                         constant data : byte_string;
                         constant error : boolean) is
    variable beat : master_t;
    variable index : natural := 0;
    variable user_v : std_ulogic;
  begin
    loop
      receive(cfg_c, clock, stream_i, stream_o, beat);

      assert index < data'length
        report label_c & ": longer than the " & to_string(data'length)
        & " bytes expected"
        severity failure;

      assert bytes(cfg_c, beat)(0) = data(data'left + index)
        report label_c & ": byte " & to_string(index) & " is "
        & to_string(bytes(cfg_c, beat)(0)) & ", expected "
        & to_string(data(data'left + index))
        severity failure;

      user_v := user(cfg_c, beat)(0);
      if not error then
        assert user_v = '0'
          report label_c & ": flagged in error at byte " & to_string(index)
          severity failure;
      end if;

      index := index + 1;

      if is_last(cfg_c, beat) then
        assert index = data'length
          report label_c & ": " & to_string(index) & " bytes, expected "
          & to_string(data'length)
          severity failure;

        if error then
          assert user_v = '1'
            report label_c & ": corrupted on the line but not flagged"
            severity failure;
        end if;
        exit;
      end if;
    end loop;
  end procedure;

begin

  -- The line. One register per direction, align_ready always high:
  -- no serdes, only the PCS and the frame adapters are under test.
  line: process(clock_s, reset_n_s) is
    variable frame_v, byte_v : natural;
    variable in_frame_v : boolean;
    variable symbol_v : nsl_line_coding.ibm_8b10b.data_t;
  begin
    if rising_edge(clock_s) then
      symbol_v := a_m2p_s.symbol;

      if symbol_v = nsl_line_coding.ibm_8b10b.K27_7 then
        in_frame_v := true;
        byte_v := 0;
      elsif in_frame_v and symbol_v.control = '1' then
        in_frame_v := false;
        frame_v := frame_v + 1;
      elsif in_frame_v then
        -- Preamble and SFD are 7 data symbols before the frame.
        if frame_v = corrupt_frame_c and byte_v = 7 + corrupt_byte_c then
          symbol_v := nsl_line_coding.ibm_8b10b.K30_7;
        end if;
        byte_v := byte_v + 1;
      end if;

      b_p2m_s.symbol <= symbol_v;
      a_p2m_s.symbol <= b_m2p_s.symbol;
    end if;

    if reset_n_s = '0' then
      frame_v := 0;
      byte_v := 0;
      in_frame_v := false;
      a_p2m_s.symbol <= nsl_line_coding.ibm_8b10b.K28_5;
      b_p2m_s.symbol <= nsl_line_coding.ibm_8b10b.K28_5;
    end if;
  end process;

  a_p2m_s.code_err <= '0';
  a_p2m_s.disparity_err <= '0';
  a_p2m_s.align_ready <= '1';
  a_p2m_s.clk_cor <= '0';
  b_p2m_s.code_err <= '0';
  b_p2m_s.disparity_err <= '0';
  b_p2m_s.align_ready <= '1';
  b_p2m_s.clk_cor <= '0';

  -- Each strobe must follow the SFD symbol of a frame, on the
  -- driver's side of the line, by one cycle.
  sfd_watch: for i in 0 to 3 generate
    signal symbol_s : nsl_line_coding.ibm_8b10b.data_t;
  begin
    symbol_s <= a_m2p_s.symbol when i = 0
                else b_p2m_s.symbol when i = 1
                else b_m2p_s.symbol when i = 2
                else a_p2m_s.symbol;

    watch: process(clock_s, reset_n_s) is
      variable preamble_v, expected_v : boolean;
    begin
      if rising_edge(clock_s) then
        assert (sfd_s(i) = '1') = expected_v
          report "SFD strobe " & to_string(i) & " is "
          & to_string(sfd_s(i)) & " where "
          & boolean'image(expected_v) & " is expected"
          severity failure;
        if sfd_s(i) = '1' then
          sfd_count_s(i) <= sfd_count_s(i) + 1;
        end if;

        expected_v := false;
        if symbol_s = nsl_line_coding.ibm_8b10b.K27_7 then
          preamble_v := true;
        elsif preamble_v and symbol_s.control = '0'
          and symbol_s.data = x"d5" then
          preamble_v := false;
          expected_v := true;
        elsif symbol_s.control = '1' then
          preamble_v := false;
        end if;
      end if;

      if reset_n_s = '0' then
        preamble_v := false;
        expected_v := false;
        sfd_count_s(i) <= 0;
      end if;
    end process;
  end generate;

  a_tx: process is
  begin
    done_s(0) <= '0';
    a_tx_m_s <= transfer_defaults(cfg_c);
    wait until reset_n_s = '1';
    wait until falling_edge(clock_s);

    packet_send(cfg_c, clock_s, a_tx_s_s, a_tx_m_s,
                frame_data(99, 80));
    assert a_link_up_s = '0'
      report "the link came up before the early frame was taken, "
      & "the drop is not tested"
      severity failure;

    wait until a_link_up_s = '1' and b_link_up_s = '1';
    wait until falling_edge(clock_s);

    for i in ab_lengths_c'range loop
      packet_send(cfg_c, clock_s, a_tx_s_s, a_tx_m_s,
                  frame_data(i, ab_lengths_c(i)));
    end loop;

    done_s(0) <= '1';
    wait;
  end process;

  b_rx: process is
  begin
    done_s(1) <= '0';
    b_rx_s_s <= accept(cfg_c, false);
    wait until reset_n_s = '1';

    for i in ab_lengths_c'range loop
      if i = corrupt_frame_c then
        -- /V/ is an error flit, not a byte: the corrupted byte is
        -- missing from the packet.
        frame_expect("A to B frame " & to_string(i), clock_s, b_rx_m_s, b_rx_s_s,
                     frame_data(i, ab_lengths_c(i))(0 to corrupt_byte_c - 1)
                     & frame_data(i, ab_lengths_c(i))(corrupt_byte_c + 1 to ab_lengths_c(i) - 1),
                     true);
      else
        frame_expect("A to B frame " & to_string(i), clock_s, b_rx_m_s, b_rx_s_s,
                     frame_data(i, ab_lengths_c(i)), false);
      end if;
    end loop;

    wait for 1 us;
    assert sfd_count_s(0) = ab_lengths_c'length
      and sfd_count_s(1) = ab_lengths_c'length
      report "A to B SFD strobes: " & to_string(sfd_count_s(0))
      & " sent, " & to_string(sfd_count_s(1)) & " received, "
      & to_string(ab_lengths_c'length) & " frames"
      severity failure;

    done_s(1) <= '1';
    wait;
  end process;

  b_tx: process is
  begin
    done_s(2) <= '0';
    b_tx_m_s <= transfer_defaults(cfg_c);
    wait until a_link_up_s = '1' and b_link_up_s = '1';
    wait until falling_edge(clock_s);

    for i in ba_lengths_c'range loop
      packet_send(cfg_c, clock_s, b_tx_s_s, b_tx_m_s,
                  frame_data(100 + i, ba_lengths_c(i)));
    end loop;

    done_s(2) <= '1';
    wait;
  end process;

  a_rx: process is
  begin
    done_s(3) <= '0';
    a_rx_s_s <= accept(cfg_c, false);
    wait until reset_n_s = '1';

    for i in ba_lengths_c'range loop
      frame_expect("B to A frame " & to_string(i), clock_s, a_rx_m_s, a_rx_s_s,
                   frame_data(100 + i, ba_lengths_c(i)), false);
    end loop;

    wait for 1 us;
    assert sfd_count_s(2) = ba_lengths_c'length
      and sfd_count_s(3) = ba_lengths_c'length
      report "B to A SFD strobes: " & to_string(sfd_count_s(2))
      & " sent, " & to_string(sfd_count_s(3)) & " received, "
      & to_string(ba_lengths_c'length) & " frames"
      severity failure;

    done_s(3) <= '1';
    wait;
  end process;

  watchdog: process is
  begin
    wait for watchdog_c;
    assert false
      report "timeout, done = " & to_string(done_s)
      & ", link up A " & to_string(a_link_up_s)
      & " B " & to_string(b_link_up_s)
      severity failure;
    wait;
  end process;

  a: nsl_mii.sgmii.sgmii_axi4_stream_driver
    generic map(
      link_timer_c => 200
      )
    port map(
      reset_n_i => reset_n_s,
      clock_i => clock_s,
      sgmii_o => a_m2p_s,
      sgmii_i => a_p2m_s,
      link_up_o => a_link_up_s,
      tx_sfd_o => sfd_s(0),
      rx_sfd_o => sfd_s(3),
      rx_o => a_rx_m_s,
      rx_i => a_rx_s_s,
      tx_i => a_tx_m_s,
      tx_o => a_tx_s_s
      );

  b: nsl_mii.sgmii.sgmii_axi4_stream_driver
    generic map(
      link_timer_c => 200
      )
    port map(
      reset_n_i => reset_n_s,
      clock_i => clock_s,
      sgmii_o => b_m2p_s,
      sgmii_i => b_p2m_s,
      link_up_o => b_link_up_s,
      tx_sfd_o => sfd_s(2),
      rx_sfd_o => sfd_s(1),
      rx_o => b_rx_m_s,
      rx_i => b_rx_s_s,
      tx_i => b_tx_m_s,
      tx_o => b_tx_s_s
      );

  driver: nsl_simulation.driver.simulation_driver
    generic map(
      clock_count => 1,
      reset_count => 1,
      done_count => done_s'length
      )
    port map(
      clock_period(0) => 8 ns,
      reset_duration(0) => 34 ns,
      reset_n_o(0) => reset_n_s,
      clock_o(0) => clock_s,
      done_i => done_s
      );

end architecture;
