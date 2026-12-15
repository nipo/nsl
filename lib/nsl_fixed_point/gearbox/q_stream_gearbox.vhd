library ieee;
use ieee.std_logic_1164.all;

library nsl_fixed_point;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;

entity q_stream_gearbox is
  generic(
    in_c : nsl_fixed_point.stream.q_stream_config_t;
    out_c : nsl_fixed_point.stream.q_stream_config_t
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;

    in_i : in nsl_fixed_point.stream.master_t;
    in_o : out nsl_fixed_point.stream.slave_t;

    out_o : out nsl_fixed_point.stream.master_t;
    out_i : in nsl_fixed_point.stream.slave_t := nsl_fixed_point.stream.accept(out_c, true)
    );
end entity;

architecture beh of q_stream_gearbox is

  constant gather_c : boolean := out_c.samples_per_beat >= in_c.samples_per_beat;

  function pick(gathered, split : natural) return natural is
  begin
    if gather_c then
      return gathered;
    end if;
    return split;
  end function;

  constant k_c : positive := pick(out_c.samples_per_beat / in_c.samples_per_beat,
                                  in_c.samples_per_beat / out_c.samples_per_beat);
  -- Lanes of a beat on the narrow side, and of the buffer
  constant piece_c : positive := pick(in_c.lanes, out_c.lanes);
  constant lanes_c : positive := piece_c * k_c;
  constant w_c : natural := in_c.lane_user;

  type regs_t is
  record
    buffer_v : q_vector(0 to lanes_c - 1);
    lane_users : std_ulogic_vector(lanes_c * w_c - 1 downto 0);
    -- Gathering: input beats in buffer, splitting: output beats sent
    count : natural range 0 to k_c - 1;
    valid : boolean;
    last : boolean;
  end record;

  signal r, rin : regs_t;

  function in_ready(r : regs_t; out_ready : boolean) return boolean is
  begin
    if gather_c then
      return not r.valid or out_ready;
    end if;
    return not r.valid or (out_ready and r.count = k_c - 1);
  end function;

begin

  assert in_c.samples_per_beat * k_c = out_c.samples_per_beat
    or out_c.samples_per_beat * k_c = in_c.samples_per_beat
    report "q_stream_gearbox: samples per beat must have an integer ratio"
    severity failure;
  assert same_format(in_c.format, out_c.format)
    and in_c.channels = out_c.channels and in_c.is_complex = out_c.is_complex
    and in_c.lane_user = out_c.lane_user
    report "q_stream_gearbox: streams must have the same format, channels, complexity and lane sideband"
    severity failure;
  assert in_c.stream.has_ready or not out_c.stream.has_ready
    report "q_stream_gearbox: an input stream without ready needs an output stream without ready"
    severity failure;
  assert in_c.user = 0 and out_c.user = 0
    and in_c.stream.id_width = 0 and out_c.stream.id_width = 0
    and in_c.stream.dest_width = 0 and out_c.stream.dest_width = 0
    report "q_stream_gearbox: beat sideband, TID and TDEST are not supported"
    severity failure;

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
      assert in_c.stream.has_ready or reset_n_i = '0' or not is_valid(in_c, in_i)
        or in_ready(r, is_ready(out_c, out_i))
        report "q_stream_gearbox: input beat comes before the previous one is split"
        severity failure;
      assert not gather_c or reset_n_i = '0' or r.count = k_c - 1
        or not is_taken(in_c, in_i, accept(in_c, in_ready(r, is_ready(out_c, out_i))))
        or not in_c.stream.has_last or not is_last(in_c, in_i)
        report "q_stream_gearbox: TLAST within a group of input beats"
        severity failure;
    end if;
    if reset_n_i = '0' then
      r.count <= 0;
      r.valid <= false;
      r.last <= false;
    end if;
  end process;

  transition: process(r, in_i, out_i) is
    variable out_ready : boolean;
  begin
    rin <= r;

    out_ready := is_ready(out_c, out_i);

    if gather_c then
      if r.valid and out_ready then
        rin.valid <= false;
      end if;

      if is_valid(in_c, in_i) and in_ready(r, out_ready) then
        rin.buffer_v(r.count * piece_c to (r.count + 1) * piece_c - 1) <= samples(in_c, in_i);
        rin.lane_users((r.count + 1) * piece_c * w_c - 1 downto r.count * piece_c * w_c)
          <= lane_users(in_c, in_i);
        if r.count = k_c - 1 then
          rin.count <= 0;
          rin.valid <= true;
          rin.last <= is_last(in_c, in_i);
        else
          rin.count <= r.count + 1;
        end if;
      end if;
    else
      if r.valid and out_ready then
        if r.count = k_c - 1 then
          rin.valid <= false;
          rin.count <= 0;
        else
          rin.count <= r.count + 1;
        end if;
      end if;

      if is_valid(in_c, in_i) and in_ready(r, out_ready) then
        rin.buffer_v <= samples(in_c, in_i);
        rin.lane_users <= lane_users(in_c, in_i);
        rin.last <= is_last(in_c, in_i);
        rin.valid <= true;
        rin.count <= 0;
      end if;
    end if;
  end process;

  outputs: process(r, out_i) is
  begin
    in_o <= accept(in_c, in_ready(r, is_ready(out_c, out_i)));
    if gather_c then
      out_o <= transfer(out_c, r.buffer_v,
                        lane_users => r.lane_users,
                        valid => r.valid, last => r.last);
    else
      out_o <= transfer(out_c, r.buffer_v(r.count * piece_c to (r.count + 1) * piece_c - 1),
                        lane_users => r.lane_users((r.count + 1) * piece_c * w_c - 1
                                                   downto r.count * piece_c * w_c),
                        valid => r.valid, last => r.last and r.count = k_c - 1);
    end if;
  end process;

end architecture;
