library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_data, nsl_logic;
use nsl_amba.axi4_stream.all;
use nsl_data.bytestream.all;
use nsl_data.endian.all;
use nsl_logic.bool.all;

entity axi4_stream_refresh_unpacker is
  generic(
    in_config_c : config_t;
    out_config_c : config_t
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;

    in_i : in master_t;
    in_o : out slave_t;

    out_o : out master_t;
    out_i : in slave_t;

    -- Pulses when a refresh cuts a partial beat, which is dropped, or when a
    -- frame ends inside a refresh, which is ignored.
    error_o : out std_ulogic
    );

begin

  assert in_config_c.data_width = 1
    report "Input must be one byte wide"
    severity failure;

  assert in_config_c.user_width = 1
    report "Input must have one user bit"
    severity failure;

  assert in_config_c.has_ready and out_config_c.has_ready
    report "Both sides must have ready"
    severity failure;

end entity;

architecture beh of axi4_stream_refresh_unpacker is

  constant meta_elements_c : string := "ious";
  constant meta_bits_c : natural := vector_length(out_config_c, meta_elements_c);
  constant meta_bytes_c : natural := (meta_bits_c + 7) / 8;
  constant width_c : positive := out_config_c.data_width;
  -- The input's frames are the output's only when both have them; without
  -- last on the output, input frame boundaries carry no meaning.
  constant framed_c : boolean := in_config_c.has_last and out_config_c.has_last;

  subtype meta_t is std_ulogic_vector(meta_bytes_c * 8 - 1 downto 0);
  -- Never empty, so that the refresh path elaborates without metadata.
  constant refresh_bytes_c : positive := if_else(meta_bytes_c = 0, 1, meta_bytes_c);
  subtype refresh_t is std_ulogic_vector(refresh_bytes_c * 8 - 1 downto 0);

  type regs_t is
  record
    meta: meta_t;
    -- Refresh being received, and how many of its bytes are still due.
    refresh: refresh_t;
    refresh_left: natural range 0 to meta_bytes_c;

    data: byte_string(0 to width_c - 1);
    count: natural range 0 to width_c;

    beat: master_t;
    beat_valid: boolean;

    error: boolean;
  end record;

  signal r, rin: regs_t;

  function beat_of(meta: meta_t;
                   data: byte_string;
                   count: positive;
                   last: boolean) return master_t
  is
    variable ret : master_t := transfer_defaults(out_config_c);
  begin
    if meta_bits_c /= 0 then
      ret := vector_unpack(out_config_c, meta_elements_c,
                           meta(meta_bits_c - 1 downto 0));
    end if;
    ret.data(0 to width_c - 1) := data;
    if out_config_c.has_keep then
      ret.keep(0 to width_c - 1) := (others => '0');
      ret.keep(0 to count - 1) := (others => '1');
    end if;
    ret.valid := '1';
    ret.last := to_logic(last);
    return ret;
  end function;

begin

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;

    if reset_n_i = '0' then
      r.meta <= (others => '0');
      r.refresh_left <= 0;
      r.count <= 0;
      r.beat_valid <= false;
      r.error <= false;
    end if;
  end process;

  transition: process(r, in_i, out_i) is
    variable v : regs_t;
    variable b : byte;
    variable last : boolean;
  begin
    v := r;
    v.error := false;

    if r.beat_valid and is_ready(out_config_c, out_i) then
      v.beat_valid := false;
    end if;

    if not v.beat_valid and is_valid(in_config_c, in_i) then
      b := in_i.data(0);
      last := framed_c and is_last(in_config_c, in_i);

      if meta_bytes_c /= 0 and in_i.user(0) = '1' then
        if r.count /= 0 or r.refresh_left /= 0 then
          v.error := true;
        end if;
        v.count := 0;
        v.refresh := r.refresh(r.refresh'left - 8 downto 0) & b;
        v.refresh_left := meta_bytes_c - 1;
        if last then
          v.error := true;
          v.refresh_left := 0;
        elsif meta_bytes_c = 1 then
          v.meta := v.refresh(meta_t'range);
        end if;

      elsif r.refresh_left /= 0 then
        v.refresh := r.refresh(r.refresh'left - 8 downto 0) & b;
        v.refresh_left := r.refresh_left - 1;
        if last then
          v.error := true;
          v.refresh_left := 0;
        elsif r.refresh_left = 1 then
          v.meta := v.refresh(meta_t'range);
        end if;

      else
        v.data(r.count) := b;
        if r.count = width_c - 1 or last then
          v.beat := beat_of(r.meta, v.data, r.count + 1, last);
          v.beat_valid := true;
          v.count := 0;
        else
          v.count := r.count + 1;
        end if;
      end if;
    end if;

    rin <= v;
  end process;

  in_o <= accept(in_config_c, not r.beat_valid or is_ready(out_config_c, out_i));
  out_o <= r.beat when r.beat_valid else transfer_defaults(out_config_c);
  error_o <= to_logic(r.error);

end architecture;
