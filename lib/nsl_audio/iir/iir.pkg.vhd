library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_audio, nsl_fixed_point;

-- Iterative fixed-point filters for framed PCM streams.
package iir is

  constant max_stage_count_c: natural := 8;
  constant biquad_coefficient_count_c: natural := 5;

  constant coefficient_b0_c: natural := 0;
  constant coefficient_b1_c: natural := 1;
  constant coefficient_b2_c: natural := 2;
  constant coefficient_a1_c: natural := 3;
  constant coefficient_a2_c: natural := 4;

  -- Applies stage_count_c biquad sections to every channel of a PCM
  -- stream.  Coefficients are packed stage first, with b0 in the least
  -- significant bits, then b1, b2, a1 and a2, each serialized in
  -- coefficient_format_c.  Products, accumulations and histories are
  -- held in state_format_c, rounding and overflowing as it states.  Each
  -- section output is rounded to the outgoing format.
  component pcm_iir_cascade is
    generic(
      in_config_c: nsl_fixed_point.stream.q_stream_config_t;
      out_config_c: nsl_fixed_point.stream.q_stream_config_t;
      stage_count_c: natural range 1 to max_stage_count_c;
      coefficient_format_c: nsl_fixed_point.fixed_point.q_config_t;
      state_format_c: nsl_fixed_point.fixed_point.q_config_t
      );
    port(
      reset_n_i: in std_ulogic;
      clock_i: in std_ulogic;

      in_i: in nsl_amba.axi4_stream.master_t;
      in_o: out nsl_amba.axi4_stream.slave_t;

      out_o: out nsl_amba.axi4_stream.master_t;
      out_i: in nsl_amba.axi4_stream.slave_t;

      coefficients_i: in std_ulogic_vector(
        stage_count_c * biquad_coefficient_count_c
        * nsl_fixed_point.fixed_point.width(coefficient_format_c) - 1
        downto 0);
      flush_i: in std_ulogic := '0'
      );
  end component;

end package iir;
