library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_jesd204, nsl_transceiver, nsl_data, nsl_simulation;
use nsl_data.bytestream.all;
use nsl_jesd204.jesd204.all;
use nsl_jesd204.link.all;
use nsl_simulation.logging.all;

-- One lane, transmitter to receiver through a channel that breaks
-- bits at known places. Every word received is compared to the one
-- sent, and error flags to where bits were broken.
entity lane_checker is
  generic(
    name_c : string;
    config_c : nsl_jesd204.jesd204.config_t;
    -- 8b/10b: octets words are off by on the receive side
    skew_c : natural := 0;
    -- Clock cycles between two words
    interval_c : positive := 1;
    word_count_c : positive := 4000
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;
    done_o : out std_ulogic
    );
end entity;

architecture beh of lane_checker is

  constant width_c : positive := config_c.lane_octet_count;
  constant is_64b66b_c : boolean := config_c.encoding = JESD204_64B66B;
  constant first_error_c : natural := 1280;

  signal tx_m : nsl_transceiver.lane.tx_master_t;
  signal tx_s : nsl_transceiver.lane.tx_slave_t := nsl_transceiver.lane.null_tx_slave_c;
  signal rx_m : nsl_transceiver.lane.rx_master_t := nsl_transceiver.lane.null_rx_master_c;
  signal word_s : rx_word_t;
  signal status_s : rx_status_t;
  signal data_s : byte_string(0 to width_c-1);
  signal take_s, sync_n_s : std_ulogic;
  signal taken, sent : natural := 0;
  signal corrected_count : natural := 0;

  -- Words repeat themselves half of the time, for frames to end
  -- like the one before.
  function reference(n : natural) return byte_string
  is
    variable ret : byte_string(0 to width_c-1);
  begin
    for i in ret'range loop
      if (n / 8) mod 2 = 1 then
        ret(i) := x"55";
      else
        ret(i) := std_ulogic_vector(to_unsigned(
          ((n mod 65536) * 167 + (n / 7) * 59 + i * 31) mod 256, 8));
      end if;
    end loop;
    return ret;
  end function;

  -- 64b/66b: every 4th multiblock gets errors
  function injection(n : natural) return natural
  is
  begin
    return (n - first_error_c) / 128;
  end function;

  function is_hit(multiblock : integer) return boolean
  is
  begin
    return multiblock >= first_error_c / 32
      and (multiblock - first_error_c / 32) mod 4 = 0;
  end function;

  -- Errors for word n, sync header last
  function broken_bits(n : natural) return std_ulogic_vector
  is
    variable ret : std_ulogic_vector(0 to 65) := (others => '0');
    variable k, first, pattern : natural;
  begin
    if n < first_error_c then
      return ret;
    end if;
    k := injection(n);
    if (n / 32 - first_error_c / 32) mod 4 = 0 and k mod 5 /= 3 then
      -- A burst of 9 bits at most, anywhere, at both ends first
      pattern := (k * 37) mod 256 * 2 + 1;
      case k is
        when 0 => first := 0;
        when 1 => first := 2047;
        when 2 => first := 2040;
        when 5 => first := 60;
        when others => first := (k * 1237) mod 2048;
      end case;
      for b in 0 to 8 loop
        if (pattern / 2**b) mod 2 = 1 and (first + b) / 64 = n mod 32 then
          ret((first + b) mod 64) := '1';
        end if;
      end loop;
      -- Too far apart to correct. This distance never looks like a
      -- correctable burst with the patterns above.
      if k mod 5 = 4 and (first + 1001) mod 2048 / 64 = n mod 32 then
        ret((first + 1001) mod 64) := '1';
      end if;
    end if;
    -- Parity wrong, data right
    if (n / 32 - first_error_c / 32) mod 4 = 1 and k mod 5 = 3 then
      if n mod 32 = k mod 3 then
        ret(64 to 65) := "11";
      end if;
    end if;
    return ret;
  end function;

  -- What the receiver has to tell about a multiblock
  function is_flagged(multiblock : integer) return boolean
  is
    variable k : natural;
  begin
    if not is_hit(multiblock) then
      return false;
    end if;
    k := injection(multiblock * 32);
    case config_c.check is
      when JESD204_CHECK_NONE => return false;
      when JESD204_CHECK_FEC => return k mod 5 = 4;
      when others => return true;
    end case;
  end function;

