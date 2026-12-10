library ieee;
use ieee.std_logic_1164.all;

library nsl_fixed_point, nsl_signal_generator;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;

entity nco_sinus is
  generic (
    increment_c : nsl_fixed_point.fixed_point.q_config_t;
    out_c : nsl_fixed_point.stream.q_stream_config_t;
    scale_c : real := 1.0;
    trim_bits_c : natural := 0;
    implementation_c : string := "table"
    );
  port (
    clock_i: in std_ulogic;
    reset_n_i : in std_ulogic;

    angle_increment_i : in nsl_fixed_point.fixed_point.q_t;

    out_o : out nsl_fixed_point.stream.master_t;
    out_i : in nsl_fixed_point.stream.slave_t := nsl_fixed_point.stream.accept(out_c, true)
    );
end entity;

architecture beh of nco_sinus is

  constant phase_c : q_config_t := nsl_signal_generator.sinus.turn_config(increment_c);
  constant angle_c : q_stream_config_t := q_stream_config(
    format => q_config(-1, increment_c.lsb + trim_bits_c, false,
                       Q_ROUND_TRUNCATE, Q_OVERFLOW_WRAP),
    ready => out_c.stream.has_ready);

  type regs_t is
  record
    phase : q_t;
    running : boolean;
  end record;

  signal r, rin : regs_t;
  signal angle_m : master_t;
  signal angle_s : slave_t;

begin

  assert increment_c.lsb + trim_bits_c < 0
    report "nco_sinus: trimming leaves no angle bit"
    severity failure;

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;
    if reset_n_i = '0' then
      r.phase <= zero(phase_c);
      r.running <= false;
    end if;
  end process;

  transition: process(r, angle_s, angle_increment_i) is
  begin
    rin <= r;

    rin.running <= true;
    if r.running and is_ready(angle_c, angle_s) then
      rin.phase <= add(phase_c, phase_c, r.phase,
                       increment_c, angle_increment_i);
    end if;
  end process;

  angle_m <= transfer(angle_c, resize(angle_c.format, phase_c, r.phase),
                      valid => r.running);

  sinus: nsl_signal_generator.sinus.sinus_stream
    generic map(
      in_c => angle_c,
      out_c => out_c,
      scale_c => scale_c,
      implementation_c => implementation_c
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_i,

      in_i => angle_m,
      in_o => angle_s,

      out_o => out_o,
      out_i => out_i
      );

end architecture;
