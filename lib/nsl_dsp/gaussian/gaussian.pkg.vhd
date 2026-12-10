library ieee;
use ieee.std_logic_1164.all;

library nsl_math, nsl_fixed_point;
use nsl_math.fixed.all;

package gaussian is

  -- Gaussian filters over fixed point streams, approximated by a
  -- chain of simpler low pass filters, for shaping symbols of
  -- symbol_sample_count_c samples with a bandwidth-time product of
  -- bt_c.
  --
  -- DC gain is unity.  Between stages, samples are held in the input
  -- format, or the output LSB if finer, with the output format's
  -- rounding and overflow policies.  The last stage brings the result
  -- into out_c's format.
  --
  -- Streams have a single lane and carry no sideband.  An input
  -- stream without ready requires an output stream without ready.

  -- Chain of box filters of doubling lengths
  component gaussian_box_filter is
    generic(
      in_c : nsl_fixed_point.stream.q_stream_config_t;
      out_c : nsl_fixed_point.stream.q_stream_config_t;
      symbol_sample_count_c : positive;
      bt_c : real
      );
    port(
      clock_i: in std_ulogic;
      reset_n_i : in std_ulogic;

      in_i : in nsl_fixed_point.stream.master_t;
      in_o : out nsl_fixed_point.stream.slave_t;

      out_o : out nsl_fixed_point.stream.master_t;
      out_i : in nsl_fixed_point.stream.slave_t := nsl_fixed_point.stream.accept(out_c, true)
      );
  end component;

  -- Chain of RC filters of halving time constants
  component gaussian_rc_filter is
    generic(
      in_c : nsl_fixed_point.stream.q_stream_config_t;
      out_c : nsl_fixed_point.stream.q_stream_config_t;
      symbol_sample_count_c : positive;
      bt_c : real
      );
    port(
      clock_i: in std_ulogic;
      reset_n_i : in std_ulogic;

      in_i : in nsl_fixed_point.stream.master_t;
      in_o : out nsl_fixed_point.stream.slave_t;

      out_o : out nsl_fixed_point.stream.master_t;
      out_i : in nsl_fixed_point.stream.slave_t := nsl_fixed_point.stream.accept(out_c, true)
      );
  end component;

  -- One of the above, approximation_method_c is "box" or "rc"
  component gaussian_filter is
    generic(
      in_c : nsl_fixed_point.stream.q_stream_config_t;
      out_c : nsl_fixed_point.stream.q_stream_config_t;
      symbol_sample_count_c : positive;
      bt_c : real;
      approximation_method_c : string := "box"
      );
    port(
      clock_i: in std_ulogic;
      reset_n_i : in std_ulogic;

      in_i : in nsl_fixed_point.stream.master_t;
      in_o : out nsl_fixed_point.stream.slave_t;

      out_o : out nsl_fixed_point.stream.master_t;
      out_i : in nsl_fixed_point.stream.slave_t := nsl_fixed_point.stream.accept(out_c, true)
      );
  end component;

  -- Format of samples between stages of the filters above
  function stage_config(in_c, out_c : nsl_fixed_point.stream.q_stream_config_t)
    return nsl_fixed_point.stream.q_stream_config_t;

  -- This a gaussian filter approximation with box filters.
  component gaussian_box_ufixed is
    generic(
      -- = FS / bitrate
      symbol_sample_count_c : integer;
      -- Bandwidth-time product
      bt_c : real
      );
    port(
      clock_i: in std_ulogic;
      reset_n_i : in std_ulogic;

      in_i : in ufixed;
      out_o : out ufixed
      );
  end component;

  -- This a gaussian filter approximation with RC filters.
  component gaussian_rc_ufixed is
    generic(
      -- = FS / bitrate
      symbol_sample_count_c : integer;
      -- Bandwidth-time product
      bt_c : real
      );
    port(
      clock_i: in std_ulogic;
      reset_n_i : in std_ulogic;

      in_i : in ufixed;
      out_o : out ufixed
      );
  end component;

  -- Meta component for using one of the two previous components
  component gaussian_ufixed is
    generic(
      -- = FS / bitrate
      symbol_sample_count_c : integer;
      -- Bandwidth-time product
      bt_c : real;
      -- "box" or "rc"
      approximation_method_c : string := "box"
      );
    port(
      clock_i: in std_ulogic;
      reset_n_i : in std_ulogic;

      in_i : in ufixed;
      out_o : out ufixed
      );
  end component;

end package;

package body gaussian is

  function stage_config(in_c, out_c : nsl_fixed_point.stream.q_stream_config_t)
    return nsl_fixed_point.stream.q_stream_config_t
  is
  begin
    return nsl_fixed_point.stream.q_stream_config(
      format => nsl_fixed_point.fixed_point.q_config(
        in_c.format.msb,
        nsl_math.arith.min(in_c.format.lsb, out_c.format.lsb),
        in_c.format.is_signed, out_c.format.round, out_c.format.overflow),
      ready => in_c.stream.has_ready);
  end function;

end package body;
