library ieee;
use ieee.std_logic_1164.all;

library nsl_math, nsl_fixed_point, nsl_dsp;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;

entity polyphase_channelizer is
  generic(
    in_c : nsl_fixed_point.stream.q_stream_config_t;
    out_c : nsl_fixed_point.stream.q_stream_config_t;
    channels_l2_c : positive;
    coefs_c : nsl_math.real_ext.real_vector;
    coef_lsb_c : integer;
    filtered_c : nsl_fixed_point.fixed_point.q_config_t;
    ram_min_depth_c : positive := 16;
    impl_c : nsl_fixed_point.fixed_point.q_impl_t := nsl_fixed_point.fixed_point.q_impl_default_c
    );
  port(
    clock_i: in std_ulogic;
    reset_n_i : in std_ulogic;

    in_i : in nsl_fixed_point.stream.master_t;
    out_o : out nsl_fixed_point.stream.master_t
    );
end entity;

architecture beh of polyphase_channelizer is

  constant filtered_stream_c : q_stream_config_t := q_stream_config(
    filtered_c, is_complex => in_c.is_complex, ready => false);

  signal filtered_s : master_t;

begin

  filter: nsl_dsp.fir.polyphase_fir
    generic map(
      in_c => in_c,
      out_c => filtered_stream_c,
      branches_c => 2 ** channels_l2_c,
      coefs_c => coefs_c,
      coef_lsb_c => coef_lsb_c,
      ram_min_depth_c => ram_min_depth_c,
      impl_c => impl_c
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_i,
      in_i => in_i,
      out_o => filtered_s
      );

  transform: nsl_dsp.fft.fft_streaming
    generic map(
      in_c => filtered_stream_c,
      out_c => out_c,
      size_l2_c => channels_l2_c,
      natural_order_c => true,
      ram_min_depth_c => ram_min_depth_c,
      impl_c => impl_c
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_i,
      in_i => filtered_s,
      out_o => out_o
      );

end architecture;
