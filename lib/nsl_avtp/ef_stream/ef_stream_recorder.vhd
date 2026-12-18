library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_avtp, nsl_data, nsl_logic, nsl_pcapng, nsl_time;
use nsl_amba.axi4_stream.all;
use nsl_avtp.avtp.all;
use nsl_data.bytestream.all;
use nsl_logic.bool.all;
use nsl_pcapng.pcapng.all;
use nsl_time.timestamp.all;

entity ef_stream_recorder is
  generic(
    in_config_c : nsl_amba.axi4_stream.config_t;
    out_config_c : nsl_amba.axi4_stream.config_t;
    track_c : natural := 0
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;

    timestamp_i : in nsl_time.timestamp.timestamp_t;

    in_i : in nsl_amba.axi4_stream.master_t;
    in_o : out nsl_amba.axi4_stream.slave_t;

    out_o : out nsl_amba.axi4_stream.master_t;
    out_i : in nsl_amba.axi4_stream.slave_t;

    invalid_o : out std_ulogic
    );
end entity;

-- Frames are handled one at a time: header collection, check, then
-- the fragment prefix and the header from one shift register, then
-- payload forwarding, then draining of what follows the payload.
architecture beh of ef_stream_recorder is

  constant w_c : natural := in_config_c.data_width;
  constant header_beats_c : natural := avtp_ef_header_length_c / w_c;
  constant head_length_c : natural := pcapng_fragment_header_length_c + avtp_ef_header_length_c;
  constant head_beats_c : natural := head_length_c / w_c;
  constant head_pad_c : byte_string(0 to w_c-1) := (others => dontcare_byte_c);
  -- Largest payload of a record that still fits the fragment length
  constant max_length_c : natural := 2**16 - 1 - avtp_ef_header_length_c;

  type state_t is (
    ST_HEADER,
    ST_CHECK,
    ST_HEAD,
    ST_PAYLOAD,
    ST_DRAIN
    );

  type regs_t is
  record
    state: state_t;

    header: avtp_ef_header_bytes_t;
    header_left: natural range 0 to header_beats_c-1;
    -- Input frame ended with its header
    frame_ended: boolean;
    arrival: timestamp_t;

    head: byte_string(0 to head_length_c-1);
    head_left: natural range 0 to head_beats_c-1;
    remaining: unsigned(15 downto 0);

    invalid: boolean;
  end record;

  signal r, rin: regs_t;

  -- Byte count of a packed beat.
  function beat_bytes(cfg: config_t; m: master_t) return natural
  is
    variable ret: natural range 0 to cfg.data_width := cfg.data_width;
  begin
    if cfg.has_keep then
      ret := 0;
      for i in 0 to cfg.data_width-1
      loop
        if m.keep(i) = '1' then
          ret := i + 1;
        end if;
      end loop;
    end if;
    return ret;
  end function;

  function payload_keep(m: master_t; remaining: unsigned) return std_ulogic_vector
  is
    variable ret: std_ulogic_vector(0 to w_c-1);
  begin
    for i in ret'range
    loop
      if in_config_c.has_keep then
        ret(i) := m.keep(i);
      else
        ret(i) := '1';
      end if;
      if remaining <= i then
        ret(i) := '0';
      end if;
    end loop;
    return ret;
  end function;

