library ieee;
use ieee.std_logic_1164.all;

library nsl_fixed_point;

package pid is

  -- PID controller on the error e = set_point_i - measure, one control
  -- sample per measure sample taken from in_i:
  --
  --   control = kp * e + ki * sum(e) + kd * (e - e_previous)
  --
  -- The sample period is folded into the gains. Set point, gains and
  -- control limits are levels read as samples go through the
  -- pipeline: a change applies within its latency. A term is left out
  -- by leaving its gain port open, which reads as zero.
  --
  -- The integrator accumulates ki * e, so it is in control units: it
  -- is clamped to [control_min_i, control_max_i], and so is the
  -- control output. By default, the window is the whole range of
  -- out_c's format. The derivative acts on the error, so a set point
  -- step kicks it, as does the first sample after reset since the
  -- previous error resets to zero.
  --
  -- Arithmetic is exact up to the result, which is brought into out_c's
  -- format following its rounding policy.
  --
  -- set_point_i has in_c's format, control limits have out_c's
  -- format. Streams have a single lane and carry no sideband. The
  -- pipeline takes a sample every cycle and stalls under backpressure.
  -- An input stream without ready requires an output stream without
  -- ready.
  component pid_controller is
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
  end component;

  -- PD-D2 controller on the error e = set_point_i - measure:
  --
  --   control = kp * e + kd * (e - e_1) + kd2 * (e - 2 * e_1 + e_2)
  --
  -- where e_1 and e_2 are the previous errors, zero after reset. Same
  -- conventions as pid_controller otherwise, without control limits:
  -- the result takes out_c's format following its policies.
  component pdd2_controller is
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
  end component;

end package pid;