begin

  assert config_c.encoding = JESD204_8B10B or skew_c = 0
    severity failure;

  rx: if is_64b66b_c generate
    receiver: nsl_jesd204.link.lane_receiver_64b66b
      generic map(config_c => config_c)
      port map(
        clock_i => clock_i, reset_n_i => reset_n_i, enable_i => '1',
        lane_i => rx_m, lane_o => open,
        word_o => word_s, status_o => status_s);
    transmitter: nsl_jesd204.link.lane_transmitter_64b66b
      generic map(config_c => config_c, lane_c => 0)
      port map(
        clock_i => clock_i, reset_n_i => reset_n_i,
        data_i => data_s, take_o => take_s,
        lane_o => tx_m, lane_i => tx_s);
  end generate;

  rx8: if not is_64b66b_c generate
    receiver: nsl_jesd204.link.lane_receiver_8b10b
      generic map(config_c => config_c)
      port map(
        clock_i => clock_i, reset_n_i => reset_n_i, enable_i => '1',
        lane_i => rx_m, lane_o => open,
        word_o => word_s, status_o => status_s);
    transmitter: nsl_jesd204.link.lane_transmitter_8b10b
      generic map(config_c => config_c, lane_c => 0)
      port map(
        clock_i => clock_i, reset_n_i => reset_n_i,
        sync_n_i => sync_n_s,
        data_i => data_s, take_o => take_s,
        lane_o => tx_m, lane_i => tx_s);
  end generate;

  data_s <= reference(taken);

  source: process
    variable t : boolean;
  begin
    wait until rising_edge(clock_i);
    t := take_s = '1' and reset_n_i = '1';
    wait until falling_edge(clock_i);
    if t then
      taken <= taken + 1;
    end if;
  end process;

  pace: process
  begin
    for i in 1 to interval_c loop
      wait until falling_edge(clock_i);
      tx_s.ready <= '0';
    end loop;
    tx_s.ready <= '1';
  end process;

  -- Word on tx_m is consumed in cycles ready is high
  channel: process
    variable octets, last_octets : byte_string(0 to width_c-1) := (others => x"00");
    variable k, last_k : std_ulogic_vector(0 to width_c-1) := (others => '0');
    variable d : byte_string(0 to 2*width_c-1);
    variable c : std_ulogic_vector(0 to 2*width_c-1);
    variable broken : std_ulogic_vector(0 to 65);
    variable valid : boolean;
    variable hdr : std_ulogic_vector(0 to 1);
    variable break_count : natural := 0;
  begin
    wait until rising_edge(clock_i);
    valid := tx_m.valid = '1' and tx_s.ready = '1' and reset_n_i = '1';
    for i in octets'range loop
      octets(i) := tx_m.data(i);
      k(i) := tx_m.aux(i)(0);
    end loop;
    hdr := tx_m.aux(0)(0) & tx_m.aux(0)(1);
    wait until falling_edge(clock_i);
    rx_m.pcs_aligned <= '1';
    rx_m.valid <= '0';
    if valid then
      rx_m.valid <= '1';
      d := last_octets & octets;
      c := last_k & k;
      last_octets := octets;
      last_k := k;
      if is_64b66b_c then
        broken := broken_bits(sent);
        for i in octets'range loop
          for b in 0 to 7 loop
            rx_m.data(i)(b) <= octets(i)(b) xor broken(i*8+b);
          end loop;
          rx_m.aux(i) <= (others => '0');
        end loop;
        rx_m.aux(0)(0) <= hdr(0) xor broken(64);
        rx_m.aux(0)(1) <= hdr(1) xor broken(65);
        sent <= sent + 1;
      else
        for i in octets'range loop
          rx_m.data(i) <= d(width_c - skew_c + i);
          rx_m.aux(i) <= (others => '0');
          rx_m.aux(i)(0) <= c(width_c - skew_c + i);
        end loop;
        -- A code error once in a while, on octet 0
        sent <= sent + 1;
        if sent > first_error_c and sent mod 211 = 0 then
          rx_m.data(0) <= x"a5";
          rx_m.aux(0)(1) <= '1';
        end if;
      end if;
    end if;
  end process;

  sync_n_s <= status_s.locked;

  check: process
    variable n : natural := 0;
    variable started : boolean := false;
    variable flagged, expected_flag : boolean;
    variable words, flags : natural := 0;
    variable limit : natural := 0;
    variable expected : byte_string(0 to width_c-1);
    variable corrected : natural := 0;
  begin
    done_o <= '0';
    while words < word_count_c loop
      wait until rising_edge(clock_i);
      limit := limit + 1;
      assert limit < word_count_c * interval_c * 2 + 20000
        report name_c & ": timeout" severity failure;
      if status_s.corrected = '1' then
        corrected := corrected + 1;
      end if;
      assert status_s.mismatch /= '1' or not started
        report name_c & ": configuration mismatch" severity failure;

      if word_s.valid = '1' then
        if not started then
          assert word_s.start = '1'
            report name_c & ": does not begin on a start" severity failure;
          started := true;
          if is_64b66b_c then
            -- Find which one it is, on a boundary
            n := multiframe_word_count(config_c);
            while word_s.data(0 to width_c-1) /= reference(n) loop
              n := n + multiframe_word_count(config_c);
              if n > first_error_c then
                exit;
              end if;
            end loop;
            if n > first_error_c then
              started := false;
            end if;
          else
            n := 0;
          end if;
        end if;

        if started then
          flagged := word_s.error(0 to width_c-1) /= (0 to width_c-1 => '0');
          expected := reference(n);
          if is_64b66b_c then
            assert (word_s.start = '1') = (n mod multiframe_word_count(config_c) = 0)
              report name_c & ": start is misplaced, word " & integer'image(n) severity failure;
            expected_flag := is_flagged(n / 32)
                             or (n mod 32 = 0 and is_flagged(n / 32 - 1));
            assert flagged = expected_flag
              report name_c & ": error flag of word " & integer'image(n)
              & " is " & boolean'image(flagged) severity failure;
            assert flagged or word_s.data(0 to width_c-1) = expected
              or (config_c.check = JESD204_CHECK_NONE and is_hit(n / 32))
              or (config_c.check = JESD204_CHECK_NONE and n mod 32 = 0 and is_hit(n / 32 - 1))
              report name_c & ": word " & integer'image(n) & " is wrong" severity failure;
          else
            for i in expected'range loop
              assert word_s.error(i) = '1' or word_s.data(i) = expected(i)
                report name_c & ": word " & integer'image(n)
                & " octet " & integer'image(i) & " is wrong" severity failure;
            end loop;
          end if;
          if flagged then
            flags := flags + 1;
          end if;
          n := n + 1;
          words := words + 1;
        end if;
      end if;
    end loop;

    log_info(name_c & ": " & integer'image(words) & " words, "
             & integer'image(flags) & " flagged, "
             & integer'image(corrected) & " multiblocks corrected");
    assert (config_c.check = JESD204_CHECK_NONE and is_64b66b_c) or flags > 5
      report name_c & ": no error was seen" severity failure;
    assert not is_64b66b_c or n > first_error_c + 10 * 128
      report name_c & ": too short" severity failure;
    assert (config_c.check = JESD204_CHECK_FEC) = (corrected > 5)
      report name_c & ": corrections" severity failure;
    if not is_64b66b_c then
      -- One octet broken, and two more to descramble
      assert flags <= 2 * (n / 211 + 1) * ((3 + width_c - 1) / width_c + 1)
        report name_c & ": too many flags" severity failure;
    end if;
    done_o <= '1';
    wait;
  end process;

end architecture;
