library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_audio, nsl_synthesis, nsl_fixed_point;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;
use nsl_audio.pcm_stream.all;

entity pcm_echo is
  generic(
    in_config_c : nsl_fixed_point.stream.q_stream_config_t;
    out_config_c : nsl_fixed_point.stream.q_stream_config_t;
    gain_format_c : nsl_fixed_point.fixed_point.q_config_t;
    max_delay_l2_c : natural range 1 to 30 := 10
    );
  port(
    reset_n_i : in std_ulogic;
    clock_i : in std_ulogic;

    in_i : in nsl_amba.axi4_stream.master_t;
    in_o : out nsl_amba.axi4_stream.slave_t;

    out_o : out nsl_amba.axi4_stream.master_t;
    out_i : in nsl_amba.axi4_stream.slave_t;

    delay_i : in unsigned(max_delay_l2_c-1 downto 0);
    dry_i : in nsl_fixed_point.fixed_point.q_t;
    wet_i : in nsl_fixed_point.fixed_point.q_t;
    feedback_i : in nsl_fixed_point.fixed_point.q_t
    );
end entity;

architecture beh of pcm_echo is

  constant in_c : q_config_t := in_config_c.format;
  constant channels_c : natural := in_config_c.lanes;
  constant delay_depth_c : natural := 2 ** max_delay_l2_c;

  constant scaled_c : q_config_t := mul_config(in_c, gain_format_c);

  subtype sample_word_t is std_ulogic_vector(width(in_c)-1 downto 0);
  type delay_frame_t is array (natural range 0 to channels_c-1)
    of sample_word_t;
  type delay_memory_t is array (natural range 0 to delay_depth_c-1)
    of delay_frame_t;

  constant delay_frame_zero_c : delay_frame_t := (others => (others => '0'));

  type state_t is (
    ST_CLEAR,
    ST_TAKE,
    ST_MIX,
    ST_WRITE,
    ST_PUT
    );

  type regs_t is
  record
    state : state_t;
    taken : nsl_amba.axi4_stream.master_t;
    made : q_vector(0 to channels_c-1);
    feedback_frame : delay_frame_t;
    delayed_frame : delay_frame_t;
    channel : natural range 0 to channels_c-1;
    write_address : natural range 0 to delay_depth_c-1;
    clear_address : natural range 0 to delay_depth_c-1;
    delay : unsigned(max_delay_l2_c-1 downto 0);
  end record;

  signal r, rin : regs_t;
  signal delay_memory : delay_memory_t;

  function delay_address(write_address : natural;
                         delay : unsigned) return natural
  is
    variable delay_n : natural;
  begin
    delay_n := to_integer(delay);
    if delay_n > write_address then
      return write_address + delay_depth_c - delay_n;
    end if;
    return write_address - delay_n;
  end function;

