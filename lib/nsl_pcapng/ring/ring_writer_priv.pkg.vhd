library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_data;
use nsl_data.bytestream.all;

-- Internals of nsl_pcapng.ring.ring_writer.
package ring_writer_priv is

  constant max_track_count_c : natural := 32;

  subtype track_t is natural range 0 to max_track_count_c-1;
  -- Ring offsets, modulo twice the ring size
  subtype ptr_t is unsigned(31 downto 0);
  subtype addr_t is unsigned(63 downto 0);

  type ptr_vector is array(natural range <>) of ptr_t;
  type addr_vector is array(natural range <>) of addr_t;

  -- Per-track configuration, as the frontend uses it
  type track_config_t is
  record
    -- Ring base, aligned
    base: addr_t;
    -- Ring size - 1
    ring_mask: ptr_t;
    -- 2 * ring size - 1
    ptr_mask: ptr_t;
    -- Release pointer + ring size, modulo twice the ring size
    limit: ptr_t;
    drop_policy: boolean;
    cut_request: boolean;
  end record;

  type track_config_vector is array(natural range <>) of track_config_t;

  -- Per-track status, from the frontend
  type track_status_t is
  record
    is_open: boolean;
    discard: boolean;
  end record;

  type track_status_vector is array(natural range <>) of track_status_t;

  -- Frontend event pulses, for counters
  type event_t is
  record
    abort: boolean;
    drop: boolean;
    stray: boolean;
    track: track_t;
  end record;

  constant event_none_c : event_t := (
    abort => false, drop => false, stray => false, track => 0);

  -- Committed pointer update, from the AXI engine
  type commit_t is
  record
    valid: boolean;
    -- Block is an EPB (counted as a record), a cut padding otherwise
    epb: boolean;
    cut: boolean;
    track: track_t;
    ptr: ptr_t;
  end record;

  constant commit_none_c : commit_t := (
    valid => false, epb => false, cut => false, track => 0, ptr => (others => '0'));

  -- Write descriptor, from frontend to AXI engine.
  --
  -- A burst descriptor (burst true) is one AXI burst of len_m1+1
  -- beats from the beat fifo.  Otherwise, it is a marker carrying a
  -- commit only.  A commit is reported once the write response of the
  -- burst, and every previous one, is received.
  type desc_t is
  record
    addr: addr_t;
    len_m1: unsigned(7 downto 0);
    burst: boolean;
    commit: boolean;
    epb: boolean;
    cut: boolean;
    track: track_t;
    ptr: ptr_t;
  end record;

  constant desc_none_c : desc_t := (
    addr => (others => '-'), len_m1 => (others => '-'),
    burst => false, commit => false, epb => false, cut => false,
    track => 0, ptr => (others => '-'));

  function desc_width(addr_width: natural) return natural;
  function desc_pack(d: desc_t; addr_width: natural) return std_ulogic_vector;
  function desc_unpack(v: std_ulogic_vector; addr_width: natural) return desc_t;

  function beat_width(bytes: natural) return natural;
  function beat_pack(data: byte_string; strb: std_ulogic_vector) return std_ulogic_vector;
  function beat_data(v: std_ulogic_vector; bytes: natural) return byte_string;
  function beat_strb(v: std_ulogic_vector; bytes: natural) return std_ulogic_vector;

  -- Beats in a burst: up to 16, limited by the AXI length field and
  -- by 4 kB pages.
  function burst_beats_l2(cfg: nsl_amba.axi4_mm.config_t) return natural;

  component ring_writer_registers is
    generic(
      apb_config_c : nsl_amba.apb.config_t;
      axi_config_c : nsl_amba.axi4_mm.config_t;
      track_count_c : positive;
      alignment_l2_c : natural
      );
    port(
      clock_i : in std_ulogic;
      reset_n_i : in std_ulogic;

      apb_i : in nsl_amba.apb.master_t;
      apb_o : out nsl_amba.apb.slave_t;
      irq_o : out std_ulogic;

      enable_o : out std_ulogic;
      start_o : out std_ulogic;
      config_o : out track_config_vector(0 to track_count_c-1);

      status_i : in track_status_vector(0 to track_count_c-1);
      event_i : in event_t;
      frontend_idle_i : in std_ulogic;
      pushed_i : in unsigned(7 downto 0);
      commit_i : in commit_t;
      retired_i : in unsigned(7 downto 0);
      bus_error_i : in std_ulogic
      );
  end component;

  component ring_writer_frontend is
    generic(
      in_config_c : nsl_amba.axi4_stream.config_t;
      axi_config_c : nsl_amba.axi4_mm.config_t;
      track_count_c : positive;
      alignment_l2_c : natural;
      pen_c : natural
      );
    port(
      clock_i : in std_ulogic;
      reset_n_i : in std_ulogic;

      in_i : in nsl_amba.axi4_stream.master_t;
      in_o : out nsl_amba.axi4_stream.slave_t;

      enable_i : in std_ulogic;
      start_i : in std_ulogic;
      config_i : in track_config_vector(0 to track_count_c-1);
      status_o : out track_status_vector(0 to track_count_c-1);
      event_o : out event_t;
      idle_o : out std_ulogic;
      pushed_o : out unsigned(7 downto 0);

      beat_o : out std_ulogic_vector(beat_width(2**axi_config_c.data_bus_width_l2)-1 downto 0);
      beat_valid_o : out std_ulogic;
      beat_ready_i : in std_ulogic;

      desc_o : out std_ulogic_vector(desc_width(axi_config_c.address_width)-1 downto 0);
      desc_valid_o : out std_ulogic;
      desc_ready_i : in std_ulogic
      );
  end component;

  component ring_writer_engine is
    generic(
      axi_config_c : nsl_amba.axi4_mm.config_t
      );
    port(
      clock_i : in std_ulogic;
      reset_n_i : in std_ulogic;

      axi_o : out nsl_amba.axi4_mm.master_t;
      axi_i : in nsl_amba.axi4_mm.slave_t;

      beat_i : in std_ulogic_vector(beat_width(2**axi_config_c.data_bus_width_l2)-1 downto 0);
      beat_valid_i : in std_ulogic;
      beat_ready_o : out std_ulogic;

      desc_i : in std_ulogic_vector(desc_width(axi_config_c.address_width)-1 downto 0);
      desc_valid_i : in std_ulogic;
      desc_ready_o : out std_ulogic;

      commit_o : out commit_t;
      retired_o : out unsigned(7 downto 0);
      bus_error_o : out std_ulogic
      );
  end component;

