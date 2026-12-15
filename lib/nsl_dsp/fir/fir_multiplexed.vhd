library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_math, nsl_fixed_point;
use nsl_math.real_ext.all;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;

entity fir_multiplexed is
  generic(
    in_c : nsl_fixed_point.stream.q_stream_config_t;
    out_c : nsl_fixed_point.stream.q_stream_config_t;
    coefs_c : nsl_math.real_ext.real_vector;
    coef_lsb_c : integer;
    spacing_c : positive;
    impl_c : nsl_fixed_point.fixed_point.q_impl_t := nsl_fixed_point.fixed_point.q_impl_default_c
    );
  port(
    clock_i: in std_ulogic;
    reset_n_i : in std_ulogic;

    in_i : in nsl_fixed_point.stream.master_t;
    out_o : out nsl_fixed_point.stream.master_t
    );
end entity;

architecture beh of fir_multiplexed is

  constant taps_c : positive := coefs_c'length;
  constant filters_c : positive := in_c.lanes;
  constant x_c : q_config_t := in_c.format;

  function ceil_div(a, b : positive) return positive is
  begin
    return (a + b - 1) / b;
  end function;

  -- Every step computes a segment of taps for a batch of filters. The
  -- schedule takes the fewest multipliers, batch times segment size,
  -- fitting in spacing_c steps.
  type schedule_t is
  record
    batch : positive;
    segment : positive;
  end record;

  function schedule return schedule_t is
    variable best : schedule_t := (batch => filters_c, segment => taps_c);
    variable seg : positive;
  begin
    for g in 1 to filters_c
    loop
      for s in 1 to taps_c
      loop
        if ceil_div(filters_c, g) * ceil_div(taps_c, s) <= spacing_c then
          if g * s < best.batch * best.segment then
            best := (batch => g, segment => s);
          end if;
          exit;
        end if;
      end loop;
    end loop;
    return best;
  end function;

  constant schedule_c : schedule_t := schedule;
  constant batch_c : positive := schedule_c.batch;
  constant segment_c : positive := schedule_c.segment;
  constant batches_c : positive := ceil_div(filters_c, batch_c);
  constant segments_c : positive := ceil_div(taps_c, segment_c);
  constant steps_c : positive := batches_c * segments_c;

  function coef_rounding(h : real) return q_config_t
  is
  begin
    return q_config(real_config(abs(h), coef_lsb_c).msb + 1, coef_lsb_c,
                    true, Q_ROUND_HALF_EVEN, Q_OVERFLOW_ASSERT);
  end function;

  function quantized return real_vector
  is
    alias xh : real_vector(0 to taps_c - 1) is coefs_c;
    variable ret : real_vector(0 to taps_c - 1);
  begin
    for k in ret'range
    loop
      ret(k) := to_real(coef_rounding(xh(k)), to_q(coef_rounding(xh(k)), xh(k)));
    end loop;
    return ret;
  end function;

  constant hq_c : real_vector(0 to taps_c - 1) := quantized;

  function coef_format return q_config_t
  is
    variable ret : q_config_t := real_config(hq_c(0), coef_lsb_c);
  begin
    for k in 1 to taps_c - 1
    loop
      ret := union_config(ret, real_config(hq_c(k), coef_lsb_c));
    end loop;
    return ret;
  end function;

  constant coef_c : q_config_t := coef_format;

  -- Coefficients padded with zeros to whole segments
  function coef_table return q_vector
  is
    variable ret : q_vector(0 to segments_c * segment_c - 1);
  begin
    for k in ret'range
    loop
      if k < taps_c then
        ret(k) := to_q(coef_c, hq_c(k));
      else
        ret(k) := zero(coef_c);
      end if;
    end loop;
    return ret;
  end function;

  constant coefs_q_c : q_vector(0 to segments_c * segment_c - 1) := coef_table;

  constant prod_c : q_config_t := mul_config(x_c, coef_c);
  constant acc_c : q_config_t := sum_config(prod_c, taps_c);

  type regs_t is
  record
    -- x(n - k) of filter f at index f * taps_c + k
    window : q_vector(0 to filters_c * taps_c - 1);
    busy : boolean;
    batch : natural range 0 to batches_c - 1;
    segment : natural range 0 to segments_c - 1;
    acc : q_vector(0 to batch_c - 1);
    y : q_vector(0 to filters_c - 1);
    y_valid : boolean;
  end record;

  signal r, rin : regs_t;

  function last_step(r : regs_t) return boolean is
  begin
    return r.batch = batches_c - 1 and r.segment = segments_c - 1;
  end function;

begin

  assert in_c.samples_per_beat = 1 and out_c.samples_per_beat = 1
    report "fir_multiplexed: streams must have one sample per beat"
    severity failure;
  assert out_c.channels = in_c.channels and out_c.is_complex = in_c.is_complex
    report "fir_multiplexed: streams must have the same channels and complexity"
    severity failure;
  assert not in_c.stream.has_ready and not out_c.stream.has_ready
    report "fir_multiplexed: streams must not have ready"
    severity failure;
  assert in_c.user = 0 and in_c.lane_user = 0 and out_c.user = 0 and out_c.lane_user = 0
    report "fir_multiplexed: streams must not carry sideband"
    severity failure;

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
      assert reset_n_i = '0' or not is_valid(in_c, in_i) or not r.busy or last_step(r)
        report "fir_multiplexed: input beat comes before results of the previous one"
        severity failure;
    end if;
    if reset_n_i = '0' then
      r.window <= (others => zero(x_c));
      r.busy <= false;
      r.batch <= 0;
      r.segment <= 0;
      r.y_valid <= false;
    end if;
  end process;

  transition: process(r, in_i) is
    variable x : q_vector(0 to filters_c - 1);
    variable acc, sum : q_t;
    variable f, k : natural;
  begin
    rin <= r;

    rin.y_valid <= false;
    if r.busy then
      for gi in 0 to batch_c - 1
      loop
        f := r.batch * batch_c + gi;
        if r.segment = 0 then
          acc := zero(acc_c);
        else
          acc := r.acc(gi);
        end if;
        if f < filters_c then
          for si in 0 to segment_c - 1
          loop
            k := r.segment * segment_c + si;
            if k < taps_c then
              acc := add(acc_c, acc,
                         mul(acc_c, x_c, r.window(f * taps_c + k),
                             coef_c, coefs_q_c(k)));
            end if;
          end loop;
          if r.segment = segments_c - 1 then
            rin.y(f) <= resize(out_c.format, acc_c, acc);
          end if;
        end if;
        rin.acc(gi) <= acc;
      end loop;

      if r.segment = segments_c - 1 then
        rin.segment <= 0;
        if r.batch = batches_c - 1 then
          rin.batch <= 0;
          rin.busy <= false;
          rin.y_valid <= true;
        else
          rin.batch <= r.batch + 1;
        end if;
      else
        rin.segment <= r.segment + 1;
      end if;
    end if;

    if is_valid(in_c, in_i) then
      x := samples(in_c, in_i);
      for fi in 0 to filters_c - 1
      loop
        rin.window(fi * taps_c) <= x(fi);
        for kk in 1 to taps_c - 1
        loop
          rin.window(fi * taps_c + kk) <= r.window(fi * taps_c + kk - 1);
        end loop;
      end loop;
      rin.busy <= true;
      rin.batch <= 0;
      rin.segment <= 0;
    end if;
  end process;

  out_o <= transfer(out_c, r.y, valid => r.y_valid);

end architecture;
