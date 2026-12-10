library ieee;
use ieee.std_logic_1164.all;

library nsl_fixed_point;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;

entity pdd2_controller is
  generic(
    in_c : nsl_fixed_point.stream.q_stream_config_t;
    out_c : nsl_fixed_point.stream.q_stream_config_t;
    kp_c : nsl_fixed_point.fixed_point.q_config_t;
    kd_c : nsl_fixed_point.fixed_point.q_config_t;
    kd2_c : nsl_fixed_point.fixed_point.q_config_t
    );
  port(
    clock_i: in std_ulogic;
    reset_n_i : in std_ulogic;

    set_point_i : in nsl_fixed_point.fixed_point.q_t
      := nsl_fixed_point.fixed_point.zero(in_c.format);

    kp_i : in nsl_fixed_point.fixed_point.q_t;
    kd_i : in nsl_fixed_point.fixed_point.q_t;
    kd2_i : in nsl_fixed_point.fixed_point.q_t;

    in_i : in nsl_fixed_point.stream.master_t;
    in_o : out nsl_fixed_point.stream.slave_t;

    out_o : out nsl_fixed_point.stream.master_t;
    out_i : in nsl_fixed_point.stream.slave_t := nsl_fixed_point.stream.accept(out_c, true)
    );
end entity;

architecture beh of pdd2_controller is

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
  constant dde_c : q_config_t := exact(sub_config(de_c, de_c));
  constant p_c : q_config_t := exact(mul_config(e_c, kp_c));
  constant d_c : q_config_t := exact(mul_config(de_c, kd_c));
  constant d2_c : q_config_t := exact(mul_config(dde_c, kd2_c));
  constant pd_c : q_config_t := exact(add_config(p_c, d_c));
  constant sum_c : q_config_t := exact(add_config(pd_c, d2_c));

  type regs_t is
  record
    e_last, de_last : q_t;
    s1_valid, s2_valid, s3_valid, y_valid : boolean;
    s1_e, s1_de, s1_dde : q_t;
    s2_p, s2_d, s2_d2 : q_t;
    s3_sum : q_t;
    y : q_t;
  end record;

  signal r, rin : regs_t;
  signal enable_s : boolean;

begin

  assert in_c.lanes = 1 and out_c.lanes = 1
    report "pdd2_controller: streams must have a single lane"
    severity failure;
  assert in_c.stream.has_ready or not out_c.stream.has_ready
    report "pdd2_controller: an input stream without ready needs an output stream without ready"
    severity failure;

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;
    if reset_n_i = '0' then
      r.e_last <= zero(e_c);
      r.de_last <= zero(de_c);
      r.s1_valid <= false;
      r.s2_valid <= false;
      r.s3_valid <= false;
      r.y_valid <= false;
    end if;
  end process;

  enable_s <= not r.y_valid or is_ready(out_c, out_i);

  transition: process(r, enable_s, in_i, set_point_i, kp_i, kd_i, kd2_i) is
    variable e, de : q_t;
  begin
    rin <= r;

    if enable_s then
      rin.s1_valid <= is_valid(in_c, in_i);
      if is_valid(in_c, in_i) then
        e := sub(e_c, x_c, set_point_i, x_c, sample(in_c, in_i));
        de := sub(de_c, e_c, e, e_c, r.e_last);
        rin.s1_e <= e;
        rin.s1_de <= de;
        rin.s1_dde <= sub(dde_c, de_c, de, de_c, r.de_last);
        rin.e_last <= e;
        rin.de_last <= de;
      end if;

      rin.s2_valid <= r.s1_valid;
      if r.s1_valid then
        rin.s2_p <= mul(p_c, e_c, r.s1_e, kp_c, kp_i);
        rin.s2_d <= mul(d_c, de_c, r.s1_de, kd_c, kd_i);
        rin.s2_d2 <= mul(d2_c, dde_c, r.s1_dde, kd2_c, kd2_i);
      end if;

      rin.s3_valid <= r.s2_valid;
      if r.s2_valid then
        rin.s3_sum <= add(sum_c, pd_c, add(pd_c, p_c, r.s2_p, d_c, r.s2_d),
                          d2_c, r.s2_d2);
      end if;

      rin.y_valid <= r.s3_valid;
      if r.s3_valid then
        rin.y <= resize(y_c, sum_c, r.s3_sum);
      end if;
    end if;
  end process;

  in_o <= accept(in_c, enable_s);
  out_o <= transfer(out_c, r.y, valid => r.y_valid);

end architecture;