begin

  shape_check: nsl_synthesis.assertion.synth_assert
    generic map(
      message_c => "An echo keeps the channels, AXI sideband widths and "
      & "packet markers unchanged",
      condition_c => max_delay_l2_c > 0
      and max_delay_l2_c < 31
      and is_pcm(in_config_c) and is_pcm(out_config_c)
      and out_config_c.lanes = channels_c
      and out_config_c.lane_user = in_config_c.lane_user
      and out_config_c.stream.id_width = in_config_c.stream.id_width
      and out_config_c.stream.dest_width = in_config_c.stream.dest_width
      )
    port map(
      unused_i => '0'
      );

  regs: process(clock_i, reset_n_i) is
    variable read_address : natural range 0 to delay_depth_c-1;
  begin
    if rising_edge(clock_i) then
      r <= rin;

      -- The RAM is cleared a word per clock.  This is intentionally a
      -- post-reset operation: it gives deterministic contents while still
      -- allowing a block RAM implementation to be selected by synthesis.
      if r.state = ST_CLEAR then
        delay_memory(r.clear_address) <= delay_frame_zero_c;
      elsif r.state = ST_WRITE then
        delay_memory(r.write_address) <= r.feedback_frame;
      elsif r.state = ST_TAKE
        and is_valid(in_config_c, in_i)
        and delay_i = r.delay then
        if r.delay = 0 then
          r.delayed_frame <= delay_frame_zero_c;
        else
          read_address := delay_address(r.write_address, r.delay);
          r.delayed_frame <= delay_memory(read_address);
        end if;
      end if;
    end if;

    if reset_n_i = '0' then
      r.state <= ST_CLEAR;
      r.taken <= transfer_defaults(in_config_c);
      r.made <= (others => zero(out_config_c.format));
      r.feedback_frame <= delay_frame_zero_c;
      r.delayed_frame <= delay_frame_zero_c;
      r.channel <= 0;
      r.write_address <= 0;
      r.clear_address <= 0;
      r.delay <= (others => '0');
    end if;
  end process;

  transition: process(r, in_i, out_i, delay_i, dry_i, wet_i, feedback_i) is
    variable sample : q_t;
    variable delayed : q_t;
    variable dry_value : q_t;
    variable wet_value : q_t;
    variable feedback_value : q_t;
  begin
    rin <= r;

    sample := nsl_fixed_point.stream.sample(in_config_c, r.taken, r.channel);

    if r.delay = 0 then
      delayed := zero(in_c);
    else
      delayed := from_suv(in_c, r.delayed_frame(r.channel));
    end if;

    dry_value := mul(scaled_c, in_c, sample, gain_format_c, dry_i);
    wet_value := mul(scaled_c, in_c, delayed, gain_format_c, wet_i);
    feedback_value := mul(scaled_c, in_c, delayed, gain_format_c, feedback_i);

    -- A delay change is a discontinuity in the feedback state.  Do not
    -- accept or emit a beat in the cycle in which that discontinuity is
    -- observed.
    if r.state /= ST_CLEAR and delay_i /= r.delay then
      rin.state <= ST_CLEAR;
      rin.clear_address <= 0;
      rin.write_address <= 0;
    else
      case r.state is
        when ST_CLEAR =>
          if r.clear_address = delay_depth_c-1 then
            rin.state <= ST_TAKE;
            rin.clear_address <= 0;
            rin.write_address <= 0;
            rin.delay <= delay_i;
          else
            rin.clear_address <= r.clear_address + 1;
          end if;

        when ST_TAKE =>
          if is_valid(in_config_c, in_i) then
            rin.taken <= in_i;
            rin.channel <= 0;
            rin.state <= ST_MIX;
          end if;

        when ST_MIX =>
          rin.made(r.channel) <= add(out_config_c.format,
                                     scaled_c, dry_value, scaled_c, wet_value);
          rin.feedback_frame(r.channel) <= to_suv(
            in_c, add(in_c, in_c, sample, scaled_c, feedback_value));

          if r.channel = channels_c-1 then
            rin.state <= ST_WRITE;
          else
            rin.channel <= r.channel + 1;
          end if;

        when ST_WRITE =>
          if r.write_address = delay_depth_c-1 then
            rin.write_address <= 0;
          else
            rin.write_address <= r.write_address + 1;
          end if;
          rin.state <= ST_PUT;

        when ST_PUT =>
          if is_ready(out_config_c, out_i) then
            rin.state <= ST_TAKE;
          end if;
      end case;
    end if;
  end process;

  in_o <= accept(in_config_c, r.state = ST_TAKE and delay_i = r.delay);

  moore: process(r, delay_i) is
  begin
    out_o <= transfer(
      cfg => out_config_c,
      samples => r.made,
      id => id(in_config_c, r.taken),
      user => user(in_config_c, r.taken),
      lane_users => lane_users(in_config_c, r.taken),
      dest => dest(in_config_c, r.taken),
      valid => r.state = ST_PUT and delay_i = r.delay,
      last => is_last(in_config_c, r.taken));
  end process;

end architecture;
