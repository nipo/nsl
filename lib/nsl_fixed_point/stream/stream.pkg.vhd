library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_data, nsl_fixed_point;
use nsl_data.bytestream.all;
use nsl_data.endian.all;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.complex.all;
use nsl_fixed_point.serialization.all;

-- Fixed point samples over AXI4-Stream.
--
-- Every beat carries a whole count of values, the lanes. All lanes
-- share one format. Values are serialized following a serialization
-- configuration and laid out in TDATA in increasing byte order, lane 0
-- first. Beats are always full: TKEEP and TSTRB are not used.
--
-- A stream carries channels, each with samples_per_beat successive
-- samples in every beat. A sample is real, taking one lane, or
-- complex, taking two lanes, real part first. Lanes are ordered by
-- sample in time first, then by channel, then by part:
--
--   lane = (beat_sample * channels + channel) * parts + part
--
-- Accessors below hide this order. Foreign layouts are converted to
-- and from it with q_lane_layout_t.
--
-- TUSER carries sideband: bits for the whole beat, then bits for each
-- lane. Beat sideband sits at TUSER(user-1 downto 0), sideband of lane
-- l at TUSER(user + (l+1) * lane_user - 1 downto user + l * lane_user).
--
-- TID, TDEST and TLAST are optional and carried as is.
--
-- Wire-level signals are plain nsl_amba.axi4_stream records, so any
-- AXI4-Stream component operates on such a stream unchanged. This
-- package adds a configuration record holding the sample layout next
-- to the AXI4-Stream configuration, and accessors expressing beats in
-- terms of samples.
package stream is

  subtype master_t is nsl_amba.axi4_stream.master_t;
  subtype slave_t is nsl_amba.axi4_stream.slave_t;
  subtype bus_t is nsl_amba.axi4_stream.bus_t;

  subtype master_vector is nsl_amba.axi4_stream.master_vector;
  subtype slave_vector is nsl_amba.axi4_stream.slave_vector;
  subtype bus_vector is nsl_amba.axi4_stream.bus_vector;

  constant na_suv: std_ulogic_vector(1 to 0) := (others => '-');

  -- The AXI4-Stream configuration is held rather than derived on use:
  -- accessors run in RTL. Values must only be built through
  -- q_stream_config().
  type q_stream_config_t is
  record
    stream: nsl_amba.axi4_stream.config_t;
    format: q_config_t;
    serial: q_serial_t;
    channels: positive;
    samples_per_beat: positive;
    is_complex: boolean;
    -- Derived from the three above
    lanes: positive;
    -- Sideband bits for the beat and for each lane
    user: natural;
    lane_user: natural;
  end record;

  type q_stream_config_vector is array (natural range <>) of q_stream_config_t;

  -- Fails if the beat does not fit the maximum AXI4-Stream data width,
  -- or its sideband the maximum user width
  function q_stream_config(
    format: q_config_t;
    channels: positive := 1;
    samples_per_beat: positive := 1;
    is_complex: boolean := false;
    serial: q_serial_t := q_serial_default_c;
    user: natural range 0 to nsl_amba.axi4_stream.max_user_width_c := 0;
    lane_user: natural range 0 to nsl_amba.axi4_stream.max_user_width_c := 0;
    id: natural range 0 to nsl_amba.axi4_stream.max_id_width_c := 0;
    dest: natural range 0 to nsl_amba.axi4_stream.max_dest_width_c := 0;
    ready: boolean := true;
    last: boolean := false) return q_stream_config_t;

  -- Whether samples and their lane sideband cross between two
  -- configurations unchanged
  function compatible(left, right: q_stream_config_t) return boolean;

  function as_stream_config(cfg: q_stream_config_t) return nsl_amba.axi4_stream.config_t;
  -- Bytes one sample takes in TDATA
  function sample_bytes(cfg: q_stream_config_t) return positive;

  function is_valid(cfg: q_stream_config_t; m: master_t) return boolean;
  function is_ready(cfg: q_stream_config_t; s: slave_t) return boolean;
  -- Whether a beat changes hands this cycle
  function is_taken(cfg: q_stream_config_t; m: master_t; s: slave_t) return boolean;
  -- Always true for a stream without TLAST
  function is_last(cfg: q_stream_config_t; m: master_t) return boolean;
  -- Beat sideband
  function user(cfg: q_stream_config_t; m: master_t) return std_ulogic_vector;
  -- Sideband of all lanes, lane 0 in the low bits
  function lane_users(cfg: q_stream_config_t; m: master_t) return std_ulogic_vector;
  function lane_user(cfg: q_stream_config_t; m: master_t; lane: natural) return std_ulogic_vector;
  function id(cfg: q_stream_config_t; m: master_t) return std_ulogic_vector;
  function dest(cfg: q_stream_config_t; m: master_t) return std_ulogic_vector;

  -- Lane holding a sample, or its imaginary part
  function lane_index(cfg: q_stream_config_t;
                      channel: natural := 0;
                      beat_sample: natural := 0;
                      imaginary: boolean := false) return natural;

  -- Values of all lanes, lane 0 at index 0
  function samples(cfg: q_stream_config_t; m: master_t) return q_vector;
  -- For real streams
  function sample(cfg: q_stream_config_t; m: master_t;
                  channel: natural := 0;
                  beat_sample: natural := 0) return q_t;
  -- For complex streams
  function complex_sample(cfg: q_stream_config_t; m: master_t;
                          channel: natural := 0;
                          beat_sample: natural := 0) return q_complex_t;
  -- All samples of a complex stream, in lane order
  function complex_samples(cfg: q_stream_config_t; m: master_t) return q_complex_vector;

  -- samples must hold one value per lane. Sideband left out reads as
  -- zero, lane_users is laid out as lane_users() returns it.
  function transfer(cfg: q_stream_config_t;
                    samples: q_vector;
                    id: std_ulogic_vector := na_suv;
                    user: std_ulogic_vector := na_suv;
                    lane_users: std_ulogic_vector := na_suv;
                    dest: std_ulogic_vector := na_suv;
                    valid: boolean := true;
                    last: boolean := false) return master_t;
  -- For streams of one real sample per beat
  function transfer(cfg: q_stream_config_t;
                    sample: q_t;
                    id: std_ulogic_vector := na_suv;
                    user: std_ulogic_vector := na_suv;
                    lane_users: std_ulogic_vector := na_suv;
                    dest: std_ulogic_vector := na_suv;
                    valid: boolean := true;
                    last: boolean := false) return master_t;

  -- For complex streams, samples in lane order
  function transfer(cfg: q_stream_config_t;
                    samples: q_complex_vector;
                    id: std_ulogic_vector := na_suv;
                    user: std_ulogic_vector := na_suv;
                    lane_users: std_ulogic_vector := na_suv;
                    dest: std_ulogic_vector := na_suv;
                    valid: boolean := true;
                    last: boolean := false) return master_t;
  -- For streams of one complex sample per beat
  function transfer(cfg: q_stream_config_t;
                    sample: q_complex_t;
                    id: std_ulogic_vector := na_suv;
                    user: std_ulogic_vector := na_suv;
                    lane_users: std_ulogic_vector := na_suv;
                    dest: std_ulogic_vector := na_suv;
                    valid: boolean := true;
                    last: boolean := false) return master_t;

  function transfer_defaults(cfg: q_stream_config_t) return master_t;

  function accept(cfg: q_stream_config_t;
                  ready: boolean := false) return slave_t;

  -- Foreign lane layout, mapping samples of a stream of lanes values
  -- to lanes:
  --
  --   lane = part_offset + channel * channel_stride
  --          + beat_sample * sample_stride
  --
  -- where part_offset is re_offset, or im_offset for imaginary parts
  -- of complex samples. Lanes no sample maps to are ignored. Values
  -- must only be built through q_lane_layout().
  type q_lane_layout_t is
  record
    lanes: positive;
    channels: positive;
    samples_per_beat: positive;
    is_complex: boolean;
    re_offset: natural;
    im_offset: natural;
    channel_stride: integer;
    sample_stride: integer;
  end record;

  -- Fails if a sample maps outside lanes or two samples share a lane
  function q_lane_layout(
    lanes: positive;
    channels: positive := 1;
    samples_per_beat: positive := 1;
    is_complex: boolean := false;
    re_offset: natural := 0;
    im_offset: natural := 0;
    channel_stride: integer := 0;
    sample_stride: integer := 0) return q_lane_layout_t;

  -- Lane of a sample, or its imaginary part, in the foreign layout
  function lane_index(layout: q_lane_layout_t;
                      channel: natural := 0;
                      beat_sample: natural := 0;
                      imaginary: boolean := false) return natural;

  -- Values of layout.lanes foreign lanes in canonical lane order
  function to_canonical(layout: q_lane_layout_t; v: q_vector) return q_vector;
  -- Values in canonical lane order to layout.lanes foreign lanes,
  -- lanes no sample maps to are undefined
  function from_canonical(layout: q_lane_layout_t; v: q_vector) return q_vector;

  -- Beat conversions between a foreign stream and a canonical one.
  -- Configurations must share format, serialization and lane
  -- sideband width, and both match the layout. Lane sideband follows
  -- its samples, beat sideband, TID, TDEST, TLAST and TVALID are
  -- carried.
  function to_canonical(foreign: q_stream_config_t;
                        layout: q_lane_layout_t;
                        canonical: q_stream_config_t;
                        m: master_t) return master_t;
  function from_canonical(canonical: q_stream_config_t;
                          layout: q_lane_layout_t;
                          foreign: q_stream_config_t;
                          m: master_t) return master_t;

  -- Streams of in_c side by side as one stream of out_c, channels of
  -- inputs(i) taking channels i * in_c.channels and on. out_c has
  -- in_c's format, samples per beat, complexity and lane sideband
  -- width, and as many channels as all inputs. This adds no storage:
  -- inputs must present their beats in the same cycles, which is
  -- asserted. Lane sideband follows its samples, valid, beat sideband,
  -- TID, TDEST and TLAST come from the leftmost input.
  function merge_channels(in_c: q_stream_config_t;
                          inputs: master_vector;
                          out_c: q_stream_config_t) return master_t;

  -- Channels first_channel and on of a stream of in_c as a stream of
  -- out_c. out_c has in_c's format, samples per beat, complexity and
  -- lane sideband width, and no more channels than are left. Valid,
  -- lane sideband of selected samples, beat sideband, TID, TDEST and
  -- TLAST are carried.
  function select_channels(in_c: q_stream_config_t;
                           m: master_t;
                           out_c: q_stream_config_t;
                           first_channel: natural := 0) return master_t;

