library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_fixed_point;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;

entity quarter_rate_mixer is
  generic(
    in_c : nsl_fixed_point.stream.q_stream_config_t;
    out_c : nsl_fixed_point.stream.q_stream_config_t;
    up_c : boolean
    );
  port(
    clock_i: in std_ulogic;
    reset_n_i : in std_ulogic;

    in_i : in nsl_fixed_point.stream.master_t;
    out_o : out nsl_fixed_point.stream.master_t
    );
end entity;

architecture beh of quarter_rate_mixer is

  constant x_c : q_config_t := in_c.format;
  constant y_c : q_config_t := out_c.format;

  type regs_t is
  record
    -- Index of the next sample, modulo 4
    phase : unsigned(1 downto 0);
    valid : boolean;
    y : q_vector(0 to out_c.lanes - 1);
  end record;

  signal r, rin : regs_t;

begin

  assert out_c.is_complex
    report "quarter_rate_mixer: output must carry complex samples"
    severity failure;
  assert out_c.channels = in_c.channels and out_c.samples_per_beat = in_c.samples_per_beat
    report "quarter_rate_mixer: streams must have the same channels and samples per beat"
    severity failure;
  assert not in_c.stream.has_ready and not out_c.stream.has_ready
    report "quarter_rate_mixer: streams must not have ready"
    severity failure;
  assert in_c.user = 0 and in_c.lane_user = 0 and out_c.user = 0 and out_c.lane_user = 0
    report "quarter_rate_mixer: streams must not carry sideband"
    severity failure;

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;
    if reset_n_i = '0' then
      r.phase <= "00";
      r.valid <= false;
    end if;
  end process;

  transition: process(r, in_i) is
    variable x : q_vector(0 to in_c.lanes - 1);
    variable re, im : q_t;
    variable rot : unsigned(1 downto 0);

    -- Input value v, negated or not, in out_c's format
    function term(v : q_t; negated : boolean) return q_t is
    begin
      if negated then
        return neg(y_c, x_c, v);
      end if;
      return resize(y_c, x_c, v);
    end function;

  begin
    rin <= r;

    rin.valid <= is_valid(in_c, in_i);
    if is_valid(in_c, in_i) then
      x := samples(in_c, in_i);
      rin.phase <= r.phase + in_c.samples_per_beat mod 4;

      for s in 0 to in_c.samples_per_beat - 1
      loop
        rot := r.phase + s mod 4;
        if not up_c then
          rot := 0 - rot;
        end if;

        for ch in 0 to in_c.channels - 1
        loop
          re := x(lane_index(in_c, ch, s));
          if in_c.is_complex then
            im := x(lane_index(in_c, ch, s, true));
          else
            im := zero(x_c);
          end if;

          -- (re + j im) * j ** rot
          case to_integer(rot) is
            when 0 =>
              rin.y(lane_index(out_c, ch, s, false)) <= term(re, false);
              rin.y(lane_index(out_c, ch, s, true)) <= term(im, false);
            when 1 =>
              rin.y(lane_index(out_c, ch, s, false)) <= term(im, true);
              rin.y(lane_index(out_c, ch, s, true)) <= term(re, false);
            when 2 =>
              rin.y(lane_index(out_c, ch, s, false)) <= term(re, true);
              rin.y(lane_index(out_c, ch, s, true)) <= term(im, true);
            when others =>
              rin.y(lane_index(out_c, ch, s, false)) <= term(im, false);
              rin.y(lane_index(out_c, ch, s, true)) <= term(re, true);
          end case;
        end loop;
      end loop;
    end if;
  end process;

  out_o <= transfer(out_c, r.y, valid => r.valid);

end architecture;
