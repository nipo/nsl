library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_audio, nsl_synthesis, nsl_fixed_point;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;
use nsl_audio.pcm_stream.all;

entity pcm_iir_cascade is
  generic(
    in_config_c: nsl_fixed_point.stream.q_stream_config_t;
    out_config_c: nsl_fixed_point.stream.q_stream_config_t;
    stage_count_c: natural range 1 to work.iir.max_stage_count_c;
    coefficient_format_c: nsl_fixed_point.fixed_point.q_config_t;
    state_format_c: nsl_fixed_point.fixed_point.q_config_t
    );
  port(
    reset_n_i: in std_ulogic;
    clock_i: in std_ulogic;

    in_i: in nsl_amba.axi4_stream.master_t;
    in_o: out nsl_amba.axi4_stream.slave_t;

    out_o: out nsl_amba.axi4_stream.master_t;
    out_i: in nsl_amba.axi4_stream.slave_t;

    coefficients_i: in std_ulogic_vector(
      stage_count_c * work.iir.biquad_coefficient_count_c
      * nsl_fixed_point.fixed_point.width(coefficient_format_c) - 1 downto 0);
    flush_i: in std_ulogic := '0'
    );
end entity;

architecture rtl of pcm_iir_cascade is

  constant in_c: q_config_t := in_config_c.format;
  constant out_c: q_config_t := out_config_c.format;
  constant coef_c: q_config_t := coefficient_format_c;
  constant state_c: q_config_t := state_format_c;
  constant coefficient_width_c: natural := width(coef_c);
  constant channel_count_c: natural := in_config_c.lanes;
  constant state_count_c: natural := channel_count_c * stage_count_c;

  type coefficients_t is
  record
    b0: q_t;
    b1: q_t;
    b2: q_t;
    a1: q_t;
    a2: q_t;
  end record;

  type state_t is (ST_TAKE, ST_LATCH, ST_B0, ST_B1, ST_B2, ST_A1,
                   ST_A2, ST_STORE, ST_PUT);

  type regs_t is
  record
    state: state_t;
    taken: nsl_amba.axi4_stream.master_t;
    made: q_vector(0 to channel_count_c-1);
    channel: natural range 0 to channel_count_c-1;
    stage: natural range 0 to stage_count_c-1;
    section_input: q_t;
    accumulator: q_t;
    coefficients: coefficients_t;
    x1: q_vector(0 to state_count_c-1);
    x2: q_vector(0 to state_count_c-1);
    y1: q_vector(0 to state_count_c-1);
    y2: q_vector(0 to state_count_c-1);
  end record;

  signal r, rin: regs_t;

  function coefficient_at(coefficients: std_ulogic_vector;
                          stage: natural;
                          number: natural) return q_t
  is
    constant low_c: natural
      := (stage * work.iir.biquad_coefficient_count_c + number)
      * coefficient_width_c;
  begin
    return from_suv(coef_c, coefficients(low_c + coefficient_width_c - 1
                                         downto low_c));
  end function;

  function state_index(channel: natural; stage: natural) return natural
  is
  begin
    return channel * stage_count_c + stage;
  end function;

  -- Product of a state value and a coefficient, in state format
  function product(value, coefficient: q_t) return q_t
  is
  begin
    return mul(state_c, state_c, value, coef_c, coefficient);
  end function;

