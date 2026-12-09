library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_audio, nsl_synthesis, nsl_fixed_point, work;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;
use nsl_audio.pcm_stream.all;

entity pcm_channel_map is
  generic(
    in_config_c : nsl_fixed_point.stream.q_stream_config_t;
    out_config_c : nsl_fixed_point.stream.q_stream_config_t;
    map_c : work.routing.channel_map_t
    );
  port(
    in_i : in nsl_amba.axi4_stream.master_t;
    in_o : out nsl_amba.axi4_stream.slave_t;

    out_o : out nsl_amba.axi4_stream.master_t;
    out_i : in nsl_amba.axi4_stream.slave_t
    );
end entity;

architecture beh of pcm_channel_map is

  alias map_a: work.routing.channel_map_t(0 to map_c'length-1) is map_c;

  function map_fits(m: work.routing.channel_map_t;
                    sources: natural) return boolean
  is
  begin
    for i in m'range
    loop
      if m(i) >= sources then
        return false;
      end if;
    end loop;
    return true;
  end function;

begin

  shape: nsl_synthesis.assertion.synth_assert
    generic map(
      message_c => "Channel map has one entry per output channel, "
      & "streams carry the same sample format and sideband widths, "
      & "and every entry names a channel the input carries",
      condition_c => is_pcm(in_config_c) and is_pcm(out_config_c)
      and map_c'length = out_config_c.lanes
      and same_format(in_config_c.format, out_config_c.format)
      and in_config_c.lane_user = out_config_c.lane_user
      and map_fits(map_c, in_config_c.lanes)
      )
    port map(
      unused_i => '0'
      );

  forward: process(in_i, out_i) is
    constant sb: natural := in_config_c.lane_user;
    variable taken: q_vector(0 to in_config_c.lanes-1);
    variable put: q_vector(0 to out_config_c.lanes-1);
    variable sideband: std_ulogic_vector(out_config_c.lanes * sb - 1 downto 0);
  begin
    taken := samples(in_config_c, in_i);

    for c in put'range
    loop
      put(c) := taken(map_a(c));
      sideband(c * sb + sb - 1 downto c * sb) := lane_user(in_config_c, in_i, map_a(c));
    end loop;

    out_o <= transfer(out_config_c, put,
                      user => user(in_config_c, in_i),
                      lane_users => sideband,
                      valid => is_valid(in_config_c, in_i),
                      last => is_last(in_config_c, in_i));
  end process;

  in_o <= accept(in_config_c, is_ready(out_config_c, out_i));

end architecture;
