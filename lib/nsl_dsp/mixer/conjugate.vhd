library ieee;
use ieee.std_logic_1164.all;

library nsl_fixed_point;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;

entity conjugate is
  generic(
    in_c : nsl_fixed_point.stream.q_stream_config_t;
    out_c : nsl_fixed_point.stream.q_stream_config_t
    );
  port(
    clock_i: in std_ulogic;
    reset_n_i : in std_ulogic;

    in_i : in nsl_fixed_point.stream.master_t;
    out_o : out nsl_fixed_point.stream.master_t
    );
end entity;

architecture beh of conjugate is

  constant x_c : q_config_t := in_c.format;
  constant y_c : q_config_t := out_c.format;

  type regs_t is
  record
    valid : boolean;
    y : q_vector(0 to out_c.lanes - 1);
  end record;

  signal r, rin : regs_t;

begin

  assert in_c.is_complex and out_c.is_complex
    report "conjugate: streams must carry complex samples"
    severity failure;
  assert out_c.channels = in_c.channels and out_c.samples_per_beat = in_c.samples_per_beat
    report "conjugate: streams must have the same channels and samples per beat"
    severity failure;
  assert not in_c.stream.has_ready and not out_c.stream.has_ready
    report "conjugate: streams must not have ready"
    severity failure;
  assert in_c.user = 0 and in_c.lane_user = 0 and out_c.user = 0 and out_c.lane_user = 0
    report "conjugate: streams must not carry sideband"
    severity failure;

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;
    if reset_n_i = '0' then
      r.valid <= false;
    end if;
  end process;

  transition: process(r, in_i) is
    variable x : q_vector(0 to in_c.lanes - 1);
  begin
    rin <= r;

    rin.valid <= is_valid(in_c, in_i);
    if is_valid(in_c, in_i) then
      x := samples(in_c, in_i);
      for s in 0 to in_c.samples_per_beat - 1
      loop
        for ch in 0 to in_c.channels - 1
        loop
          rin.y(lane_index(out_c, ch, s, false))
            <= resize(y_c, x_c, x(lane_index(in_c, ch, s, false)));
          rin.y(lane_index(out_c, ch, s, true))
            <= neg(y_c, x_c, x(lane_index(in_c, ch, s, true)));
        end loop;
      end loop;
    end if;
  end process;

  out_o <= transfer(out_c, r.y, valid => r.valid);

end architecture;