begin

  assert w_c = out_config_c.data_width
    report "Input and output data widths must match"
    severity failure;
  assert w_c = 1 or w_c = 2 or w_c = 4
    report "Data width must divide 4"
    severity failure;
  assert track_c < 2**16
    report "Track number does not fit fragment prefix"
    severity failure;
  assert in_config_c.has_last and out_config_c.has_last
    and in_config_c.has_ready and out_config_c.has_ready
    report "last and ready are required"
    severity failure;
  assert w_c = 1 or (in_config_c.has_keep and out_config_c.has_keep)
    report "keep is required for multi-byte streams"
    severity failure;

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;

    if reset_n_i = '0' then
      r.state <= ST_HEADER;
      r.header_left <= header_beats_c-1;
      r.invalid <= false;
    end if;
  end process;

  transition: process(r, in_i, out_i, timestamp_i) is
    variable h: avtp_ef_header_t;
    variable frag: pcapng_fragment_header_t;
    variable n: natural range 0 to w_c;
  begin
    rin <= r;

    rin.invalid <= false;

    case r.state is
      when ST_HEADER =>
        if is_valid(in_config_c, in_i) then
          if r.header_left = header_beats_c-1 then
            rin.arrival <= timestamp_i;
          end if;
          rin.header <= r.header(w_c to avtp_ef_header_length_c-1) & bytes(in_config_c, in_i);
          if is_last(in_config_c, in_i) then
            if r.header_left = 0 and beat_bytes(in_config_c, in_i) = w_c then
              rin.frame_ended <= true;
              rin.state <= ST_CHECK;
            else
              rin.invalid <= true;
              rin.header_left <= header_beats_c-1;
            end if;
          elsif r.header_left = 0 then
            rin.frame_ended <= false;
            rin.state <= ST_CHECK;
          else
            rin.header_left <= r.header_left - 1;
          end if;
        end if;

      when ST_CHECK =>
        h := avtp_ef_header_from_bytes(r.header);
        frag := pcapng_fragment_header_null_c;
        frag.track := to_unsigned(track_c, frag.track'length);
        frag.first := true;
        frag.last := true;
        frag.timestamp := r.arrival;
        frag.length := resize(h.length, 16) + avtp_ef_header_length_c;
        rin.head <= to_bytes(frag) & r.header;
        rin.head_left <= head_beats_c-1;
        rin.remaining <= h.length;
        rin.header_left <= header_beats_c-1;

        if not is_valid(h)
          or h.length > max_length_c
          or (r.frame_ended and h.length /= 0) then
          rin.invalid <= true;
          if r.frame_ended then
            rin.state <= ST_HEADER;
          else
            rin.state <= ST_DRAIN;
          end if;
        else
          rin.state <= ST_HEAD;
        end if;

      when ST_HEAD =>
        if is_ready(out_config_c, out_i) then
          rin.head <= r.head(w_c to head_length_c-1) & head_pad_c;
          if r.head_left /= 0 then
            rin.head_left <= r.head_left - 1;
          elsif r.remaining /= 0 then
            rin.state <= ST_PAYLOAD;
          elsif r.frame_ended then
            rin.state <= ST_HEADER;
          else
            rin.state <= ST_DRAIN;
          end if;
        end if;

      when ST_PAYLOAD =>
        if is_valid(in_config_c, in_i) and is_ready(out_config_c, out_i) then
          n := beat_bytes(in_config_c, in_i);
          rin.remaining <= r.remaining - w_c;
          if r.remaining <= n then
            if is_last(in_config_c, in_i) then
              rin.state <= ST_HEADER;
            else
              rin.state <= ST_DRAIN;
            end if;
          elsif is_last(in_config_c, in_i) then
            -- Short frame: the fragment is cut short, its consumer
            -- discards it.
            rin.invalid <= true;
            rin.state <= ST_HEADER;
          end if;
        end if;

      when ST_DRAIN =>
        if is_valid(in_config_c, in_i) and is_last(in_config_c, in_i) then
          rin.state <= ST_HEADER;
        end if;
    end case;
  end process;

  moore: process(r) is
  begin
    invalid_o <= to_logic(r.invalid);
  end process;

  mealy: process(r, in_i, out_i) is
  begin
    in_o <= accept(in_config_c, false);
    out_o <= transfer_defaults(out_config_c);

    case r.state is
      when ST_CHECK =>
        null;

      when ST_HEADER | ST_DRAIN =>
        in_o <= accept(in_config_c, true);

      when ST_HEAD =>
        out_o <= transfer(out_config_c,
                          bytes => r.head(0 to w_c-1),
                          last => r.head_left = 0 and r.remaining = 0);

      when ST_PAYLOAD =>
        out_o <= transfer(out_config_c,
                          bytes => bytes(in_config_c, in_i),
                          keep => payload_keep(in_i, r.remaining),
                          valid => is_valid(in_config_c, in_i),
                          last => is_last(in_config_c, in_i) or r.remaining <= w_c);
        in_o <= accept(in_config_c, is_ready(out_config_c, out_i));
    end case;
  end process;

end architecture;
