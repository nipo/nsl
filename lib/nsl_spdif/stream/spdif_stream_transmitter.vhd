library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_audio, nsl_synthesis, nsl_fixed_point, work;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;
use nsl_audio.pcm_stream.all;

entity spdif_stream_transmitter is
  generic(
    config_c : nsl_fixed_point.stream.q_stream_config_t
    );
  port(
    reset_n_i : in std_ulogic;
    clock_i : in std_ulogic;

    in_i : in nsl_amba.axi4_stream.master_t;
    in_o : out nsl_amba.axi4_stream.slave_t;

    ready_i : in std_ulogic;
    block_start_o : out std_ulogic;
    channel_o : out std_ulogic;
    frame_o : out work.framer.frame_t;

    underflow_o : out std_ulogic
    );
end entity;

architecture beh of spdif_stream_transmitter is

  -- A subframe holds twenty bits of audio above four of auxiliary,
  -- which together are a twenty four bit sample.
  constant wire_c : q_config_t := nsl_audio.pcm.wire_format(config_c.format, 24);

  type subframes_t is array (0 to 1) of work.framer.frame_t;

  type regs_t is
  record
    held: subframes_t;
    held_valid: std_ulogic;
    held_block: std_ulogic;

    -- Which subframe of the frame goes next
    channel: std_ulogic;
    underflow: std_ulogic;
  end record;

  function to_subframe(sample: q_t; sideband: std_ulogic_vector) return work.framer.frame_t
  is
    constant word: std_ulogic_vector(23 downto 0)
      := to_suv(wire_c, resize(wire_c, config_c.format, sample));
    alias sb: std_ulogic_vector(2 downto 0) is sideband;
    variable ret: work.framer.frame_t;
  begin
    ret.aux := unsigned(word(3 downto 0));
    ret.audio := unsigned(word(23 downto 4));
    ret.invalid := sb(nsl_audio.metadata.sideband_v_c);
    ret.user := sb(nsl_audio.metadata.sideband_u_c);
    ret.channel_status := sb(nsl_audio.metadata.sideband_c_c);
    return ret;
  end function;

  signal r, rin: regs_t;

begin

  shape: nsl_synthesis.assertion.synth_assert
    generic map(
      message_c => "An IEC 60958 link carries two channels of full scale "
      & "samples with three bits beside each",
      condition_c => is_pcm(config_c)
      and config_c.lanes = 2
      and config_c.lane_user = 3
      and nsl_audio.pcm.is_full_scale(config_c.format)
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
      r.held <= (others => (aux => (others => '0'), audio => (others => '0'),
                            others => '0'));
      r.held_valid <= '0';
      r.held_block <= '0';
      r.channel <= '0';
      r.underflow <= '0';
    end if;
  end process;

  transition: process(r, in_i, ready_i) is
  begin
    rin <= r;
    rin.underflow <= '0';

    if ready_i = '1' then
      rin.channel <= not r.channel;

      -- Both subframes have gone, so the frame has
      if r.channel = '1' then
        rin.held_valid <= '0';

        if r.held_valid = '0' then
          rin.underflow <= '1';
        end if;
      end if;
    end if;

    if r.held_valid = '0' and is_valid(config_c, in_i) then
      for ch in 0 to 1
      loop
        rin.held(ch) <= to_subframe(sample(config_c, in_i, ch),
                                    lane_user(config_c, in_i, ch));
      end loop;
      rin.held_block <= '0';
      if is_block(config_c, in_i) then
        rin.held_block <= '1';
      end if;
      rin.held_valid <= '1';
    end if;
  end process;

  in_o <= accept(config_c, r.held_valid = '0');

  moore: process(r) is
  begin
    channel_o <= r.channel;
    -- A block is stated on the first subframe of the first frame of one
    block_start_o <= r.held_block and not r.channel;
    frame_o <= r.held(0);

    if r.channel = '1' then
      frame_o <= r.held(1);
    end if;

    underflow_o <= r.underflow;
  end process;

end architecture;
