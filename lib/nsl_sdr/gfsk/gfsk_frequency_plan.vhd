library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_math, nsl_dsp, nsl_sdr, nsl_fixed_point;
use nsl_math.fixed.all;

entity gfsk_frequency_plan is
  generic (
    fs_c : real;
    clock_i_hz_c : integer;
    channel_0_center_hz_c : real;
    channel_separation_hz_c : real;
    channel_count_c : integer;
    symbol_rate_c : real;
    bt_c : real;
    gfsk_method_c : string := "box"
    );
  port (
    clock_i: in std_ulogic;
    reset_n_i : in std_ulogic;

    channel_i : in unsigned(nsl_math.arith.log2(channel_count_c)-1 downto 0);
    symbol_i : in unsigned;

    phase_increment_o : out ufixed
    );
end entity;    

architecture beh of gfsk_frequency_plan is

  signal s_fsk_phase_inc : ufixed(phase_increment_o'left downto phase_increment_o'right);

  constant phase_inc_c : nsl_fixed_point.fixed_point.q_config_t
    := nsl_fixed_point.fixed_point.uq(phase_increment_o'left, phase_increment_o'right);
  constant phase_inc_stream_c : nsl_fixed_point.stream.q_stream_config_t
    := nsl_fixed_point.stream.q_stream_config(phase_inc_c, ready => false);
  signal s_fsk_m, s_gfsk_m : nsl_fixed_point.stream.master_t;
  -- The frequency plan table has a cycle of latency
  signal s_fsk_valid : boolean;
  
begin

  fp: nsl_sdr.fsk.fsk_frequency_plan
    generic map(
      fs_c => fs_c,
      channel_0_center_hz_c => channel_0_center_hz_c,
      channel_separation_hz_c => channel_separation_hz_c,
      channel_count_c => channel_count_c,
      fd_0_hz_c => - symbol_rate_c * bt_c / 2.0,
      fd_separation_hz_c => symbol_rate_c * bt_c
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_i,
      channel_i => channel_i,
      symbol_i => symbol_i,
      phase_increment_o => s_fsk_phase_inc
      );

  fsk_valid: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      s_fsk_valid <= true;
    end if;
    if reset_n_i = '0' then
      s_fsk_valid <= false;
    end if;
  end process;

  s_fsk_m <= nsl_fixed_point.stream.transfer(
    phase_inc_stream_c, nsl_fixed_point.fixed_point.to_q(phase_inc_c, s_fsk_phase_inc),
    valid => s_fsk_valid);

  gaussian: nsl_dsp.gaussian.gaussian_filter
    generic map(
      in_c => phase_inc_stream_c,
      out_c => phase_inc_stream_c,
      symbol_sample_count_c => integer(real(clock_i_hz_c) / symbol_rate_c),
      bt_c => bt_c,
      approximation_method_c => gfsk_method_c
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_i,

      in_i => s_fsk_m,
      in_o => open,
      out_o => s_gfsk_m
      );

  phase_increment_o <= nsl_fixed_point.fixed_point.to_ufixed(
    phase_inc_c, nsl_fixed_point.stream.sample(phase_inc_stream_c, s_gfsk_m));
  
end architecture;