begin

  parameter_check: nsl_synthesis.assertion.synth_assert
    generic map(
      message_c => "An IIR cascade keeps the channels, AXI sidebands and "
      & "packet markers unchanged",
      condition_c => is_pcm(in_config_c) and is_pcm(out_config_c)
      and out_config_c.lanes = channel_count_c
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
      r.stage <= 0;
      r.section_input <= zero(state_c);
      r.accumulator <= zero(state_c);
      r.coefficients <= (others => zero(coef_c));
      r.x1 <= (others => zero(state_c));
      r.x2 <= (others => zero(state_c));
      r.y1 <= (others => zero(state_c));
      r.y2 <= (others => zero(state_c));
    end if;
  end process;

  transition: process(r, in_i, out_i, coefficients_i, flush_i) is
    variable history_index_v: natural range 0 to state_count_c-1;
    variable section_output_v: q_t;
  begin
    rin <= r;

    history_index_v := state_index(r.channel, r.stage);
    section_output_v := resize(out_c, state_c, r.accumulator);

    if flush_i = '1' then
      rin.state <= ST_TAKE;
      rin.taken <= transfer_defaults(in_config_c);
      rin.made <= (others => zero(out_c));
      rin.channel <= 0;
      rin.stage <= 0;
      rin.section_input <= zero(state_c);
      rin.accumulator <= zero(state_c);
      rin.x1 <= (others => zero(state_c));
      rin.x2 <= (others => zero(state_c));
      rin.y1 <= (others => zero(state_c));
      rin.y2 <= (others => zero(state_c));
    else
      case r.state is
        when ST_TAKE =>
          if is_valid(in_config_c, in_i) then
            rin.taken <= in_i;
            rin.channel <= 0;
            rin.stage <= 0;
            rin.section_input <= resize(state_c, in_c,
                                        sample(in_config_c, in_i, 0));
            rin.state <= ST_LATCH;
          end if;

        when ST_LATCH =>
          rin.coefficients.b0 <= coefficient_at(
             coefficients_i, r.stage, work.iir.coefficient_b0_c);
          rin.coefficients.b1 <= coefficient_at(
             coefficients_i, r.stage, work.iir.coefficient_b1_c);
          rin.coefficients.b2 <= coefficient_at(
             coefficients_i, r.stage, work.iir.coefficient_b2_c);
          rin.coefficients.a1 <= coefficient_at(
             coefficients_i, r.stage, work.iir.coefficient_a1_c);
          rin.coefficients.a2 <= coefficient_at(
             coefficients_i, r.stage, work.iir.coefficient_a2_c);
          rin.state <= ST_B0;

        when ST_B0 =>
          rin.accumulator <= product(r.section_input, r.coefficients.b0);
          rin.state <= ST_B1;

        when ST_B1 =>
          rin.accumulator <= add(state_c, r.accumulator,
                                 product(r.x1(history_index_v), r.coefficients.b1));
          rin.state <= ST_B2;

        when ST_B2 =>
          rin.accumulator <= add(state_c, r.accumulator,
                                 product(r.x2(history_index_v), r.coefficients.b2));
          rin.state <= ST_A1;

        when ST_A1 =>
          rin.accumulator <= sub(state_c, r.accumulator,
                                 product(r.y1(history_index_v), r.coefficients.a1));
          rin.state <= ST_A2;

        when ST_A2 =>
          rin.accumulator <= sub(state_c, r.accumulator,
                                 product(r.y2(history_index_v), r.coefficients.a2));
          rin.state <= ST_STORE;

        when ST_STORE =>
          rin.x2(history_index_v) <= r.x1(history_index_v);
          rin.x1(history_index_v) <= r.section_input;
          rin.y2(history_index_v) <= r.y1(history_index_v);
          rin.y1(history_index_v) <= r.accumulator;

          if r.stage = stage_count_c-1 then
            rin.made(r.channel) <= section_output_v;
            if r.channel = channel_count_c-1 then
              rin.state <= ST_PUT;
            else
              rin.channel <= r.channel + 1;
              rin.stage <= 0;
              rin.section_input <= resize(state_c, in_c,
                                          sample(in_config_c, r.taken, r.channel + 1));
              rin.state <= ST_LATCH;
            end if;
          else
            rin.stage <= r.stage + 1;
            rin.section_input <= resize(state_c, out_c, section_output_v);
            rin.state <= ST_LATCH;
          end if;

        when ST_PUT =>
          if is_ready(out_config_c, out_i) then
            rin.state <= ST_TAKE;
          end if;
      end case;
    end if;
  end process;

  in_o <= accept(in_config_c, r.state = ST_TAKE and flush_i = '0');

  mealy: process(r, flush_i) is
  begin
    out_o <= transfer(
      cfg => out_config_c,
      samples => r.made,
      id => id(in_config_c, r.taken),
      user => user(in_config_c, r.taken),
      lane_users => lane_users(in_config_c, r.taken),
      dest => dest(in_config_c, r.taken),
      valid => r.state = ST_PUT and flush_i = '0',
      last => is_last(in_config_c, r.taken));
  end process;

end architecture;