end package stream;

package body stream is

  function q_stream_config(
    format: q_config_t;
    channels: positive := 1;
    samples_per_beat: positive := 1;
    is_complex: boolean := false;
    serial: q_serial_t := q_serial_default_c;
    user: natural range 0 to nsl_amba.axi4_stream.max_user_width_c := 0;
    lane_user: natural range 0 to nsl_amba.axi4_stream.max_user_width_c := 0;
    id: natural range 0 to nsl_amba.axi4_stream.max_id_width_c := 0;
    dest: natural range 0 to nsl_amba.axi4_stream.max_dest_width_c := 0;
    ready: boolean := true;
    last: boolean := false) return q_stream_config_t
  is
    function parts return positive is
    begin
      if is_complex then
        return 2;
      end if;
      return 1;
    end function;
    constant lanes: positive := samples_per_beat * channels * parts;
    constant beat_bytes_c: natural := lanes * container_bytes(format, serial);
    constant user_bits_c: natural := user + lanes * lane_user;
  begin
    assert user_bits_c <= nsl_amba.axi4_stream.max_user_width_c
      report "q_stream_config: " & integer'image(user) & " beat and "
      & integer'image(lanes) & " lanes of " & integer'image(lane_user)
      & " sideband bits do not fit in maximum stream user width"
      severity failure;

    assert beat_bytes_c <= nsl_amba.axi4_stream.max_data_width_c
      report "q_stream_config: " & integer'image(lanes) & " lanes of "
      & integer'image(container_bytes(format, serial))
      & " bytes do not fit in maximum stream data width"
      severity failure;

    return q_stream_config_t'(
      stream => nsl_amba.axi4_stream.config(
        bytes => beat_bytes_c,
        user => user_bits_c,
        id => id,
        dest => dest,
        keep => false,
        strobe => false,
        ready => ready,
        last => last),
      format => format,
      serial => serial,
      channels => channels,
      samples_per_beat => samples_per_beat,
      is_complex => is_complex,
      lanes => lanes,
      user => user,
      lane_user => lane_user);
  end function;

  function as_stream_config(cfg: q_stream_config_t) return nsl_amba.axi4_stream.config_t
  is
  begin
    return cfg.stream;
  end function;

  function sample_bytes(cfg: q_stream_config_t) return positive
  is
  begin
    return container_bytes(cfg.format, cfg.serial);
  end function;

  function compatible(left, right: q_stream_config_t) return boolean
  is
  begin
    return same_format(left.format, right.format)
      and left.channels = right.channels
      and left.samples_per_beat = right.samples_per_beat
      and left.is_complex = right.is_complex
      and left.lane_user = right.lane_user
      and sample_bytes(left) = sample_bytes(right)
      and left.serial.coding = right.serial.coding
      and left.serial.alignment = right.serial.alignment
      and left.serial.endian = right.serial.endian;
  end function;

  function is_valid(cfg: q_stream_config_t; m: master_t) return boolean
  is
  begin
    return nsl_amba.axi4_stream.is_valid(cfg.stream, m);
  end function;

  function is_ready(cfg: q_stream_config_t; s: slave_t) return boolean
  is
  begin
    return nsl_amba.axi4_stream.is_ready(cfg.stream, s);
  end function;

  function is_taken(cfg: q_stream_config_t; m: master_t; s: slave_t) return boolean
  is
  begin
    return is_valid(cfg, m) and is_ready(cfg, s);
  end function;

  function is_last(cfg: q_stream_config_t; m: master_t) return boolean
  is
  begin
    return nsl_amba.axi4_stream.is_last(cfg.stream, m);
  end function;

  function user(cfg: q_stream_config_t; m: master_t) return std_ulogic_vector
  is
  begin
    return m.user(cfg.user-1 downto 0);
  end function;

  function lane_users(cfg: q_stream_config_t; m: master_t) return std_ulogic_vector
  is
    constant ret: std_ulogic_vector(cfg.lanes * cfg.lane_user - 1 downto 0)
      := m.user(cfg.user + cfg.lanes * cfg.lane_user - 1 downto cfg.user);
  begin
    return ret;
  end function;

  function lane_user(cfg: q_stream_config_t; m: master_t; lane: natural) return std_ulogic_vector
  is
    constant base: natural := cfg.user + lane * cfg.lane_user;
    constant ret: std_ulogic_vector(cfg.lane_user - 1 downto 0)
      := m.user(base + cfg.lane_user - 1 downto base);
  begin
    assert lane < cfg.lanes
      report "lane_user: lane " & integer'image(lane)
      & " of a stream of " & integer'image(cfg.lanes)
      severity failure;
    return ret;
  end function;

  function id(cfg: q_stream_config_t; m: master_t) return std_ulogic_vector
  is
  begin
    return nsl_amba.axi4_stream.id(cfg.stream, m);
  end function;

  function dest(cfg: q_stream_config_t; m: master_t) return std_ulogic_vector
  is
  begin
    return nsl_amba.axi4_stream.dest(cfg.stream, m);
  end function;

  function samples(cfg: q_stream_config_t; m: master_t) return q_vector
  is
    constant data: byte_string(0 to cfg.lanes * sample_bytes(cfg) - 1)
      := nsl_amba.axi4_stream.bytes(cfg.stream, m, BYTE_ORDER_INCREASING);
  begin
    return vector_from_bytes(cfg.format, cfg.serial, data);
  end function;

  function parts(is_complex: boolean) return positive
  is
  begin
    if is_complex then
      return 2;
    end if;
    return 1;
  end function;

  function part(imaginary: boolean) return natural
  is
  begin
    if imaginary then
      return 1;
    end if;
    return 0;
  end function;

  function lane_index(cfg: q_stream_config_t;
                      channel: natural := 0;
                      beat_sample: natural := 0;
                      imaginary: boolean := false) return natural
  is
  begin
    assert channel < cfg.channels and beat_sample < cfg.samples_per_beat
      and (cfg.is_complex or not imaginary)
      report "lane_index: no sample " & integer'image(beat_sample)
      & " of channel " & integer'image(channel) & " in this stream"
      severity failure;
    return (beat_sample * cfg.channels + channel) * parts(cfg.is_complex)
      + part(imaginary);
  end function;

  function lane_value(cfg: q_stream_config_t; m: master_t; lane: natural) return q_t
  is
    constant sb: positive := sample_bytes(cfg);
    constant data: byte_string(0 to cfg.lanes * sb - 1)
      := nsl_amba.axi4_stream.bytes(cfg.stream, m, BYTE_ORDER_INCREASING);
  begin
    return from_bytes(cfg.format, cfg.serial, data(lane * sb to lane * sb + sb - 1));
  end function;

  function sample(cfg: q_stream_config_t; m: master_t;
                  channel: natural := 0;
                  beat_sample: natural := 0) return q_t
  is
  begin
    assert not cfg.is_complex
      report "sample: stream carries complex samples"
      severity failure;
    return lane_value(cfg, m, lane_index(cfg, channel, beat_sample));
  end function;

  function complex_sample(cfg: q_stream_config_t; m: master_t;
                          channel: natural := 0;
                          beat_sample: natural := 0) return q_complex_t
  is
  begin
    assert cfg.is_complex
      report "complex_sample: stream carries real samples"
      severity failure;
    return to_complex(lane_value(cfg, m, lane_index(cfg, channel, beat_sample, false)),
                      lane_value(cfg, m, lane_index(cfg, channel, beat_sample, true)));
  end function;

  function complex_samples(cfg: q_stream_config_t; m: master_t) return q_complex_vector
  is
  begin
    assert cfg.is_complex
      report "complex_samples: stream carries real samples"
      severity failure;
    return deinterleaved(samples(cfg, m));
  end function;

  function transfer(cfg: q_stream_config_t;
                    samples: q_vector;
                    id: std_ulogic_vector := na_suv;
                    user: std_ulogic_vector := na_suv;
                    lane_users: std_ulogic_vector := na_suv;
                    dest: std_ulogic_vector := na_suv;
                    valid: boolean := true;
                    last: boolean := false) return master_t
  is
    constant lane_bits: natural := cfg.lanes * cfg.lane_user;
    variable all_user: std_ulogic_vector(cfg.user + lane_bits - 1 downto 0)
      := (others => '0');
  begin
    assert samples'length = cfg.lanes
      report "transfer: " & integer'image(samples'length)
      & " samples for " & integer'image(cfg.lanes) & " lanes"
      severity failure;
    assert user'length = 0 or user'length = cfg.user
      report "transfer: " & integer'image(user'length)
      & " bits of beat sideband for " & integer'image(cfg.user)
      severity failure;
    assert lane_users'length = 0 or lane_users'length = lane_bits
      report "transfer: " & integer'image(lane_users'length)
      & " bits of lane sideband for " & integer'image(lane_bits)
      severity failure;

    if user'length /= 0 then
      all_user(cfg.user - 1 downto 0) := user;
    end if;
    if lane_users'length /= 0 then
      all_user(all_user'left downto cfg.user) := lane_users;
    end if;

    return nsl_amba.axi4_stream.transfer(
      cfg => cfg.stream,
      bytes => to_bytes(cfg.format, cfg.serial, samples),
      order => BYTE_ORDER_INCREASING,
      id => id,
      user => all_user,
      dest => dest,
      valid => valid,
      last => last);
  end function;

  function transfer(cfg: q_stream_config_t;
                    sample: q_t;
                    id: std_ulogic_vector := na_suv;
                    user: std_ulogic_vector := na_suv;
                    lane_users: std_ulogic_vector := na_suv;
                    dest: std_ulogic_vector := na_suv;
                    valid: boolean := true;
                    last: boolean := false) return master_t
  is
    constant one: q_vector(0 to 0) := (0 => sample);
  begin
    assert not cfg.is_complex
      report "transfer: stream carries complex samples"
      severity failure;
    return transfer(cfg, one, id, user, lane_users, dest, valid, last);
  end function;

  function transfer(cfg: q_stream_config_t;
                    samples: q_complex_vector;
                    id: std_ulogic_vector := na_suv;
                    user: std_ulogic_vector := na_suv;
                    lane_users: std_ulogic_vector := na_suv;
                    dest: std_ulogic_vector := na_suv;
                    valid: boolean := true;
                    last: boolean := false) return master_t
  is
  begin
    assert cfg.is_complex
      report "transfer: stream carries real samples"
      severity failure;
    return transfer(cfg, interleaved(samples), id, user, lane_users, dest, valid, last);
  end function;

  function transfer(cfg: q_stream_config_t;
                    sample: q_complex_t;
                    id: std_ulogic_vector := na_suv;
                    user: std_ulogic_vector := na_suv;
                    lane_users: std_ulogic_vector := na_suv;
                    dest: std_ulogic_vector := na_suv;
                    valid: boolean := true;
                    last: boolean := false) return master_t
  is
    constant one: q_complex_vector(0 to 0) := (0 => sample);
  begin
    return transfer(cfg, one, id, user, lane_users, dest, valid, last);
  end function;

  function transfer_defaults(cfg: q_stream_config_t) return master_t
  is
  begin
    return nsl_amba.axi4_stream.transfer_defaults(cfg.stream);
  end function;

  function accept(cfg: q_stream_config_t;
                  ready: boolean := false) return slave_t
  is
  begin
    return nsl_amba.axi4_stream.accept(cfg.stream, ready);
  end function;

  function raw_lane(layout: q_lane_layout_t;
                    channel: natural;
                    beat_sample: natural;
                    imaginary: boolean) return integer
  is
    variable offset: natural := layout.re_offset;
  begin
    if imaginary then
      offset := layout.im_offset;
    end if;
    return offset + channel * layout.channel_stride
      + beat_sample * layout.sample_stride;
  end function;

  function q_lane_layout(
    lanes: positive;
    channels: positive := 1;
    samples_per_beat: positive := 1;
    is_complex: boolean := false;
    re_offset: natural := 0;
    im_offset: natural := 0;
    channel_stride: integer := 0;
    sample_stride: integer := 0) return q_lane_layout_t
  is
    constant ret: q_lane_layout_t := (
      lanes => lanes,
      channels => channels,
      samples_per_beat => samples_per_beat,
      is_complex => is_complex,
      re_offset => re_offset,
      im_offset => im_offset,
      channel_stride => channel_stride,
      sample_stride => sample_stride);
    variable used: bit_vector(0 to lanes - 1) := (others => '0');
    variable l: integer;
  begin
    for s in 0 to samples_per_beat - 1
    loop
      for c in 0 to channels - 1
      loop
        for k in 0 to parts(is_complex) - 1
        loop
          l := raw_lane(ret, c, s, k = 1);
          assert l >= 0 and l < lanes
            report "q_lane_layout: sample " & integer'image(s)
            & " of channel " & integer'image(c) & " maps to lane "
            & integer'image(l) & ", out of " & integer'image(lanes)
            severity failure;
          assert used(l) = '0'
            report "q_lane_layout: lane " & integer'image(l)
            & " holds more than one value"
            severity failure;
          used(l) := '1';
        end loop;
      end loop;
    end loop;
    return ret;
  end function;

  function lane_index(layout: q_lane_layout_t;
                      channel: natural := 0;
                      beat_sample: natural := 0;
                      imaginary: boolean := false) return natural
  is
  begin
    assert channel < layout.channels and beat_sample < layout.samples_per_beat
      and (layout.is_complex or not imaginary)
      report "lane_index: no sample " & integer'image(beat_sample)
      & " of channel " & integer'image(channel) & " in this layout"
      severity failure;
    return raw_lane(layout, channel, beat_sample, imaginary);
  end function;

  function canonical_lanes(layout: q_lane_layout_t) return positive
  is
  begin
    return layout.samples_per_beat * layout.channels * parts(layout.is_complex);
  end function;

  -- Foreign lane of each canonical lane
  type lane_map_t is array (natural range <>) of natural;

  function lane_map(layout: q_lane_layout_t) return lane_map_t
  is
    variable ret: lane_map_t(0 to canonical_lanes(layout) - 1);
    variable i: natural := 0;
  begin
    for s in 0 to layout.samples_per_beat - 1
    loop
      for c in 0 to layout.channels - 1
      loop
        for k in 0 to parts(layout.is_complex) - 1
        loop
          ret(i) := raw_lane(layout, c, s, k = 1);
          i := i + 1;
        end loop;
      end loop;
    end loop;
    return ret;
  end function;

  function to_canonical(layout: q_lane_layout_t; v: q_vector) return q_vector
  is
    constant lanes_of: lane_map_t := lane_map(layout);
    alias xv: q_vector(0 to v'length - 1) is v;
    variable ret: q_vector(lanes_of'range);
  begin
    assert v'length = layout.lanes
      report "to_canonical: " & integer'image(v'length)
      & " values for a layout of " & integer'image(layout.lanes) & " lanes"
      severity failure;
    for i in lanes_of'range
    loop
      ret(i) := xv(lanes_of(i));
    end loop;
    return ret;
  end function;

  function from_canonical(layout: q_lane_layout_t; v: q_vector) return q_vector
  is
    constant lanes_of: lane_map_t := lane_map(layout);
    alias xv: q_vector(0 to v'length - 1) is v;
    variable ret: q_vector(0 to layout.lanes - 1);
  begin
    assert v'length = lanes_of'length
      report "from_canonical: " & integer'image(v'length)
      & " values for " & integer'image(lanes_of'length) & " canonical lanes"
      severity failure;
    for i in lanes_of'range
    loop
      ret(lanes_of(i)) := xv(i);
    end loop;
    return ret;
  end function;

  procedure check_pair(context: string;
                       foreign: q_stream_config_t;
                       layout: q_lane_layout_t;
                       canonical: q_stream_config_t)
  is
  begin
    assert foreign.lanes = layout.lanes
      report context & ": foreign stream has " & integer'image(foreign.lanes)
      & " lanes, layout " & integer'image(layout.lanes)
      severity failure;
    assert canonical.channels = layout.channels
      and canonical.samples_per_beat = layout.samples_per_beat
      and canonical.is_complex = layout.is_complex
      report context & ": canonical stream does not match the layout"
      severity failure;
    assert same_format(foreign.format, canonical.format)
      and foreign.lane_user = canonical.lane_user
      and foreign.user = canonical.user
      report context & ": streams differ in format or sideband"
      severity failure;
  end procedure;

  -- Lane sideband in canonical lane order
  function lane_users_to_canonical(foreign: q_stream_config_t;
                                   layout: q_lane_layout_t;
                                   m: master_t) return std_ulogic_vector
  is
    constant lanes_of: lane_map_t := lane_map(layout);
    constant w: natural := foreign.lane_user;
    constant all_users: std_ulogic_vector(foreign.lanes * w - 1 downto 0)
      := lane_users(foreign, m);
    variable ret: std_ulogic_vector(lanes_of'length * w - 1 downto 0);
  begin
    for i in lanes_of'range
    loop
      ret((i + 1) * w - 1 downto i * w)
        := all_users((lanes_of(i) + 1) * w - 1 downto lanes_of(i) * w);
    end loop;
    return ret;
  end function;

  function lane_users_from_canonical(canonical: q_stream_config_t;
                                     layout: q_lane_layout_t;
                                     m: master_t) return std_ulogic_vector
  is
    constant lanes_of: lane_map_t := lane_map(layout);
    constant w: natural := canonical.lane_user;
    constant all_users: std_ulogic_vector(canonical.lanes * w - 1 downto 0)
      := lane_users(canonical, m);
    variable ret: std_ulogic_vector(layout.lanes * w - 1 downto 0)
      := (others => '0');
  begin
    for i in lanes_of'range
    loop
      ret((lanes_of(i) + 1) * w - 1 downto lanes_of(i) * w)
        := all_users((i + 1) * w - 1 downto i * w);
    end loop;
    return ret;
  end function;

  function to_canonical(foreign: q_stream_config_t;
                        layout: q_lane_layout_t;
                        canonical: q_stream_config_t;
                        m: master_t) return master_t
  is
  begin
    check_pair("to_canonical", foreign, layout, canonical);
    return transfer(canonical,
                    to_canonical(layout, samples(foreign, m)),
                    id => id(foreign, m),
                    user => user(foreign, m),
                    lane_users => lane_users_to_canonical(foreign, layout, m),
                    dest => dest(foreign, m),
                    valid => is_valid(foreign, m),
                    last => is_last(foreign, m));
  end function;

  function from_canonical(canonical: q_stream_config_t;
                          layout: q_lane_layout_t;
                          foreign: q_stream_config_t;
                          m: master_t) return master_t
  is
  begin
    check_pair("from_canonical", foreign, layout, canonical);
    return transfer(foreign,
                    from_canonical(layout, samples(canonical, m)),
                    id => id(canonical, m),
                    user => user(canonical, m),
                    lane_users => lane_users_from_canonical(canonical, layout, m),
                    dest => dest(canonical, m),
                    valid => is_valid(canonical, m),
                    last => is_last(canonical, m));
  end function;

  procedure check_channel_pair(context: string; wide, narrow: q_stream_config_t)
  is
  begin
    assert same_format(wide.format, narrow.format)
      and wide.samples_per_beat = narrow.samples_per_beat
      and wide.is_complex = narrow.is_complex
      and wide.lane_user = narrow.lane_user
      report context & ": streams differ in format, samples per beat, complexity or lane sideband"
      severity failure;
  end procedure;

  function merge_channels(in_c: q_stream_config_t;
                          inputs: master_vector;
                          out_c: q_stream_config_t) return master_t
  is
    alias xi: master_vector(0 to inputs'length - 1) is inputs;
    constant parts_c: positive := parts(in_c.is_complex);
    constant w: natural := in_c.lane_user;
    variable v: q_vector(0 to out_c.lanes - 1);
    variable sb: std_ulogic_vector(out_c.lanes * w - 1 downto 0);
    variable iv: q_vector(0 to in_c.lanes - 1);
    variable isb: std_ulogic_vector(in_c.lanes * w - 1 downto 0);
    variable li, lo: natural;
  begin
    check_channel_pair("merge_channels", out_c, in_c);
    assert out_c.channels = in_c.channels * xi'length
      report "merge_channels: output must have the channels of all inputs"
      severity failure;
    for i in xi'range
    loop
      assert is_valid(in_c, xi(i)) = is_valid(in_c, xi(0))
        report "merge_channels: input " & integer'image(i)
        & " does not agree with input 0 on valid"
        severity failure;
      iv := samples(in_c, xi(i));
      isb := lane_users(in_c, xi(i));
      for s in 0 to in_c.samples_per_beat - 1
      loop
        for c in 0 to in_c.channels - 1
        loop
          for k in 0 to parts_c - 1
          loop
            li := lane_index(in_c, c, s, k = 1);
            lo := lane_index(out_c, i * in_c.channels + c, s, k = 1);
            v(lo) := iv(li);
            sb((lo + 1) * w - 1 downto lo * w) := isb((li + 1) * w - 1 downto li * w);
          end loop;
        end loop;
      end loop;
    end loop;
    return transfer(out_c, v,
                    id => id(in_c, xi(0)),
                    user => user(in_c, xi(0)),
                    lane_users => sb,
                    dest => dest(in_c, xi(0)),
                    valid => is_valid(in_c, xi(0)),
                    last => is_last(in_c, xi(0)));
  end function;

  function select_channels(in_c: q_stream_config_t;
                           m: master_t;
                           out_c: q_stream_config_t;
                           first_channel: natural := 0) return master_t
  is
    constant parts_c: positive := parts(in_c.is_complex);
    constant w: natural := in_c.lane_user;
    constant iv: q_vector(0 to in_c.lanes - 1) := samples(in_c, m);
    constant isb: std_ulogic_vector(in_c.lanes * w - 1 downto 0) := lane_users(in_c, m);
    variable v: q_vector(0 to out_c.lanes - 1);
    variable sb: std_ulogic_vector(out_c.lanes * w - 1 downto 0);
    variable li, lo: natural;
  begin
    check_channel_pair("select_channels", in_c, out_c);
    assert first_channel + out_c.channels <= in_c.channels
      report "select_channels: channels out of the input stream"
      severity failure;
    for s in 0 to out_c.samples_per_beat - 1
    loop
      for c in 0 to out_c.channels - 1
      loop
        for k in 0 to parts_c - 1
        loop
          li := lane_index(in_c, first_channel + c, s, k = 1);
          lo := lane_index(out_c, c, s, k = 1);
          v(lo) := iv(li);
          sb((lo + 1) * w - 1 downto lo * w) := isb((li + 1) * w - 1 downto li * w);
        end loop;
      end loop;
    end loop;
    return transfer(out_c, v,
                    id => id(in_c, m),
                    user => user(in_c, m),
                    lane_users => sb,
                    dest => dest(in_c, m),
                    valid => is_valid(in_c, m),
                    last => is_last(in_c, m));
  end function;

end package body stream;
