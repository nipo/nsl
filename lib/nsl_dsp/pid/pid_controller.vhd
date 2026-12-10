library ieee;
use ieee.std_logic_1164.all;

library nsl_math, nsl_fixed_point;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;

entity pid_controller is
  generic(
    in_c : nsl_fixed_point.stream.q_stream_config_t;
    out_c : nsl_fixed_point.stream.q_stream_config_t;
    kp_c : nsl_fixed_point.fixed_point.q_config_t;
    ki_c : nsl_fixed_point.fixed_point.q_config_t := nsl_fixed_point.fixed_point.sq(0, 0);
    kd_c : nsl_fixed_point.fixed_point.q_config_t := nsl_fixed_point.fixed_point.sq(0, 0)
    );
  port(
    clock_i: in std_ulogic;
    reset_n_i : in std_ulogic;

    set_point_i : in nsl_fixed_point.fixed_point.q_t
      := nsl_fixed_point.fixed_point.zero(in_c.format);

    kp_i : in nsl_fixed_point.fixed_point.q_t;
    ki_i : in nsl_fixed_point.fixed_point.q_t
      := nsl_fixed_point.fixed_point.zero(ki_c);
    kd_i : in nsl_fixed_point.fixed_point.q_t
      := nsl_fixed_point.fixed_point.zero(kd_c);

    control_min_i : in nsl_fixed_point.fixed_point.q_t
      := nsl_fixed_point.fixed_point.lowest(out_c.format);
    control_max_i : in nsl_fixed_point.fixed_point.q_t
      := nsl_fixed_point.fixed_point.highest(out_c.format);

    in_i : in nsl_fixed_point.stream.master_t;
    in_o : out nsl_fixed_point.stream.slave_t;

    out_o : out nsl_fixed_point.stream.master_t;
    out_i : in nsl_fixed_point.stream.slave_t := nsl_fixed_point.stream.accept(out_c, true)
    );
end entity;

architecture beh of pid_controller is

  -- All formats below hold their exact values
  function exact(c : q_config_t) return q_config_t
  is
  begin
    return with_overflow(c, Q_OVERFLOW_WRAP);
  end function;

  constant x_c : q_config_t := in_c.format;
  constant y_c : q_config_t := out_c.format;
  constant e_c : q_config_t := exact(sub_config(x_c, x_c));
  constant de_c : q_config_t := exact(sub_config(e_c, e_c));
  constant p_c : q_config_t := exact(mul_config(e_c, kp_c));
  constant i1_c : q_config_t := exact(mul_config(e_c, ki_c));
  constant d_c : q_config_t := exact(mul_config(de_c, kd_c));
  constant pd_c : q_config_t := exact(add_config(p_c, d_c));
  -- The integrator stays within control limits, i.e. within y_c
  constant i_c : q_config_t := q_config(
    y_c.msb + 1, nsl_math.arith.min(y_c.lsb, i1_c.lsb), true,
    Q_ROUND_TRUNCATE, Q_OVERFLOW_WRAP);
  constant acc_c : q_config_t := exact(add_config(i_c, i1_c));
  constant sum_c : q_config_t := exact(add_config(pd_c, i_c));

  type regs_t is
  record
    e_last : q_t;
    s1_valid, s2_valid, s3_valid, y_valid : boolean;
    s1_e, s1_de : q_t;
    s2_p, s2_i1, s2_d : q_t;
    s3_pd : q_t;
    i : q_t;
    y : q_t;
  end record;

  signal r, rin : regs_t;
  signal enable_s : boolean;

begin

  assert in_c.lanes = 1 and out_c.lanes = 1
    report "pid_controller: streams must have a single lane"
    severity failure;
  assert in_c.stream.has_ready or not out_c.stream.has_ready
    report "pid_controller: an input stream without ready needs an output stream without ready"
    severity failure;

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;
    if reset_n_i = '0' then
      r.e_last <= zero(e_c);
      r.i <= zero(i_c);
      r.s1_valid <= false;
      r.s2_valid <= false;
      r.s3_valid <= false;
      r.y_valid <= false;
    end if;
  end process;

  enable_s <= not r.y_valid or is_ready(out_c, out_i);

  transition: process(r, enable_s, in_i, set_point_i, kp_i, ki_i, kd_i,
                      control_min_i, control_max_i) is
    variable e, acc, sum : q_t;
  begin
    rin <= r;

    if enable_s then
      rin.s1_valid <= is_valid(in_c, in_i);
      if is_valid(in_c, in_i) then
        e := sub(e_c, x_c, set_point_i, x_c, sample(in_c, in_i));
        rin.s1_e <= e;
        rin.s1_de <= sub(de_c, e_c, e, e_c, r.e_last);
        rin.e_last <= e;
      end if;

      rin.s2_valid <= r.s1_valid;
      if r.s1_valid then
        rin.s2_p <= mul(p_c, e_c, r.s1_e, kp_c, kp_i);
        rin.s2_i1 <= mul(i1_c, e_c, r.s1_e, ki_c, ki_i);
        rin.s2_d <= mul(d_c, de_c, r.s1_de, kd_c, kd_i);
      end if;

      rin.s3_valid <= r.s2_valid;
      if r.s2_valid then
        rin.s3_pd <= add(pd_c, p_c, r.s2_p, d_c, r.s2_d);
        acc := add(acc_c, i_c, r.i, i1_c, r.s2_i1);
        if lt(acc_c, acc, y_c, control_min_i) then
          rin.i <= resize(i_c, y_c, control_min_i);
        elsif gt(acc_c, acc, y_c, control_max_i) then
          rin.i <= resize(i_c, y_c, control_max_i);
        else
          rin.i <= resize(i_c, acc_c, acc);
        end if;
      end if;

      rin.y_valid <= r.s3_valid;
      if r.s3_valid then
        sum := add(sum_c, pd_c, r.s3_pd, i_c, r.i);
        if lt(sum_c, sum, y_c, control_min_i) then
          rin.y <= control_min_i;
        elsif gt(sum_c, sum, y_c, control_max_i) then
          rin.y <= control_max_i;
        else
          rin.y <= resize(y_c, sum_c, sum);
        end if;
      end if;
    end if;
  end process;

  in_o <= accept(in_c, enable_s);
  out_o <= transfer(out_c, r.y, valid => r.y_valid);

end architecture;
