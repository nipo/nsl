library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_audio, nsl_logic, nsl_synthesis, nsl_fixed_point, work;
use nsl_logic.bool.all;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;
use nsl_audio.pcm_stream.all;
use work.effect.all;

entity pcm_tone is
  generic(
    in_config_c : nsl_fixed_point.stream.q_stream_config_t;
    out_config_c : nsl_fixed_point.stream.q_stream_config_t;
    blend_format_c : nsl_fixed_point.fixed_point.q_config_t;
    rate_c : natural := 48000;
    lowpass_hz_c : real := 700.0;
    highpass_hz_c : real := 1500.0;
    guard_bits_c : natural := 8
    );
  port(
    reset_n_i : in std_ulogic;
    clock_i : in std_ulogic;

    in_i : in nsl_amba.axi4_stream.master_t;
    in_o : out nsl_amba.axi4_stream.slave_t;

    out_o : out nsl_amba.axi4_stream.master_t;
    out_i : in nsl_amba.axi4_stream.slave_t;

    blend_i : in nsl_fixed_point.fixed_point.q_t
    );
end entity;

architecture beh of pcm_tone is

  constant channels_c: natural := in_config_c.lanes;

  -- A sample, with room under it for the filter to keep what a sample
  -- cannot say, and one bit over it so a difference of two samples
  -- still fits.
  constant value_c: q_config_t := sq(in_config_c.format.msb + 1,
                                     in_config_c.format.lsb - guard_bits_c,
                                     Q_ROUND_TRUNCATE, Q_OVERFLOW_SATURATE);

  constant lowpass_a_c: real := one_pole_coefficient(lowpass_hz_c, real(rate_c));
  constant highpass_a_c: real := one_pole_coefficient(highpass_hz_c, real(rate_c));

  type state_t is (
    ST_TAKE,
    ST_ERROR,
    ST_PRODUCT,
    ST_UPDATE,
    ST_PATHS,
    ST_DIFFERENCE,
    ST_BLEND,
    ST_MIX,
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

    -- What the two filters have settled at, one pair per channel
    low: q_vector(0 to channels_c-1);
    high: q_vector(0 to channels_c-1);

    sample: q_t;
    low_error, high_error: q_t;
    low_step, high_step: q_t;
    lowpass, highpass: q_t;
    difference, blended: q_t;
  end record;

  signal r, rin: regs_t;

begin

  shape_check: nsl_synthesis.assertion.synth_assert
    generic map(
      message_c => "A tone control carries the channels and sideband it was "
      & "given, and needs enough guard bits for its lowest corner to move "
      & "the filter at all",
      condition_c => is_pcm(in_config_c) and is_pcm(out_config_c)
      and in_config_c.lanes = out_config_c.lanes
      and in_config_c.lane_user = out_config_c.lane_user
      and lowpass_a_c >= 2.0 ** (-guard_bits_c)
      and highpass_a_c >= 2.0 ** (-guard_bits_c)
      and lowpass_a_c < 1.0
      and highpass_a_c < 1.0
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
      r.low <= (others => zero(value_c));
      r.high <= (others => zero(value_c));
      r.sample <= zero(value_c);
      r.low_error <= zero(value_c);
      r.high_error <= zero(value_c);
      r.low_step <= zero(value_c);
      r.high_step <= zero(value_c);
      r.lowpass <= zero(value_c);
      r.highpass <= zero(value_c);
      r.difference <= zero(value_c);
      r.blended <= zero(value_c);
    end if;
  end process;

  transition: process(r, in_i, out_i, blend_i) is
    variable sample: q_t;
  begin
    rin <= r;

    sample := resize(value_c, in_config_c.format, r.taken(r.channel));

    case r.state is
      when ST_TAKE =>
        if is_valid(in_config_c, in_i) then
          rin.taken <= samples(in_config_c, in_i);
          rin.framing <= user(in_config_c, in_i);
          rin.sideband <= lane_users(in_config_c, in_i);
          rin.last <= to_logic(is_last(in_config_c, in_i));
          rin.channel <= 0;
          rin.state <= ST_ERROR;
        end if;

      when ST_ERROR =>
        rin.sample <= sample;
        rin.low_error <= sub(value_c, sample, r.low(r.channel));
        rin.high_error <= sub(value_c, sample, r.high(r.channel));
        rin.state <= ST_PRODUCT;

      when ST_PRODUCT =>
        rin.low_step <= mul(value_c, value_c, r.low_error, lowpass_a_c);
        rin.high_step <= mul(value_c, value_c, r.high_error, highpass_a_c);
        rin.state <= ST_UPDATE;

      when ST_UPDATE =>
        rin.low(r.channel) <= add(value_c, r.low(r.channel), r.low_step);
        rin.high(r.channel) <= add(value_c, r.high(r.channel), r.high_step);
        rin.state <= ST_PATHS;

      when ST_PATHS =>
        rin.lowpass <= r.low(r.channel);
        rin.highpass <= sub(value_c, r.sample, r.high(r.channel));
        rin.state <= ST_DIFFERENCE;

      when ST_DIFFERENCE =>
        rin.difference <= sub(value_c, r.highpass, r.lowpass);
        rin.state <= ST_BLEND;

      when ST_BLEND =>
        rin.blended <= mul(value_c, value_c, r.difference, blend_format_c, blend_i);
        rin.state <= ST_MIX;

      when ST_MIX =>
        rin.made(r.channel) <= add(out_config_c.format, value_c, r.lowpass,
                                   value_c, r.blended);

        if r.channel = channels_c-1 then
          rin.state <= ST_PUT;
        else
          rin.channel <= r.channel + 1;
          rin.state <= ST_ERROR;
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
