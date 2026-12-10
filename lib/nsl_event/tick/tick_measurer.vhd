library ieee;
use ieee.std_logic_1164.all;
use ieee.math_real.all;

library nsl_math, nsl_dsp, nsl_fixed_point;
use nsl_math.fixed.all;

entity tick_measurer is
  generic (
    smoothing_l2_c : positive
    );
  port (
    clock_i : in  std_ulogic;
    reset_n_i : in std_ulogic;
    tick_i : in std_ulogic;
    period_o : out ufixed;
    locked_o : out std_ulogic
    );
end tick_measurer;

architecture rtl of tick_measurer is
  
  constant unit_c : ufixed(period_o'left downto 0) := (0 => '1', others => '0');

  type regs_t is
  record
    counter: ufixed(unit_c'range);
    period: ufixed(unit_c'range);
    average_period: ufixed(period_o'range);
    delta: ufixed(2 downto 0);
    valid: std_ulogic;
  end record;

  signal r, rin : regs_t;
  signal period_s : ufixed(period_o'range);

  constant count_c : nsl_fixed_point.fixed_point.q_config_t
    := nsl_fixed_point.fixed_point.uq(unit_c'left, unit_c'right);
  constant period_c : nsl_fixed_point.fixed_point.q_config_t
    := nsl_fixed_point.fixed_point.uq(period_o'left, period_o'right);
  constant count_stream_c : nsl_fixed_point.stream.q_stream_config_t
    := nsl_fixed_point.stream.q_stream_config(count_c, ready => false);
  constant period_stream_c : nsl_fixed_point.stream.q_stream_config_t
    := nsl_fixed_point.stream.q_stream_config(period_c, ready => false);
  signal count_s, average_s : nsl_fixed_point.stream.master_t;

begin

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;

    if reset_n_i = '0' then
      r.counter <= unit_c;
      r.period <= unit_c;
      r.valid <= '0';
    end if;
  end process;

  transition: process(r, tick_i, period_s) is
    
  begin
    rin <= r;

    rin.average_period <= period_s;
    rin.valid <= tick_i;
    if r.valid = '1' then
      rin.counter <= unit_c;
      rin.period <= r.counter;
    else
      rin.counter <= r.counter + unit_c;
    end if;

    rin.delta <= resize(abs(sub_saturate(r.average_period, period_s)), rin.delta'left, rin.delta'right);
  end process;

  count_s <= nsl_fixed_point.stream.transfer(
    count_stream_c, nsl_fixed_point.fixed_point.to_q(count_c, r.counter),
    valid => r.valid = '1');

  rc: nsl_dsp.rc.rc_filter
    generic map(
      in_c => count_stream_c,
      out_c => period_stream_c,
      smoothing_l2_c => smoothing_l2_c
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_i,
      in_i => count_s,
      in_o => open,
      out_o => average_s
      );

  period_s <= nsl_fixed_point.fixed_point.to_ufixed(
    period_c, nsl_fixed_point.stream.sample(period_stream_c, average_s));
  period_o <= period_s;
  locked_o <= '1' when r.delta <= 1.0 else '0';

end rtl;
