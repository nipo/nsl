library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_audio, nsl_synthesis, nsl_fixed_point;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;
use nsl_audio.pcm_stream.all;

entity pcm_octaver is
  generic(
    in_config_c : nsl_fixed_point.stream.q_stream_config_t;
    out_config_c : nsl_fixed_point.stream.q_stream_config_t
    );
  port(
    reset_n_i : in std_ulogic;
    clock_i : in std_ulogic;

    in_i : in nsl_amba.axi4_stream.master_t;
    in_o : out nsl_amba.axi4_stream.slave_t;

    out_o : out nsl_amba.axi4_stream.master_t;
    out_i : in nsl_amba.axi4_stream.slave_t
    );
end entity;

architecture beh of pcm_octaver is

  constant in_c : q_config_t := in_config_c.format;
  constant out_c : q_config_t := out_config_c.format;
  constant channels_c : natural := in_config_c.lanes;

  type phase_vector_t is array (natural range 0 to channels_c-1)
    of std_ulogic;

  type state_t is (
    ST_TAKE,
    ST_PROCESS,
    ST_PUT
    );

  type regs_t is
  record
    state : state_t;
    taken : nsl_amba.axi4_stream.master_t;
    made : q_vector(0 to channels_c-1);
    channel : natural range 0 to channels_c-1;
    phase : phase_vector_t;
    previous_negative : phase_vector_t;
  end record;

  signal r, rin : regs_t;

begin

  shape_check: nsl_synthesis.assertion.synth_assert
    generic map(
      message_c => "An octaver keeps the channels, AXI sidebands and packet "
      & "markers unchanged",
      condition_c => is_pcm(in_config_c) and is_pcm(out_config_c)
      and out_config_c.lanes = channels_c
      and out_config_c.lane_user = in_config_c.lane_user
      and out_config_c.stream.id_width = in_config_c.stream.id_width
      and out_config_c.stream.dest_width = in_config_c.stream.dest_width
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
      r.taken <= transfer_defaults(in_config_c);
      r.made <= (others => zero(out_c));
      r.channel <= 0;
      r.phase <= (others => '0');
      r.previous_negative <= (others => '0');
    end if;
  end process;

  transition: process(r, in_i, out_i) is
    variable value : q_t;
    variable negative : std_ulogic;
    variable phase : std_ulogic;
  begin
    rin <= r;

    value := sample(in_config_c, r.taken, r.channel);
    negative := sign(in_c, value);

    case r.state is
      when ST_TAKE =>
        if is_valid(in_config_c, in_i) then
          rin.taken <= in_i;
          rin.channel <= 0;

          rin.state <= ST_PROCESS;
        end if;

      when ST_PROCESS =>
        phase := r.phase(r.channel);
        if r.previous_negative(r.channel) = '1' and negative = '0' then
          phase := not phase;
        end if;

        if phase = '1' then
          rin.made(r.channel) <= neg(out_c, in_c, value);
        else
          rin.made(r.channel) <= resize(out_c, in_c, value);
        end if;

        -- One rising zero crossing advances the divide-by-two oscillator.
        rin.phase(r.channel) <= phase;
        rin.previous_negative(r.channel) <= negative;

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
                      id => id(in_config_c, r.taken),
                      user => user(in_config_c, r.taken),
                      lane_users => lane_users(in_config_c, r.taken),
                      dest => dest(in_config_c, r.taken),
                      valid => r.state = ST_PUT,
                      last => is_last(in_config_c, r.taken));
  end process;

end architecture;
