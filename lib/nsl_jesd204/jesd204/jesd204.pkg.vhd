library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_transceiver, nsl_fixed_point, nsl_line_coding, nsl_data, nsl_math;
use nsl_data.bytestream.all;
use nsl_math.int_ext.all;
use nsl_fixed_point.fixed_point.all;

-- Description of a JESD204 link.
--
-- A link is described once, as a config_t, in terms of what it
-- carries (channels, samples, rate) and how (lanes, encoding, error
-- check). Lane configurations for a transceiver cluster, the
-- configuration of the sample stream and the place of every sample
-- bit in a frame all derive from it.
--
-- Names used here and their symbol in the standard:
--
--   lane_count            L
--   converter_count       M
--   frame_octet_count     F, per lane
--   frame_sample_count    S, per converter
--   sample_width          N
--   control_width         CS
--   word_width            N'
--   high_density          HD
--   multiframe_frame_count  K, 8b/10b
--   emb_multiblock_count  E, 64b/66b
--
-- A converter of the standard is not always a channel of the
-- application. Some devices send successive samples of a channel as
-- if they came from distinct converters, others send both parts of
-- complex samples this way. Converter indices are ordered by
-- channel, then by position in time, then by part, real first:
--
--   converter = (channel * interleave + phase) * parts + part
--
-- Not supported: separate control words (CF > 0), subclasses 1 and
-- 2, 64b/80b.
package jesd204 is

  constant max_lane_count_c : natural := 32;

  type encoding_t is (
    JESD204_8B10B,
    JESD204_64B66B
    );

  -- What the sync header stream of a 64b/66b link protects data
  -- with. An 8b/10b link has the code itself.
  type check_t is (
    JESD204_CHECK_NONE,
    JESD204_CHECK_CRC3,
    JESD204_CHECK_CRC12,
    -- Corrects bursts of 9 bits in every multiblock
    JESD204_CHECK_FEC
    );

  subtype lane_map_t is integer_vector(0 to max_lane_count_c-1);
  subtype lane_mask_t is std_ulogic_vector(0 to max_lane_count_c-1);

  -- Values must only be built through config().
  type config_t is
  record
    encoding : encoding_t;
    check : check_t;
    -- Always true for 64b/66b
    scrambled : boolean;

    lane_count : positive range 1 to max_lane_count_c;
    converter_count : positive;
    frame_octet_count : positive;
    frame_sample_count : positive;
    sample_width : positive;
    control_width : natural;
    word_width : positive;
    high_density : boolean;
    multiframe_frame_count : positive;
    emb_multiblock_count : positive;

    channel_count : positive;
    interleave : positive;
    is_complex : boolean;
    offset_binary : boolean;
    sample_format : q_config_t;

    -- Samples of one channel, per second
    sample_rate_khz : natural;

    -- Position of logical lanes in the lane vectors of the
    -- transceiver, and lanes with swapped pairs, by position there.
    lane_map : lane_map_t;
    lane_invert : lane_mask_t;

    -- Octets per lane per cycle, on the transceiver
    lane_octet_count : positive;
    -- Frames in every beat of the sample stream
    beat_frame_count : positive;
    -- Streams channels are spread on
    stream_count : positive;

    device_id : natural range 0 to 255;
    bank_id : natural range 0 to 15;
  end record;

  -- lane_map defaults to the identity, lane_invert to no swapped
  -- pair. Both may be shorter than the maximum lane count.
  constant default_map_c : integer_vector(1 to 0) := (others => 0);
  constant default_mask_c : std_ulogic_vector(1 to 0) := (others => '0');

  -- Zero in word_width, frame_octet_count, lane_octet_count,
  -- beat_frame_count, multiframe_frame_count or emb_multiblock_count
  -- picks the smallest legal value.
  --
  -- sample_msb is the weight of the sign bit of samples, 0 making
  -- full scale +/- 1.
  --
  -- Fails if the link cannot be built.
  function config(
    lane_count : positive;
    channel_count : positive;
    sample_width : positive;
    encoding : encoding_t := JESD204_64B66B;
    check : check_t := JESD204_CHECK_NONE;
    scrambled : boolean := true;
    frame_sample_count : positive := 1;
    interleave : positive := 1;
    is_complex : boolean := false;
    control_width : natural := 0;
    word_width : natural := 0;
    frame_octet_count : natural := 0;
    high_density : boolean := false;
    multiframe_frame_count : natural := 0;
    emb_multiblock_count : natural := 0;
    sample_rate_khz : natural := 0;
    sample_msb : integer := 0;
    offset_binary : boolean := false;
    lane_map : integer_vector := default_map_c;
    lane_invert : std_ulogic_vector := default_mask_c;
    lane_octet_count : natural := 0;
    beat_frame_count : natural := 0;
    stream_count : positive := 1;
    device_id : natural := 0;
    bank_id : natural := 0
    ) return config_t;

  -- Rate of every lane. Zero if the sample rate was not given.
  function line_rate_kbps(cfg : config_t) return natural;
  -- Words per second on every lane, i.e. the slowest clock the
  -- adapters may run on. Zero if the sample rate was not given.
  function word_rate_khz(cfg : config_t) return natural;

  function parts(cfg : config_t) return positive;
  -- Octets per lane in a beat
  function beat_octet_count(cfg : config_t) return positive;
  -- Lane words between two boundaries lanes are aligned on: a
  -- multiframe or an extended multiblock
  function multiframe_word_count(cfg : config_t) return positive;

  -- Configuration of the transceiver lanes, by position in the lane
  -- vectors.
  --
  -- With raw_64b66b, lanes of a 64b/66b link are left to carry raw
  -- bits, for transceivers without a block coder;
  -- nsl_transceiver.block_66b then goes between the cluster and the
  -- adapter.
  function lane_config(
    cfg : config_t;
    lane : natural;
    pll_index : natural := 0;
    ref_clock_index : natural := 0;
    user_clock_group_index : natural := 0;
    raw_64b66b : boolean := false;
    analog : nsl_transceiver.lane.analog_t := nsl_transceiver.lane.default_analog_c
    ) return nsl_transceiver.lane.config_t;
  -- All lanes alike
  function lane_configs(
    cfg : config_t;
    pll_index : natural := 0;
    ref_clock_index : natural := 0;
    user_clock_group_index : natural := 0;
    raw_64b66b : boolean := false;
    analog : nsl_transceiver.lane.analog_t := nsl_transceiver.lane.default_analog_c
    ) return nsl_transceiver.lane.config_vector;

  -- Sample streams. Channels are spread in order over stream_count
  -- streams of this configuration, which present their beats in the
  -- same cycles.
  --
  -- Lane sideband, for every sample:
  --   bit 0: receive streams only, the sample was received in error
  --   next control_width bits: control bits, CS[0] first
  --
  -- Beat sideband, receive streams only:
  --   bit 0: samples were lost before this beat. Set on the first
  --          beat after the link came up.
  --
  -- A receive stream has no ready: the link does not wait.
  function rx_stream_config(cfg : config_t) return nsl_fixed_point.stream.q_stream_config_t;
  function tx_stream_config(cfg : config_t) return nsl_fixed_point.stream.q_stream_config_t;

  -- Whether a sample was received in error
  function is_error(cfg : config_t;
                    m : nsl_fixed_point.stream.master_t;
                    channel : natural := 0;
                    beat_sample : natural := 0;
                    imaginary : boolean := false) return boolean;
  -- Whether samples are missing before this beat
  function is_restart(cfg : config_t;
                      m : nsl_fixed_point.stream.master_t) return boolean;

  -- Place of a word in a frame, as a bit offset. A frame is all
  -- lanes side by side, lane 0 first, each octet most significant
  -- bit first.
  function word_offset(cfg : config_t;
                       converter : natural;
                       sample : natural) return natural;

  -- Conversion between octets of a beat and streams. Octets are
  -- grouped by logical lane, in the order they are received.
  function to_stream(cfg : config_t;
                     stream_index : natural;
                     octets : byte_string;
                     octet_error : std_ulogic_vector;
                     restart : std_ulogic;
                     valid : std_ulogic) return nsl_fixed_point.stream.master_t;
  function from_streams(cfg : config_t;
                        m : nsl_fixed_point.stream.master_vector) return byte_string;

  -- Printable summary
  function to_string(cfg : config_t) return string;

