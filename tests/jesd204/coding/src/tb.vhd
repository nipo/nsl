library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_jesd204, nsl_data, nsl_simulation, nsl_transceiver, nsl_fixed_point, nsl_math;
use nsl_data.bytestream.all;
use nsl_data.scrambler.all;
use nsl_data.crc.all;
use nsl_jesd204.jesd204.all;
use nsl_jesd204.coding.all;
use nsl_simulation.assertions.all;
use nsl_simulation.logging.all;
use nsl_simulation.control.all;
use nsl_math.int_ext.all;

-- Checks codes against the examples JESD204C.01 gives (tables 30, 45,
-- 46, 47 and 48), and configurations derived from high-level
-- descriptions against the modes of an existing converter
-- (ADC12QJ1600, JMODE 0 and 14).
entity tb is
end tb;

architecture arch of tb is

  type block_vector is array (natural range <>) of std_ulogic_vector(0 to 63);
  constant clear_c : block_vector(0 to 3) := (
    x"0001020304050607", x"08090a0b0c0d0e0f",
    x"1011121314151617", x"18191a1b1c1d1e1f");
  constant scrambled_c : block_vector(0 to 3) := (
    x"8001020305050423", x"0e4380c20b5081cd",
    x"04e783925a3caa51", x"054d87d9313d1151");

  procedure check_parity(name : string; check : check_t;
                         expected0, expected1, expected2, expected3 : std_ulogic_vector)
  is
    constant params_c : crc_params_t := parity_params(check);
    variable crc : crc_state_t := crc_init(params_c);
    variable state : std_ulogic_vector(0 to parity_width(check)-1) := (others => '0');
  begin
    state := parity_update(check, state, scrambled_c(0));
    assert_equal(name, "block 0", state, expected0, failure);
    state := parity_update(check, state, scrambled_c(1));
    assert_equal(name, "block 1", state, expected1, failure);
    state := parity_update(check, state, scrambled_c(2));
    assert_equal(name, "block 2", state, expected2, failure);
    state := parity_update(check, state, scrambled_c(3));
    assert_equal(name, "block 3", state, expected3, failure);
    for i in scrambled_c'range loop
      crc := crc_update(params_c, crc, scrambled_c(i));
    end loop;
    for i in state'range loop
      assert crc.remainder(state'right - i) = state(i)
        report name & ": parameters do not match" severity failure;
    end loop;
  end procedure;

  procedure check_fec_multiblock(name : string;
                                 data : std_ulogic_vector;
                                 expected : std_ulogic_vector)
  is
    alias xd : std_ulogic_vector(0 to 2047) is data;
    variable state : std_ulogic_vector(0 to 25) := (others => '0');
  begin
    for i in 0 to 31 loop
      state := parity_update(JESD204_CHECK_FEC, state, xd(i*64 to i*64+63));
    end loop;
    assert_equal("FEC multiblock", name,
                 state, expected, failure);
  end procedure;

  -- Sync words as letters: P parity, C command, E end of extended
  -- multiblock.
  function to_string(m : sync_word_map_t) return string
  is
    variable ret : string(1 to 32);
  begin
    for i in m'range loop
      case m(i).kind is
        when SYNC_BIT_ZERO => ret(i+1) := '0';
        when SYNC_BIT_ONE => ret(i+1) := '1';
        when SYNC_BIT_EOEMB => ret(i+1) := 'E';
        when SYNC_BIT_PARITY => ret(i+1) := 'P';
        when SYNC_BIT_COMMAND => ret(i+1) := 'C';
      end case;
    end loop;
    return ret;
  end function;

begin

  codes: process
    variable state : scrambler_state_t := scrambler_init(scrambler_64b66b_c);
    variable word : std_ulogic_vector(0 to 63);
    variable data : std_ulogic_vector(0 to 2047);
  begin
    -- The example starts with a one about to leave the register
    state.value(0 to 57) := (57 => '1', others => '0');
    for i in clear_c'range loop
      scramble(scrambler_64b66b_c, state, clear_c(i), state, word);
      assert_equal("scrambler", "block", word, scrambled_c(i), failure);
    end loop;

    state.value(0 to 57) := (57 => '1', others => '0');
    for i in clear_c'range loop
      unscramble(scrambler_64b66b_c, state, scrambled_c(i), state, word);
      assert_equal("descrambler", "block", word, clear_c(i), failure);
    end loop;

    check_parity("CRC-12", JESD204_CHECK_CRC12,
                 x"d00", x"11c", x"fea", x"5fe");
    check_parity("CRC-3", JESD204_CHECK_CRC3,
                 "011", "111", "010", "001");
    check_parity("FEC", JESD204_CHECK_FEC,
                 "10" & x"2a43c3", "00" & x"5dff66",
                 "00" & x"7171ab", "00" & x"1957fd");

    data := (0 => '1', others => '0');
    check_fec_multiblock("first bit", data, "10" & x"35011a");
    data := (others => '1');
    check_fec_multiblock("ones", data, "11" & x"c7ffe3");
    data := (2047 => '1', others => '0');
    check_fec_multiblock("last bit", data, "00" & x"220211");

    assert to_string(sync_word_map(JESD204_CHECK_CRC12)) = "PPP1PPP1PPP1PPP1CCC1C1E1CCC00001"
      report "CRC-12 sync word" severity failure;
    assert to_string(sync_word_map(JESD204_CHECK_CRC3)) = "PPP1CCC1PPP1CCC1PPP1C1E1PPP00001"
      report "CRC-3 sync word" severity failure;
    assert to_string(sync_word_map(JESD204_CHECK_FEC)) = "PPPPPPPPPPPPPPPPPPPPPPEPPPP00001"
      report "FEC sync word" severity failure;
    assert to_string(sync_word_map(JESD204_CHECK_NONE)) = "CCC1CCC1CCC1CCC1CCC1C1E1CCC00001"
      report "command sync word" severity failure;

    log_info("codes done");
    wait;
  end process;

  configs: process
    -- 4 channels of 12 bits on 8 lanes, even and odd samples on
    -- distinct lanes
    constant jmode0_c : config_t := config(
      encoding => JESD204_8B10B,
      lane_count => 8, channel_count => 4, interleave => 2,
      frame_sample_count => 5, sample_width => 12,
      sample_rate_khz => 1300000, stream_count => 4);
    constant jmode14_c : config_t := config(
      encoding => JESD204_64B66B, check => JESD204_CHECK_CRC12,
      lane_count => 8, channel_count => 4, interleave => 2,
      frame_sample_count => 2, sample_width => 12,
      sample_rate_khz => 1280000, stream_count => 4,
      lane_map => (7, 6, 5, 4, 3, 2, 1, 0),
      lane_invert => "01000000");
    constant hd_c : config_t := config(
      encoding => JESD204_8B10B, high_density => true,
      lane_count => 4, channel_count => 2,
      sample_width => 14, control_width => 2, lane_octet_count => 1);
    constant lanes_c : nsl_transceiver.lane.config_vector := lane_configs(jmode14_c);
    constant stream_c : nsl_fixed_point.stream.q_stream_config_t := rx_stream_config(jmode0_c);
    variable octets : byte_string(0 to 63);
    variable m : nsl_fixed_point.stream.master_t;
    variable errors : std_ulogic_vector(0 to 63);
    variable value : signed(11 downto 0);
    variable ilas : ilas_config_t;
    variable sum : natural;

    -- Short transport test pattern of the converter in this mode:
    -- lane l sends 0xF01 - l * 0xF0 and on
    function lane_octets(lane : natural) return byte_string
    is
      constant base : natural := 16#f00# - lane * 16#f0#;
      variable bits : unsigned(63 downto 0) := (others => '0');
    begin
      for i in 1 to 5 loop
        bits(63 - (i-1)*12 downto 52 - (i-1)*12) := to_unsigned(base + i, 12);
      end loop;
      return to_octets(std_ulogic_vector(bits));
    end function;
  begin
    assert jmode0_c.converter_count = 8 and jmode0_c.frame_octet_count = 8
      and jmode0_c.word_width = 12 and jmode0_c.multiframe_frame_count = 3
      and line_rate_kbps(jmode0_c) = 10400000 and word_rate_khz(jmode0_c) = 260000
      report "JMODE 0: " & to_string(jmode0_c) severity failure;

    assert jmode14_c.converter_count = 8 and jmode14_c.frame_octet_count = 3
      and jmode14_c.emb_multiblock_count = 3 and jmode14_c.beat_frame_count = 3
      and line_rate_kbps(jmode14_c) = 7920000 and word_rate_khz(jmode14_c) = 120000
      report "JMODE 14: " & to_string(jmode14_c) severity failure;

    assert hd_c.frame_octet_count = 1 and word_offset(hd_c, 1, 0) = 16
      report "HD: " & to_string(hd_c) severity failure;

    assert lanes_c'length = 8 and lanes_c(0).line_rate_mbps = 7920
      and lanes_c(0).data_byte_count = 8
      and lanes_c(1).polarity_invert_rx and not lanes_c(0).polarity_invert_rx
      report "lane configuration" severity failure;

    assert stream_c.channels = 1 and stream_c.samples_per_beat = 10
      and stream_c.lane_user = 1 and stream_c.user = 1
      report "stream configuration" severity failure;

    -- Lane 2c has even samples of channel c, lane 2c+1 odd ones
    for lane in 0 to 7 loop
      octets(lane*8 to lane*8+7) := lane_octets(lane);
    end loop;
    errors := (others => '0');
    -- Octet 1 of lane 3 has bits of samples 1 and 3 of channel 1
    errors(3*8+1) := '1';
    for channel in 0 to 3 loop
      m := to_stream(jmode0_c, channel, octets, errors, '1', '1');
      assert is_restart(jmode0_c, m) report "restart" severity failure;
      for i in 0 to 9 loop
        value := to_signed(16#f00# - (channel*2 + i mod 2) * 16#f0# + i/2 + 1 - 4096, 13)(11 downto 0);
        assert_equal("transport", "channel " & integer'image(channel)
                     & " sample " & integer'image(i),
                     nsl_fixed_point.fixed_point.to_suv(
                       jmode0_c.sample_format,
                       nsl_fixed_point.stream.sample(stream_c, m, 0, i)),
                     std_ulogic_vector(value), failure);
        assert is_error(jmode0_c, m, 0, i) = (channel = 1 and (i = 1 or i = 3))
          report "error flag of channel " & integer'image(channel)
          & " sample " & integer'image(i) severity failure;
      end loop;
    end loop;

    ilas := ilas_config(jmode0_c, 5);
    -- Fields fill whole octets but for the version, the scrambler
    -- flag and what is packed with them.
    assert_equal("ILAS", "octets", ilas(2 to 10),
                 from_hex("05" & "87" & "07" & "02" & "07" & "0b" & "0b" & "24" & "00"),
                 failure);
    sum := 5 + 1 + 7 + 7 + 2 + 7 + 11 + 11 + 1 + 4;
    assert_equal("ILAS", "checksum", ilas(13),
                 std_ulogic_vector(to_unsigned(sum, 8)), failure);

    log_info("configurations done");
    wait for 1 ns;
    terminate(0);
    wait;
  end process;

end;
