library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_audio, nsl_logic, nsl_synthesis, nsl_fixed_point, work;
use nsl_logic.bool.all;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;
use nsl_audio.pcm_stream.all;

entity pcm_gain is
  generic(
    in_config_c : nsl_fixed_point.stream.q_stream_config_t;
    out_config_c : nsl_fixed_point.stream.q_stream_config_t;
    gain_format_c : nsl_fixed_point.fixed_point.q_config_t
    );
  port(
    reset_n_i : in std_ulogic;
    clock_i : in std_ulogic;

    in_i : in nsl_amba.axi4_stream.master_t;
    in_o : out nsl_amba.axi4_stream.slave_t;

    out_o : out nsl_amba.axi4_stream.master_t;
    out_i : in nsl_amba.axi4_stream.slave_t;

    gain_i : in nsl_fixed_point.fixed_point.q_t
    );
end entity;

architecture beh of pcm_gain is

  constant channels_c: natural := in_config_c.lanes;

  type state_t is (
    ST_TAKE,
    ST_SCALE,
    ST_PUT
    );

  type regs_t is
  record
    state: state_t;
    taken: q_vector(0 to channels_c-1);
    made: q_vector(0 to channels_c-1);
    channel: natural range 0 to channels_c-1;
    framing: std_ulogic_vector(in_config_c.user-1 downto 0);
    sideband: std_ulogic_vector(channels_c * in_config_c.lane_user - 1 downto 0);
    last: std_ulogic;
  end record;

  signal r, rin: regs_t;

begin

  shape: nsl_synthesis.assertion.synth_assert
    generic map(
      message_c => "An amplifier carries the channels and sideband it was "
      & "given",
      condition_c => is_pcm(in_config_c) and is_pcm(out_config_c)
      and in_config_c.lanes = out_config_c.lanes
      and in_config_c.lane_user = out_config_c.lane_user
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
      r.taken <= (others => zero(in_config_c.format));
      r.made <= (others => zero(out_config_c.format));
      r.channel <= 0;
      r.framing <= (others => '0');
      r.sideband <= (others => '0');
      r.last <= '0';
    end if;
  end process;

  transition: process(r, in_i, out_i, gain_i) is
  begin
    rin <= r;

    case r.state is
      when ST_TAKE =>
        if is_valid(in_config_c, in_i) then
          rin.taken <= samples(in_config_c, in_i);
          rin.framing <= user(in_config_c, in_i);
          rin.sideband <= lane_users(in_config_c, in_i);
          rin.last <= to_logic(is_last(in_config_c, in_i));
          rin.channel <= 0;
          rin.state <= ST_SCALE;
        end if;

      when ST_SCALE =>
        rin.made(r.channel) <= mul(out_config_c.format,
                                   in_config_c.format, r.taken(r.channel),
                                   gain_format_c, gain_i);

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

  moore: process(r) is
  begin
    in_o <= accept(in_config_c, r.state = ST_TAKE);
    out_o <= transfer(out_config_c, r.made,
                      user => r.framing,
                      lane_users => r.sideband,
                      valid => r.state = ST_PUT,
                      last => r.last = '1');
  end process;

end architecture;
