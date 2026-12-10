library ieee;
use ieee.std_logic_1164.all;

library nsl_dsp, nsl_fixed_point;

entity gaussian_filter is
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
end entity;

architecture beh of gaussian_filter is

begin

  assert approximation_method_c = "box" or approximation_method_c = "rc"
    report "gaussian_filter: unknown approximation method " & approximation_method_c
    severity failure;

  use_box: if approximation_method_c = "box"
  generate
    impl: nsl_dsp.gaussian.gaussian_box_filter
      generic map(
        in_c => in_c,
        out_c => out_c,
        symbol_sample_count_c => symbol_sample_count_c,
        bt_c => bt_c
        )
      port map(
        clock_i => clock_i,
        reset_n_i => reset_n_i,
        in_i => in_i,
        in_o => in_o,
        out_o => out_o,
        out_i => out_i
        );
  end generate;

  use_rc: if approximation_method_c = "rc"
  generate
    impl: nsl_dsp.gaussian.gaussian_rc_filter
      generic map(
        in_c => in_c,
        out_c => out_c,
        symbol_sample_count_c => symbol_sample_count_c,
        bt_c => bt_c
        )
      port map(
        clock_i => clock_i,
        reset_n_i => reset_n_i,
        in_i => in_i,
        in_o => in_o,
        out_o => out_o,
        out_i => out_i
        );
  end generate;

end architecture;
