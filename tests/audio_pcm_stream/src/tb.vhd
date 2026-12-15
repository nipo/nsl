library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_audio, nsl_amba, nsl_data, nsl_simulation, nsl_fixed_point;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.serialization.all;
use nsl_fixed_point.stream.all;
use nsl_audio.pcm.all;
use nsl_audio.pcm_stream.all;
use nsl_data.bytestream.all;
use nsl_data.text.all;

-- Puts frames on a stream and takes them off again.
--
-- What is checked is the things a reader cannot see for itself: where
-- a sample sits in TDATA, that a narrow signed sample is sign extended
-- in the bytes it travels in, and that framing and sideband land in
-- TUSER where the package says they do.
entity tb is
end entity;

architecture arch of tb is
begin

  main: process is

    -- A sample of the given bits, read as a signed integer of
    -- least significant bits
    function sample_of(format: q_config_t; v: integer) return q_t
    is
    begin
      return from_suv(format, std_ulogic_vector(to_signed(v, width(format))));
    end function;

    -- A frame whose channels differ, so one arriving as another shows,
    -- and sideband differing per channel and per bit, through a
    -- configuration and back
    procedure check_roundtrip(constant channels, bits, sideband_bits: positive;
                              constant coding: q_coding_t;
                              constant msg: string) is
      constant format_c: q_config_t := sq(0, 1 - bits);
      constant cfg_c: q_stream_config_t
        := config(channels => channels, format => format_c,
                  sideband_bits => sideband_bits, coding => coding);
      variable q: q_vector(0 to channels-1);
      variable lanes: std_ulogic_vector(channels * sideband_bits - 1 downto 0);
      variable m: nsl_amba.axi4_stream.master_t;
    begin
      assert is_pcm(cfg_c)
        report msg & ": not a PCM configuration"
        severity failure;
      assert cfg_c.stream.user_width = framing_bits_c + channels * sideband_bits
        report msg & ": framing bits and sideband do not add up"
        severity failure;
      assert cfg_c.stream.data_width = channels * ((bits + 7) / 8)
        report msg & ": a sample does not take the fewest bytes"
        severity failure;

      for c in 0 to channels-1
      loop
        q(c) := sample_of(format_c, (c * 4093 + 1234) mod (2 ** (bits - 2))
                          - (c mod 2) * (2 ** (bits - 2)));
        for k in 0 to sideband_bits-1
        loop
          lanes(c * sideband_bits + k)
            := to_unsigned(c * 5 + k, 1)(0) xor to_unsigned(k, 2)(1);
        end loop;
      end loop;

      m := transfer(cfg_c, q, user => framing(block_start => true),
                    lane_users => lanes, last => true);

      assert is_valid(cfg_c, m) and is_last(cfg_c, m)
        and is_block(cfg_c, m) and not is_error(cfg_c, m)
        report msg & ": framing does not read back"
        severity failure;
      assert nsl_amba.axi4_stream.user(cfg_c.stream, m)
        = lanes & framing(block_start => true)
        report msg & ": TUSER is not framing then channel sideband"
        severity failure;

      for c in 0 to channels-1
      loop
        assert to_suv(format_c, sample(cfg_c, m, c)) = to_suv(format_c, q(c))
          report msg & ": channel " & to_string(c) & " does not read back"
          severity failure;
        assert lane_user(cfg_c, m, c)
          = lanes((c + 1) * sideband_bits - 1 downto c * sideband_bits)
          report msg & ": channel " & to_string(c) & " sideband does not read back"
          severity failure;
      end loop;
    end procedure;

    constant f24_c: q_config_t := sq(0, -23);
    constant f20_c: q_config_t := sq(0, -19);
    constant f8_c: q_config_t := sq(0, -7);
    constant stereo24_c: q_stream_config_t
      := config(channels => 2, format => f24_c, sideband_bits => 3);
    constant stereo20_c: q_stream_config_t
      := config(channels => 2, format => f20_c);
    constant mono8u_c: q_stream_config_t
      := config(channels => 1, format => f8_c, coding => Q_CODING_OFFSET_BINARY);

    variable m: nsl_amba.axi4_stream.master_t;
    variable data_v: byte_string(0 to 5);
  begin
    assert stereo24_c.stream.has_ready and stereo24_c.stream.has_last
      report "A PCM stream has no TREADY or no TLAST"
      severity failure;

    -- Where a sample sits in TDATA: channel 0 first, least significant
    -- byte first within a channel

    m := transfer(stereo24_c, q_vector'(sample_of(f24_c, 16#123456#),
                                        sample_of(f24_c, -16#543211#)));
    data_v := nsl_amba.axi4_stream.bytes(stereo24_c.stream, m, BYTE_ORDER_INCREASING);
    assert data_v = byte_string'(x"56", x"34", x"12", x"ef", x"cd", x"ab")
      report "TDATA holds " & to_hex_string(data_v)
      & ", not channel 0 then channel 1, least significant byte first"
      severity failure;

    -- A narrow signed sample is right aligned and sign extended in the
    -- bytes it travels in

    m := transfer(stereo20_c, q_vector'(sample_of(f20_c, -16#80000#),
                                        sample_of(f20_c, 16#7ffff#)));
    data_v := nsl_amba.axi4_stream.bytes(stereo20_c.stream, m, BYTE_ORDER_INCREASING);
    assert data_v = byte_string'(x"00", x"00", x"f8", x"ff", x"ff", x"07")
      report "20 bit samples are held as " & to_hex_string(data_v)
      severity failure;
    assert lt(f20_c, sample(stereo20_c, m, 0), 0.0)
      and not lt(f20_c, sample(stereo20_c, m, 1), 0.0)
      report "Signs of 20 bit samples do not read back"
      severity failure;

    -- An unsigned stream is offset binary: silence is half way

    m := transfer(mono8u_c, q_vector'(0 => zero(f8_c)));
    data_v(0 to 0) := nsl_amba.axi4_stream.bytes(mono8u_c.stream, m, BYTE_ORDER_INCREASING);
    assert data_v(0) = x"80"
      report "Unsigned silence is held as " & to_hex_string(data_v(0 to 0))
      severity failure;
    m := transfer(mono8u_c, q_vector'(0 => sample_of(f8_c, -128)));
    data_v(0 to 0) := nsl_amba.axi4_stream.bytes(mono8u_c.stream, m, BYTE_ORDER_INCREASING);
    assert data_v(0) = x"00"
      and to_suv(f8_c, sample(mono8u_c, m)) = x"80"
      report "Unsigned negative full scale is held as " & to_hex_string(data_v(0 to 0))
      severity failure;

    -- Every shape of stream carries a frame whole

    check_roundtrip(2, 24, 1, Q_CODING_TWOS_COMPLEMENT, "stereo 24");
    check_roundtrip(2, 20, 3, Q_CODING_TWOS_COMPLEMENT, "stereo 20");
    check_roundtrip(1, 8, 2, Q_CODING_OFFSET_BINARY, "mono 8 unsigned");
    check_roundtrip(8, 32, 3, Q_CODING_TWOS_COMPLEMENT, "8 channel 32");
    check_roundtrip(3, 12, 5, Q_CODING_OFFSET_BINARY, "3 channel 12 unsigned");

    -- Framing bits are separate things

    m := transfer(stereo24_c, q_vector'(zero(f24_c), zero(f24_c)),
                  user => framing(error => true), last => true);
    assert is_last(stereo24_c, m) and is_error(stereo24_c, m)
      and not is_block(stereo24_c, m)
      report "A packet marked in error does not read back as one"
      severity failure;

    m := transfer(stereo24_c, q_vector'(zero(f24_c), zero(f24_c)), valid => false);
    assert not is_valid(stereo24_c, m)
      report "A beat that was not offered reads as offered"
      severity failure;

    assert not is_pcm(q_stream_config(format => sq(0, -15), channels => 2,
                                      user => framing_bits_c))
      report "A stream without TLAST reads as PCM"
      severity failure;

    assert block_frame_count_c = 192
      report "A block of channel status is not 192 frames"
      severity failure;

    assert is_full_scale(sq(0, -23)) and not is_full_scale(sq(4, -15))
      and not is_full_scale(uq(-1, -24))
      report "Full scale formats are not told apart"
      severity failure;
    assert same_format(wire_format(sq(4, -15, Q_ROUND_HALF_EVEN), 24),
                       sq(0, -23, Q_ROUND_HALF_EVEN))
      report "Wire format is wrong"
      severity failure;

    -- Rates are values beside a stream, not part of its shape
    assert rate_48k_c = to_rate(48_000) and rate_44k1_c /= rate_48k_c
      report "Rates do not read back"
      severity failure;

    nsl_simulation.control.terminate(0);
    wait;
  end process;

end architecture;
