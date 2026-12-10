library ieee;
use ieee.std_logic_1164.all;

library nsl_fixed_point, nsl_signal_generator;

entity sinus_stream is
  generic (
    in_c : nsl_fixed_point.stream.q_stream_config_t;
    out_c : nsl_fixed_point.stream.q_stream_config_t;
    scale_c : real := 1.0;
    implementation_c : string := "table"
    );
  port (
    clock_i: in std_ulogic;
    reset_n_i : in std_ulogic;

    in_i : in nsl_fixed_point.stream.master_t;
    in_o : out nsl_fixed_point.stream.slave_t;

    out_o : out nsl_fixed_point.stream.master_t;
    out_i : in nsl_fixed_point.stream.slave_t := nsl_fixed_point.stream.accept(out_c, true)
    );
end entity;

architecture beh of sinus_stream is
begin

  assert implementation_c = "table" or implementation_c = "cordic" or implementation_c = "table_interpolated"
    report "sinus_stream: unsupported implementation " & implementation_c
    severity failure;

  use_table: if implementation_c = "table"
  generate
    impl: nsl_signal_generator.sinus.sinus_stream_table
      generic map(
        in_c => in_c,
        out_c => out_c,
        scale_c => scale_c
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

  use_table_interpolated: if implementation_c = "table_interpolated"
  generate
    impl: nsl_signal_generator.sinus.sinus_stream_table_interpolated
      generic map(
        in_c => in_c,
        out_c => out_c,
        scale_c => scale_c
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

  use_cordic: if implementation_c = "cordic"
  generate
    impl: nsl_signal_generator.sinus.sinus_stream_cordic
      generic map(
        in_c => in_c,
        out_c => out_c,
        scale_c => scale_c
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
