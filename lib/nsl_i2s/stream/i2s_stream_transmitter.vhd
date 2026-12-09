library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_audio, nsl_synthesis, nsl_fixed_point;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;
use nsl_audio.pcm.all;
use nsl_audio.pcm_stream.all;

entity i2s_stream_transmitter is
  generic(
    config_c : nsl_fixed_point.stream.q_stream_config_t
    );
  port(
    reset_n_i : in std_ulogic;
    clock_i : in std_ulogic;

    in_i : in nsl_amba.axi4_stream.master_t;
    in_o : out nsl_amba.axi4_stream.slave_t;

    ready_i : in std_ulogic;
    channel_i : in std_ulogic;
    data_o : out unsigned;

    underflow_o : out std_ulogic
    );
end entity;

architecture beh of i2s_stream_transmitter is

  constant wire_c : q_config_t := wire_format(config_c.format, data_o'length);
  subtype word_t is unsigned(data_o'length-1 downto 0);
  type words_t is array (0 to 1) of word_t;

  type regs_t is
  record
    held: words_t;
    held_valid: std_ulogic;
    underflow: std_ulogic;
  end record;

  signal r, rin: regs_t;

begin

  shape: nsl_synthesis.assertion.synth_assert
    generic map(
      message_c => "I2S carries two channels of full scale samples and no sideband",
      condition_c => is_pcm(config_c)
      and config_c.lanes = 2
      and config_c.lane_user = 0
      and is_full_scale(config_c.format)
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
      r.held <= (others => (others => '0'));
      r.held_valid <= '0';
      r.underflow <= '0';
    end if;
  end process;

  transition: process(r, in_i, ready_i, channel_i) is
    variable taken: q_vector(0 to 1);
  begin
    rin <= r;
    rin.underflow <= '0';

    -- The last channel of the frame has gone, so the frame has
    if ready_i = '1' and channel_i = '1' then
      rin.held_valid <= '0';

      if r.held_valid = '0' then
        rin.underflow <= '1';
      end if;
    end if;

    if r.held_valid = '0' and is_valid(config_c, in_i) then
      taken := samples(config_c, in_i);
      for ch in taken'range
      loop
        rin.held(ch) <= unsigned(to_suv(wire_c, resize(wire_c, config_c.format, taken(ch))));
      end loop;
      rin.held_valid <= '1';
    end if;
  end process;

  -- Taking a beat only while there is nowhere for it to go would stall
  -- the wire, so one is taken as soon as the last is spoken for.
  in_o <= accept(config_c, r.held_valid = '0');

  -- Which channel is wanted is known only as it is asked for
  mealy: process(r, channel_i) is
  begin
    if channel_i = '0' then
      data_o <= r.held(0);
    else
      data_o <= r.held(1);
    end if;
  end process;

  moore: process(r) is
  begin
    underflow_o <= r.underflow;
  end process;

end architecture;