end package;

package body ring_writer_priv is

  constant track_bits_c : natural := 5;

  function desc_width(addr_width: natural) return natural is
  begin
    return addr_width + 8 + 4 + track_bits_c + 32;
  end function;

  function desc_pack(d: desc_t; addr_width: natural) return std_ulogic_vector is
    variable ret : std_ulogic_vector(desc_width(addr_width)-1 downto 0);
    variable flags : std_ulogic_vector(3 downto 0);
  begin
    flags := (others => '0');
    if d.burst then flags(0) := '1'; end if;
    if d.commit then flags(1) := '1'; end if;
    if d.epb then flags(2) := '1'; end if;
    if d.cut then flags(3) := '1'; end if;
    ret := std_ulogic_vector(d.addr(addr_width-1 downto 0))
           & std_ulogic_vector(d.len_m1)
           & flags
           & std_ulogic_vector(to_unsigned(d.track, track_bits_c))
           & std_ulogic_vector(d.ptr);
    return ret;
  end function;

  function desc_unpack(v: std_ulogic_vector; addr_width: natural) return desc_t is
    alias xv : std_ulogic_vector(desc_width(addr_width)-1 downto 0) is v;
    variable ret : desc_t;
    constant ptr_lsb : natural := 0;
    constant track_lsb : natural := ptr_lsb + 32;
    constant flags_lsb : natural := track_lsb + track_bits_c;
    constant len_lsb : natural := flags_lsb + 4;
    constant addr_lsb : natural := len_lsb + 8;
  begin
    ret.addr := resize(unsigned(xv(addr_lsb+addr_width-1 downto addr_lsb)), ret.addr'length);
    ret.len_m1 := unsigned(xv(len_lsb+7 downto len_lsb));
    ret.burst := xv(flags_lsb) = '1';
    ret.commit := xv(flags_lsb+1) = '1';
    ret.epb := xv(flags_lsb+2) = '1';
    ret.cut := xv(flags_lsb+3) = '1';
    ret.track := to_integer(unsigned(xv(track_lsb+track_bits_c-1 downto track_lsb)));
    ret.ptr := unsigned(xv(ptr_lsb+31 downto ptr_lsb));
    return ret;
  end function;

  function beat_width(bytes: natural) return natural is
  begin
    return bytes * 9;
  end function;

  function beat_pack(data: byte_string; strb: std_ulogic_vector) return std_ulogic_vector is
    alias xd : byte_string(0 to data'length-1) is data;
    alias xs : std_ulogic_vector(0 to strb'length-1) is strb;
    variable ret : std_ulogic_vector(beat_width(data'length)-1 downto 0);
  begin
    for i in xd'range
    loop
      ret(i*9+7 downto i*9) := xd(i);
      ret(i*9+8) := xs(i);
    end loop;
    return ret;
  end function;

  function beat_data(v: std_ulogic_vector; bytes: natural) return byte_string is
    alias xv : std_ulogic_vector(beat_width(bytes)-1 downto 0) is v;
    variable ret : byte_string(0 to bytes-1);
  begin
    for i in ret'range
    loop
      ret(i) := xv(i*9+7 downto i*9);
    end loop;
    return ret;
  end function;

  function beat_strb(v: std_ulogic_vector; bytes: natural) return std_ulogic_vector is
    alias xv : std_ulogic_vector(beat_width(bytes)-1 downto 0) is v;
    variable ret : std_ulogic_vector(0 to bytes-1);
  begin
    for i in ret'range
    loop
      ret(i) := xv(i*9+8);
    end loop;
    return ret;
  end function;

  function burst_beats_l2(cfg: nsl_amba.axi4_mm.config_t) return natural is
    variable ret : natural := 4;
  begin
    if cfg.len_width < ret then
      ret := cfg.len_width;
    end if;
    if 12 - cfg.data_bus_width_l2 < ret then
      ret := 12 - cfg.data_bus_width_l2;
    end if;
    return ret;
  end function;

end package body;
