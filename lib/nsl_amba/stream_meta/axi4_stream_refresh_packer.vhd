library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_data, nsl_logic;
use nsl_amba.axi4_stream.all;
use nsl_data.bytestream.all;
use nsl_data.endian.all;
use nsl_logic.bool.all;

entity axi4_stream_refresh_packer is
  generic(
    in_config_c : config_t;
    out_config_c : config_t;
    refresh_every_frame_c : boolean := false
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;

    in_i : in master_t;
    in_o : out slave_t;

    out_o : out master_t;
    out_i : in slave_t
    );

begin

  assert out_config_c.data_width = 1
    report "Output must be one byte wide"
    severity failure;

  assert out_config_c.user_width = 1
    report "Output must have one user bit"
    severity failure;

  assert out_config_c.has_last = in_config_c.has_last
    report "Output has last exactly when input has"
    severity failure;

  assert in_config_c.has_ready and out_config_c.has_ready
    report "Both sides must have ready"
    severity failure;

  assert in_config_c.has_last or not refresh_every_frame_c
    report "Refreshing every frame needs frames"
    severity failure;

end entity;

architecture beh of axi4_stream_refresh_packer is

  constant meta_elements_c : string := "ious";
  constant meta_bits_c : natural := vector_length(in_config_c, meta_elements_c);
  constant meta_bytes_c : natural := (meta_bits_c + 7) / 8;
  constant width_c : positive := in_config_c.data_width;

  subtype meta_t is std_ulogic_vector(meta_bytes_c * 8 - 1 downto 0);
  -- Never empty, so that the refresh path elaborates without metadata.
  constant refresh_bytes_c : positive := if_else(meta_bytes_c = 0, 1, meta_bytes_c);

  type state_t is (
    ST_RESET,
    ST_IDLE,
    ST_META,
    ST_DATA
    );

  type regs_t is
  record
    state: state_t;

    -- Metadata of the last refresh sent, valid once one was.
    sent: meta_t;
    sent_valid: boolean;
    -- Next beat starts a frame.
    first: boolean;

    refresh: byte_string(0 to refresh_bytes_c - 1);
    refresh_index: natural range 0 to refresh_bytes_c - 1;

    -- Kept bytes of the beat being emitted, compacted.
    data: byte_string(0 to width_c - 1);
    data_count: natural range 0 to width_c;
    data_index: natural range 0 to width_c - 1;
    last: boolean;
  end record;

  signal r, rin: regs_t;

  function meta_of(beat: master_t) return meta_t
  is
    variable ret : meta_t := (others => '0');
  begin
    if meta_bits_c /= 0 then
      ret(meta_bits_c - 1 downto 0) := vector_pack(in_config_c, meta_elements_c, beat);
    end if;
    return ret;
  end function;

  -- Loads a beat from the input: compacts its kept bytes, and stages a
  -- refresh when its metadata needs one. A beat without kept bytes carries
  -- nothing, and is dropped.
  procedure load(variable v: inout regs_t; beat: master_t)
  is
    constant meta : meta_t := meta_of(beat);
    constant kept : std_ulogic_vector := keep(in_config_c, beat);
    variable count : natural range 0 to width_c := 0;
  begin
    for i in 0 to width_c - 1
    loop
      if kept(i) = '1' then
        v.data(count) := beat.data(i);
        count := count + 1;
      end if;
    end loop;

    assert count /= 0 or not is_last(in_config_c, beat)
      report "A frame must end on a beat with a kept byte"
      severity failure;

    v.data_count := count;
    v.data_index := 0;
    v.last := is_last(in_config_c, beat, default => false);

    if count = 0 then
      v.state := ST_IDLE;
      return;
    end if;

    if meta_bytes_c /= 0
      and (not v.sent_valid or v.sent /= meta
           or (refresh_every_frame_c and v.first)) then
      v.refresh(0 to meta_bytes_c - 1) := to_be(unsigned(meta));
      v.refresh_index := 0;
      v.sent := meta;
      v.sent_valid := true;
      v.state := ST_META;
    else
      v.state := ST_DATA;
    end if;

    v.first := v.last;
  end procedure;

begin

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;

    if reset_n_i = '0' then
      r.state <= ST_RESET;
    end if;
  end process;

  transition: process(r, in_i, out_i) is
    variable v : regs_t;
  begin
    v := r;

    case r.state is
      when ST_RESET =>
        v.sent_valid := false;
        v.first := true;
        v.state := ST_IDLE;

      when ST_IDLE =>
        if is_valid(in_config_c, in_i) then
          load(v, in_i);
        end if;

      when ST_META =>
        if is_ready(out_config_c, out_i) then
          if r.refresh_index = meta_bytes_c - 1 then
            v.state := ST_DATA;
          else
            v.refresh_index := r.refresh_index + 1;
          end if;
        end if;

      when ST_DATA =>
        if is_ready(out_config_c, out_i) then
          if r.data_index = r.data_count - 1 then
            v.state := ST_IDLE;
            if is_valid(in_config_c, in_i) then
              load(v, in_i);
            end if;
          else
            v.data_index := r.data_index + 1;
          end if;
        end if;
    end case;

    rin <= v;
  end process;

  mealy: process(r, out_i) is
  begin
    in_o <= accept(in_config_c, false);
    out_o <= transfer_defaults(out_config_c);

    case r.state is
      when ST_RESET | ST_META =>
        null;

      when ST_IDLE =>
        in_o <= accept(in_config_c, true);

      when ST_DATA =>
        in_o <= accept(in_config_c,
                       is_ready(out_config_c, out_i)
                       and r.data_index = r.data_count - 1);
    end case;

    case r.state is
      when ST_META =>
        out_o <= transfer(out_config_c,
                          bytes => byte_string'(0 => r.refresh(r.refresh_index)),
                          user => std_ulogic_vector'(0 => to_logic(r.refresh_index = 0)),
                          last => false);

      when ST_DATA =>
        out_o <= transfer(out_config_c,
                          bytes => byte_string'(0 => r.data(r.data_index)),
                          user => "0",
                          last => r.last and r.data_index = r.data_count - 1);

      when others =>
        null;
    end case;
  end process;

end architecture;
