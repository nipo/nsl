library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_audio, nsl_synthesis, nsl_fixed_point;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;
use nsl_audio.pcm_stream.all;

entity pcm_mixer is
  generic(
    in_a_config_c : nsl_fixed_point.stream.q_stream_config_t;
    in_b_config_c : nsl_fixed_point.stream.q_stream_config_t;
    out_config_c : nsl_fixed_point.stream.q_stream_config_t;
    gain_format_c : nsl_fixed_point.fixed_point.q_config_t
    );
  port(
    reset_n_i : in std_ulogic;
    clock_i : in std_ulogic;

    in_a_i : in nsl_amba.axi4_stream.master_t;
    in_a_o : out nsl_amba.axi4_stream.slave_t;

    in_b_i : in nsl_amba.axi4_stream.master_t;
    in_b_o : out nsl_amba.axi4_stream.slave_t;

    out_o : out nsl_amba.axi4_stream.master_t;
    out_i : in nsl_amba.axi4_stream.slave_t;

    gain_a_i : in nsl_fixed_point.fixed_point.q_t;
    gain_b_i : in nsl_fixed_point.fixed_point.q_t
    );
end entity;

architecture beh of pcm_mixer is

  constant channels_c : natural := in_a_config_c.lanes;

  constant scaled_a_c : q_config_t := mul_config(in_a_config_c.format, gain_format_c);
  constant scaled_b_c : q_config_t := mul_config(in_b_config_c.format, gain_format_c);

  type state_t is (ST_TAKE, ST_MIX, ST_PUT);

  type regs_t is
  record
    state : state_t;
    taken_a : nsl_amba.axi4_stream.master_t;
    taken_b : nsl_amba.axi4_stream.master_t;
    made : q_vector(0 to channels_c-1);
    channel : natural range 0 to channels_c-1;
  end record;

  signal r, rin : regs_t;

begin

  shape_check: nsl_synthesis.assertion.synth_assert
    generic map(
      message_c => "A mixer takes two PCM streams of the same channels and "
      & "gives one of the same channels and sideband as input A",
      condition_c => is_pcm(in_a_config_c) and is_pcm(in_b_config_c)
      and is_pcm(out_config_c)
      and in_b_config_c.lanes = channels_c
      and out_config_c.lanes = channels_c
      and out_config_c.lane_user = in_a_config_c.lane_user
      and out_config_c.stream.id_width = in_a_config_c.stream.id_width
      and out_config_c.stream.dest_width = in_a_config_c.stream.dest_width
      )
    port map(
      unused_i => '0'
      );

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;

    if reset_n_i = '0' then
      r.state <= ST_TAKE;
      r.taken_a <= transfer_defaults(in_a_config_c);
      r.taken_b <= transfer_defaults(in_b_config_c);
      r.made <= (others => zero(out_config_c.format));
      r.channel <= 0;
    end if;
  end process;

  transition: process(r, in_a_i, in_b_i, out_i, gain_a_i, gain_b_i) is
    variable scaled_a, scaled_b : q_t;
  begin
    rin <= r;

    scaled_a := mul(scaled_a_c, in_a_config_c.format,
                    sample(in_a_config_c, r.taken_a, r.channel),
                    gain_format_c, gain_a_i);
    scaled_b := mul(scaled_b_c, in_b_config_c.format,
                    sample(in_b_config_c, r.taken_b, r.channel),
                    gain_format_c, gain_b_i);

    case r.state is
      when ST_TAKE =>
        if is_valid(in_a_config_c, in_a_i)
          and is_valid(in_b_config_c, in_b_i) then
          rin.taken_a <= in_a_i;
          rin.taken_b <= in_b_i;
          rin.channel <= 0;
          rin.state <= ST_MIX;
        end if;

      when ST_MIX =>
        rin.made(r.channel) <= add(out_config_c.format,
                                   scaled_a_c, scaled_a, scaled_b_c, scaled_b);

        if r.channel = channels_c-1 then
          rin.state <= ST_PUT;
        else
          rin.channel <= r.channel + 1;
        end if;

      when ST_PUT =>
        if is_ready(out_config_c, out_i) then
          rin.state <= ST_TAKE;
        end if;
    end case;
  end process;

  in_a_o <= accept(in_a_config_c,
                   r.state = ST_TAKE and is_valid(in_b_config_c, in_b_i));
  in_b_o <= accept(in_b_config_c,
                   r.state = ST_TAKE and is_valid(in_a_config_c, in_a_i));

  moore: process(r) is
  begin
    out_o <= transfer(
      cfg => out_config_c,
      samples => r.made,
      id => id(in_a_config_c, r.taken_a),
      user => user(in_a_config_c, r.taken_a),
      lane_users => lane_users(in_a_config_c, r.taken_a),
      dest => dest(in_a_config_c, r.taken_a),
      valid => r.state = ST_PUT,
      last => is_last(in_a_config_c, r.taken_a));
  end process;

end architecture;
