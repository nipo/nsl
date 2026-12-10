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
-- Every beat carries a whole count of samples, the lanes. All lanes
-- share one format. Samples are serialized following a serialization
-- configuration and laid out in TDATA in increasing byte order, lane 0
-- first. Beats are always full: TKEEP and TSTRB are not used.
--
-- TUSER carries sideband: bits for the whole beat, then bits for each
-- lane. Beat sideband sits at TUSER(user-1 downto 0), sideband of lane
-- l at TUSER(user + (l+1) * lane_user - 1 downto user + l * lane_user).
--
-- TID, TDEST and TLAST are optional and carried as is.
--
-- A complex sample takes two lanes, real part in lane 0, imaginary
-- part in lane 1.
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
    lanes: positive := 1;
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

  -- Samples of format cfg.format, lanes of them, lane 0 at index 0
  function samples(cfg: q_stream_config_t; m: master_t) return q_vector;
  function sample(cfg: q_stream_config_t; m: master_t; lane: natural := 0) return q_t;

  -- samples must hold one sample per lane. Sideband left out reads as
  -- zero, lane_users is laid out as lane_users() returns it.
  function transfer(cfg: q_stream_config_t;
                    samples: q_vector;
                    id: std_ulogic_vector := na_suv;
                    user: std_ulogic_vector := na_suv;
                    lane_users: std_ulogic_vector := na_suv;
                    dest: std_ulogic_vector := na_suv;
                    valid: boolean := true;
                    last: boolean := false) return master_t;
  -- For single lane streams
  function transfer(cfg: q_stream_config_t;
                    sample: q_t;
                    id: std_ulogic_vector := na_suv;
                    user: std_ulogic_vector := na_suv;
                    lane_users: std_ulogic_vector := na_suv;
                    dest: std_ulogic_vector := na_suv;
                    valid: boolean := true;
                    last: boolean := false) return master_t;

  -- For complex samples, cfg must have two lanes
  function complex_sample(cfg: q_stream_config_t; m: master_t) return q_complex_t;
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

end package stream;

package body stream is

  function q_stream_config(
    format: q_config_t;
    lanes: positive := 1;
    serial: q_serial_t := q_serial_default_c;
    user: natural range 0 to nsl_amba.axi4_stream.max_user_width_c := 0;
    lane_user: natural range 0 to nsl_amba.axi4_stream.max_user_width_c := 0;
    id: natural range 0 to nsl_amba.axi4_stream.max_id_width_c := 0;
    dest: natural range 0 to nsl_amba.axi4_stream.max_dest_width_c := 0;
    ready: boolean := true;
    last: boolean := false) return q_stream_config_t
  is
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
      and left.lanes = right.lanes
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

  function sample(cfg: q_stream_config_t; m: master_t; lane: natural := 0) return q_t
  is
    constant sb: positive := sample_bytes(cfg);
    constant data: byte_string(0 to cfg.lanes * sb - 1)
      := nsl_amba.axi4_stream.bytes(cfg.stream, m, BYTE_ORDER_INCREASING);
  begin
    assert lane < cfg.lanes
      report "sample: lane " & integer'image(lane)
      & " of a stream of " & integer'image(cfg.lanes)
      severity failure;
    return from_bytes(cfg.format, cfg.serial, data(lane * sb to lane * sb + sb - 1));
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
    return transfer(cfg, one, id, user, lane_users, dest, valid, last);
  end function;

  function complex_sample(cfg: q_stream_config_t; m: master_t) return q_complex_t
  is
  begin
    assert cfg.lanes = 2
      report "complex_sample: a stream of " & integer'image(cfg.lanes)
      & " lanes does not carry complex samples"
      severity failure;
    return to_complex(sample(cfg, m, 0), sample(cfg, m, 1));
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
    assert cfg.lanes = 2
      report "transfer: a stream of " & integer'image(cfg.lanes)
      & " lanes does not carry complex samples"
      severity failure;
    return transfer(cfg, interleaved(one), id, user, lane_users, dest, valid, last);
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

end package body stream;
