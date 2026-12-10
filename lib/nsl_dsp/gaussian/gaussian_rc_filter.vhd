library ieee;
use ieee.std_logic_1164.all;

library nsl_dsp, nsl_fixed_point;
use nsl_fixed_point.stream.all;

-- Gaussian is approximated using successive RC filters.
-- Composing multiple convolution filters tends to a gaussian. All we
-- need is to guarantee unity gain. RC filters have unity gain.
--
-- Main idea comes from discussions in
-- https://dsp.stackexchange.com/questions/31483
entity gaussian_rc_filter is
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
end entity;

architecture beh of gaussian_rc_filter is

  constant smoothing_l2_c : positive := nsl_dsp.rc.smoothing_l2_from_frequency(
    cutoff_frequency => bt_c * 8.0,
    sample_rate => real(symbol_sample_count_c));
  -- Stage i smoothes by 2 ** -(smoothing_l2_c - i)
  constant count_c : integer := smoothing_l2_c - 1;
  constant mid_c : q_stream_config_t := nsl_dsp.gaussian.stage_config(in_c, out_c);

  function link_config(i : natural) return q_stream_config_t
  is
  begin
    if i = 0 then
      return in_c;
    elsif i = count_c then
      return out_c;
    end if;
    return mid_c;
  end function;

  signal link_m : master_vector(0 to count_c);
  signal link_s : slave_vector(0 to count_c);

begin

  assert count_c >= 1
    report "gaussian_rc_filter: symbols are too short for any RC stage"
    severity failure;

  link_m(0) <= in_i;
  in_o <= link_s(0);
  out_o <= link_m(count_c);
  link_s(count_c) <= out_i;

  stages: for i in 0 to count_c - 1
  generate
    rc: nsl_dsp.rc.rc_filter
      generic map(
        in_c => link_config(i),
        out_c => link_config(i + 1),
        smoothing_l2_c => smoothing_l2_c - i
        )
      port map(
        clock_i => clock_i,
        reset_n_i => reset_n_i,

        in_i => link_m(i),
        in_o => link_s(i),

        out_o => link_m(i + 1),
        out_i => link_s(i + 1)
        );
  end generate;

end architecture;