end package jesd204;

package body jesd204 is

  function div_up(a : natural; b : positive) return natural
  is
  begin
    return (a + b - 1) / b;
  end function;

  function gcd(a, b : natural) return natural
  is
  begin
    if b = 0 then
      return a;
    end if;
    return gcd(b, a mod b);
  end function;

  function pick(value, default : natural) return natural
  is
  begin
    if value /= 0 then
      return value;
    end if;
    return default;
  end function;

  function parts_of(is_complex : boolean) return positive
  is
  begin
    if is_complex then
      return 2;
    end if;
    return 1;
  end function;

  function config(
    lane_count : positive;
    channel_count : positive;
    sample_width : positive;
    encoding : encoding_t := JESD204_64B66B;
    check : check_t := JESD204_CHECK_NONE;
    scrambled : boolean := true;
    frame_sample_count : positive := 1;
    interleave : positive := 1;
    is_complex : boolean := false;
    control_width : natural := 0;
    word_width : natural := 0;
    frame_octet_count : natural := 0;
    high_density : boolean := false;
    multiframe_frame_count : natural := 0;
    emb_multiblock_count : natural := 0;
    sample_rate_khz : natural := 0;
    sample_msb : integer := 0;
    offset_binary : boolean := false;
    lane_map : integer_vector := default_map_c;
    lane_invert : std_ulogic_vector := default_mask_c;
    lane_octet_count : natural := 0;
    beat_frame_count : natural := 0;
    stream_count : positive := 1;
    device_id : natural := 0;
    bank_id : natural := 0
    ) return config_t
  is
    alias xmap : integer_vector(0 to lane_map'length-1) is lane_map;
    alias xinvert : std_ulogic_vector(0 to lane_invert'length-1) is lane_invert;
    variable ret : config_t;
    variable words, octets, step : natural;
    variable used : lane_mask_t := (others => '0');
  begin
    ret.encoding := encoding;
    ret.check := check;
    ret.scrambled := scrambled or encoding = JESD204_64B66B;
    ret.lane_count := lane_count;
    ret.converter_count := channel_count * interleave * parts_of(is_complex);
    ret.frame_sample_count := frame_sample_count;
    ret.sample_width := sample_width;
    ret.control_width := control_width;
    -- Words are whole nibbles
    ret.word_width := pick(word_width, div_up(sample_width + control_width, 4) * 4);
    ret.high_density := high_density;
    ret.channel_count := channel_count;
    ret.interleave := interleave;
    ret.is_complex := is_complex;
    ret.offset_binary := offset_binary;
    ret.sample_format := sq(sample_msb, sample_msb - sample_width + 1);
    ret.sample_rate_khz := sample_rate_khz;
    ret.stream_count := stream_count;
    ret.device_id := device_id;
    ret.bank_id := bank_id;

    assert control_width <= 3
      report "jesd204: a sample has 3 control bits at most"
      severity failure;
    assert ret.word_width >= sample_width + control_width
      and ret.word_width mod 4 = 0
      report "jesd204: words must be whole nibbles holding the sample and its control bits"
      severity failure;
    assert channel_count mod stream_count = 0
      report "jesd204: channels do not spread evenly on streams"
      severity failure;
    assert encoding = JESD204_64B66B or check = JESD204_CHECK_NONE
      report "jesd204: only a 64b/66b link has an error check to choose"
      severity failure;

    -- Frame
    words := ret.converter_count * frame_sample_count;
    if high_density then
      octets := div_up(words * ret.word_width, 8 * lane_count);
    else
      octets := div_up(div_up(words, lane_count) * ret.word_width, 8);
    end if;
    ret.frame_octet_count := pick(frame_octet_count, octets);
    assert ret.frame_octet_count >= octets and ret.frame_octet_count <= 256
      report "jesd204: " & integer'image(words) & " words do not fit in frames of "
      & integer'image(ret.frame_octet_count) & " octets on "
      & integer'image(lane_count) & " lanes"
      severity failure;

    -- Lanes
    assert xmap'length = 0 or xmap'length >= lane_count
      report "jesd204: lane map is too short"
      severity failure;
    for i in 0 to max_lane_count_c-1 loop
      ret.lane_map(i) := i;
      ret.lane_invert(i) := '0';
      if i < xinvert'length then
        ret.lane_invert(i) := xinvert(i);
      end if;
    end loop;
    for i in 0 to lane_count-1 loop
      if xmap'length /= 0 then
        ret.lane_map(i) := xmap(i);
      end if;
      assert ret.lane_map(i) >= 0 and ret.lane_map(i) < lane_count
        report "jesd204: lane map goes out of the lanes of the link"
        severity failure;
      assert used(ret.lane_map(i)) = '0'
        report "jesd204: lane map uses a lane twice"
        severity failure;
      used(ret.lane_map(i)) := '1';
    end loop;

    if encoding = JESD204_64B66B then
      ret.lane_octet_count := pick(lane_octet_count, 8);
      assert ret.lane_octet_count = 8
        report "jesd204: 64b/66b lanes take one block per cycle, i.e. 8 octets"
        severity failure;
      -- An extended multiblock holds whole frames
      step := ret.frame_octet_count / gcd(256, ret.frame_octet_count);
      ret.emb_multiblock_count := pick(emb_multiblock_count, step);
      assert ret.emb_multiblock_count mod step = 0
        report "jesd204: extended multiblocks must hold whole frames"
        severity failure;
      ret.multiframe_frame_count := 256 * ret.emb_multiblock_count / ret.frame_octet_count;
    else
      ret.lane_octet_count := pick(lane_octet_count, 4);
      assert ret.lane_octet_count = 1 or ret.lane_octet_count = 2
        or ret.lane_octet_count = 4 or ret.lane_octet_count = 8
        report "jesd204: 8b/10b lanes take 1, 2, 4 or 8 octets per cycle"
        severity failure;
      ret.emb_multiblock_count := 1;
      -- The alignment sequence needs 17 octets, and multiframes are
      -- whole words
      step := ret.lane_octet_count / gcd(ret.lane_octet_count, ret.frame_octet_count);
      ret.multiframe_frame_count := pick(
        multiframe_frame_count,
        div_up(div_up(17, ret.frame_octet_count), step) * step);
      assert ret.multiframe_frame_count mod step = 0
        report "jesd204: multiframes must be whole lane words"
        severity failure;
      assert ret.multiframe_frame_count <= 256
        and ret.multiframe_frame_count * ret.frame_octet_count >= 17
        and ret.multiframe_frame_count * ret.frame_octet_count <= 1024
        report "jesd204: multiframes must be 17 to 1024 octets and 256 frames at most"
        severity failure;
    end if;

    -- A beat takes at least one lane word
    ret.beat_frame_count := pick(beat_frame_count,
                                 div_up(ret.lane_octet_count, ret.frame_octet_count));
    assert ret.beat_frame_count * ret.frame_octet_count >= ret.lane_octet_count
      report "jesd204: beats must be longer than a lane word"
      severity failure;

    return ret;
  end function;

  function line_rate_kbps(cfg : config_t) return natural
  is
    -- Bits a lane carries for one sample of a channel, as a
    -- reduced fraction. The product with the rate has to stay in
    -- the range of integers.
    variable num, den, g : natural;
  begin
    num := cfg.frame_octet_count * 8;
    den := cfg.frame_sample_count * cfg.interleave;
    if cfg.encoding = JESD204_8B10B then
      num := num * 5;
      den := den * 4;
    else
      num := num * 33;
      den := den * 32;
    end if;
    g := gcd(num, den);
    num := num / g;
    den := den / g;
    return (cfg.sample_rate_khz / den) * num
      + ((cfg.sample_rate_khz mod den) * num + den / 2) / den;
  end function;

  function word_rate_khz(cfg : config_t) return natural
  is
  begin
    if cfg.encoding = JESD204_8B10B then
      return line_rate_kbps(cfg) / (10 * cfg.lane_octet_count);
    end if;
    return line_rate_kbps(cfg) / 66;
  end function;

  function parts(cfg : config_t) return positive
  is
  begin
    return parts_of(cfg.is_complex);
  end function;

  function beat_octet_count(cfg : config_t) return positive
  is
  begin
    return cfg.beat_frame_count * cfg.frame_octet_count;
  end function;

  function multiframe_word_count(cfg : config_t) return positive
  is
  begin
    if cfg.encoding = JESD204_64B66B then
      return cfg.emb_multiblock_count * 32;
    end if;
    return cfg.multiframe_frame_count * cfg.frame_octet_count / cfg.lane_octet_count;
  end function;

  function lane_config(
    cfg : config_t;
    lane : natural;
    pll_index : natural := 0;
    ref_clock_index : natural := 0;
    user_clock_group_index : natural := 0;
    raw_64b66b : boolean := false;
    analog : nsl_transceiver.lane.analog_t := nsl_transceiver.lane.default_analog_c
    ) return nsl_transceiver.lane.config_t
  is
    variable sync : nsl_transceiver.lane.sync_t := nsl_transceiver.lane.null_sync_c;
    variable encoding : nsl_transceiver.lane.encoding_t
      := nsl_transceiver.lane.ENCODING_64B66B;
  begin
    if cfg.encoding = JESD204_8B10B then
      encoding := nsl_transceiver.lane.ENCODING_8B10B;
      -- Lanes are framed by /K/. All clocks of a link derive from
      -- the same one, there is no rate to match.
      sync.comma_value := (0 => nsl_line_coding.ibm_8b10b.K28_5.data,
                           others => x"00");
      sync.comma_mask := (0 => x"ff", others => x"00");
      sync.comma_k := (0 => '1', others => '0');
      sync.comma_byte_count := 1;
      sync.idle_pattern := (0 => nsl_line_coding.ibm_8b10b.K28_5.data,
                            others => x"00");
      sync.idle_k := (0 => '1', others => '0');
      sync.idle_byte_count := 1;
    elsif raw_64b66b then
      encoding := nsl_transceiver.lane.ENCODING_RAW;
    end if;

    return nsl_transceiver.lane.config(
      data_byte_count => cfg.lane_octet_count,
      encoding => encoding,
      line_rate_mbps => (line_rate_kbps(cfg) + 500) / 1000,
      pll_index => pll_index,
      ref_clock_index => ref_clock_index,
      user_clock_group_index => user_clock_group_index,
      polarity_invert_tx => cfg.lane_invert(lane) = '1',
      polarity_invert_rx => cfg.lane_invert(lane) = '1',
      sync => sync,
      analog => analog);
  end function;

  function lane_configs(
    cfg : config_t;
    pll_index : natural := 0;
    ref_clock_index : natural := 0;
    user_clock_group_index : natural := 0;
    raw_64b66b : boolean := false;
    analog : nsl_transceiver.lane.analog_t := nsl_transceiver.lane.default_analog_c
    ) return nsl_transceiver.lane.config_vector
  is
    variable ret : nsl_transceiver.lane.config_vector(0 to cfg.lane_count-1);
  begin
    for i in ret'range loop
      ret(i) := lane_config(cfg, i, pll_index, ref_clock_index,
                            user_clock_group_index, raw_64b66b, analog);
    end loop;
    return ret;
  end function;

  function stream_config(cfg : config_t;
                         user, lane_user : natural;
                         ready : boolean) return nsl_fixed_point.stream.q_stream_config_t
  is
  begin
    return nsl_fixed_point.stream.q_stream_config(
      format => cfg.sample_format,
      channels => cfg.channel_count / cfg.stream_count,
      samples_per_beat => cfg.beat_frame_count * cfg.frame_sample_count * cfg.interleave,
      is_complex => cfg.is_complex,
      user => user,
      lane_user => lane_user,
      ready => ready);
  end function;

  function rx_stream_config(cfg : config_t) return nsl_fixed_point.stream.q_stream_config_t
  is
  begin
    return stream_config(cfg, 1, 1 + cfg.control_width, false);
  end function;

  function tx_stream_config(cfg : config_t) return nsl_fixed_point.stream.q_stream_config_t
  is
  begin
    return stream_config(cfg, 0, cfg.control_width, true);
  end function;

  function is_error(cfg : config_t;
                    m : nsl_fixed_point.stream.master_t;
                    channel : natural := 0;
                    beat_sample : natural := 0;
                    imaginary : boolean := false) return boolean
  is
    constant sc : nsl_fixed_point.stream.q_stream_config_t := rx_stream_config(cfg);
    constant u : std_ulogic_vector(cfg.control_width downto 0)
      := nsl_fixed_point.stream.lane_user(
        sc, m, nsl_fixed_point.stream.lane_index(sc, channel, beat_sample, imaginary));
  begin
    return u(0) = '1';
  end function;

  function is_restart(cfg : config_t;
                      m : nsl_fixed_point.stream.master_t) return boolean
  is
    constant u : std_ulogic_vector(0 downto 0)
      := nsl_fixed_point.stream.user(rx_stream_config(cfg), m);
  begin
    return u(0) = '1';
  end function;

  function word_offset(cfg : config_t;
                       converter : natural;
                       sample : natural) return natural
  is
    constant index : natural := converter * cfg.frame_sample_count + sample;
    constant lane_words : natural
      := div_up(cfg.converter_count * cfg.frame_sample_count, cfg.lane_count);
  begin
    if cfg.high_density then
      return index * cfg.word_width;
    end if;
    -- Words left over at the end of a lane are padding
    return (index / lane_words) * cfg.frame_octet_count * 8
      + (index mod lane_words) * cfg.word_width;
  end function;

  -- Octet of a beat holding a bit of a frame, and the bit there
  function beat_octet(cfg : config_t; frame, offset : natural) return natural
  is
    constant lane_bits : natural := cfg.frame_octet_count * 8;
  begin
    return (offset / lane_bits) * beat_octet_count(cfg)
      + frame * cfg.frame_octet_count
      + (offset mod lane_bits) / 8;
  end function;

  function octet_bit(offset : natural) return natural
  is
  begin
    return 7 - offset mod 8;
  end function;

  -- Converter and frame sample a lane of a stream comes from
  type source_t is
  record
    frame : natural;
    offset : natural;
  end record;

  function source(cfg : config_t;
                  stream_index, channel, beat_sample, part : natural) return source_t
  is
    constant stream_channels : natural := cfg.channel_count / cfg.stream_count;
    constant frame_samples : natural := cfg.frame_sample_count * cfg.interleave;
    constant frame_sample : natural := beat_sample mod frame_samples;
    constant converter : natural
      := ((stream_index * stream_channels + channel) * cfg.interleave
          + frame_sample mod cfg.interleave) * parts(cfg) + part;
  begin
    return (frame => beat_sample / frame_samples,
            offset => word_offset(cfg, converter, frame_sample / cfg.interleave));
  end function;

  function to_stream(cfg : config_t;
                     stream_index : natural;
                     octets : byte_string;
                     octet_error : std_ulogic_vector;
                     restart : std_ulogic;
                     valid : std_ulogic) return nsl_fixed_point.stream.master_t
  is
    constant sc : nsl_fixed_point.stream.q_stream_config_t := rx_stream_config(cfg);
    alias xo : byte_string(0 to octets'length-1) is octets;
    alias xe : std_ulogic_vector(0 to octet_error'length-1) is octet_error;
    constant lu : natural := 1 + cfg.control_width;
    variable values : q_vector(0 to sc.lanes-1);
    variable users : std_ulogic_vector(sc.lanes * lu - 1 downto 0);
    variable bits : std_ulogic_vector(cfg.sample_width-1 downto 0);
    variable src : source_t;
    variable lane, octet : natural;
    variable error : std_ulogic;
  begin
    for channel in 0 to sc.channels-1 loop
      for beat_sample in 0 to sc.samples_per_beat-1 loop
        for part in 0 to parts(cfg)-1 loop
          src := source(cfg, stream_index, channel, beat_sample, part);
          lane := nsl_fixed_point.stream.lane_index(sc, channel, beat_sample, part = 1);
          error := '0';

          for b in 0 to cfg.sample_width + cfg.control_width - 1 loop
            octet := beat_octet(cfg, src.frame, src.offset + b);
            error := error or xe(octet);
            if b < cfg.sample_width then
              bits(cfg.sample_width - 1 - b) := xo(octet)(octet_bit(src.offset + b));
            else
              -- Control bits follow the sample, highest first
              users(lane * lu + cfg.sample_width + cfg.control_width - b)
                := xo(octet)(octet_bit(src.offset + b));
            end if;
          end loop;

          if cfg.offset_binary then
            bits(bits'left) := not bits(bits'left);
          end if;
          values(lane) := from_suv(cfg.sample_format, bits);
          users(lane * lu) := error;
        end loop;
      end loop;
    end loop;

    return nsl_fixed_point.stream.transfer(
      sc,
      samples => values,
      user => (0 downto 0 => restart),
      lane_users => users,
      valid => valid = '1');
  end function;

  function from_streams(cfg : config_t;
                        m : nsl_fixed_point.stream.master_vector) return byte_string
  is
    constant sc : nsl_fixed_point.stream.q_stream_config_t := tx_stream_config(cfg);
    alias xm : nsl_fixed_point.stream.master_vector(0 to m'length-1) is m;
    variable ret : byte_string(0 to cfg.lane_count * beat_octet_count(cfg) - 1)
      := (others => x"00");
    variable values : q_vector(0 to sc.lanes-1);
    variable users : std_ulogic_vector(sc.lanes * cfg.control_width - 1 downto 0);
    variable bits : std_ulogic_vector(cfg.sample_width-1 downto 0);
    variable src : source_t;
    variable lane, octet : natural;
  begin
    for s in 0 to cfg.stream_count-1 loop
      values := nsl_fixed_point.stream.samples(sc, xm(s));
      users := nsl_fixed_point.stream.lane_users(sc, xm(s));
      for channel in 0 to sc.channels-1 loop
        for beat_sample in 0 to sc.samples_per_beat-1 loop
          for part in 0 to parts(cfg)-1 loop
            src := source(cfg, s, channel, beat_sample, part);
            lane := nsl_fixed_point.stream.lane_index(sc, channel, beat_sample, part = 1);
            bits := to_suv(cfg.sample_format, values(lane));
            if cfg.offset_binary then
              bits(bits'left) := not bits(bits'left);
            end if;

            for b in 0 to cfg.sample_width + cfg.control_width - 1 loop
              octet := beat_octet(cfg, src.frame, src.offset + b);
              if b < cfg.sample_width then
                ret(octet)(octet_bit(src.offset + b)) := bits(cfg.sample_width - 1 - b);
              else
                ret(octet)(octet_bit(src.offset + b))
                  := users(lane * cfg.control_width
                           + cfg.sample_width + cfg.control_width - 1 - b);
              end if;
            end loop;
          end loop;
        end loop;
      end loop;
    end loop;
    return ret;
  end function;

  function to_string(cfg : config_t) return string
  is
  begin
    return "<jesd204 " & encoding_t'image(cfg.encoding)
      & " L=" & integer'image(cfg.lane_count)
      & " M=" & integer'image(cfg.converter_count)
      & " F=" & integer'image(cfg.frame_octet_count)
      & " S=" & integer'image(cfg.frame_sample_count)
      & " N=" & integer'image(cfg.sample_width)
      & " N'=" & integer'image(cfg.word_width)
      & " CS=" & integer'image(cfg.control_width)
      & " K=" & integer'image(cfg.multiframe_frame_count)
      & " E=" & integer'image(cfg.emb_multiblock_count)
      & " " & check_t'image(cfg.check)
      & " " & integer'image(line_rate_kbps(cfg)) & " kbps>";
  end function;

end package body jesd204;
