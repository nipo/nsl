library ieee;
use ieee.std_logic_1164.all;

library nsl_fixed_point;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.complex.all;
use nsl_fixed_point.stream.all;

entity complex_mixer is
  generic(
    in_c : nsl_fixed_point.stream.q_stream_config_t;
    out_c : nsl_fixed_point.stream.q_stream_config_t;
    conjugate_c : boolean := false;
    impl_c : nsl_fixed_point.fixed_point.q_impl_t := nsl_fixed_point.fixed_point.q_impl_default_c
    );
  port(
    clock_i: in std_ulogic;
    reset_n_i : in std_ulogic;

    in_i : in nsl_fixed_point.stream.master_t;
    out_o : out nsl_fixed_point.stream.master_t
    );
end entity;

architecture beh of complex_mixer is

  constant x_c : q_config_t := in_c.format;
  constant c_c : positive := out_c.channels;
  constant p_c : positive := out_c.samples_per_beat;

  function b_format return q_config_t is
  begin
    if conjugate_c then
      return neg_config(x_c);
    end if;
    return x_c;
  end function;

  constant b_c : q_config_t := b_format;
  constant prod_c : q_config_t := complex_mul_config(x_c, b_c);

  -- Sample s of channel c at index s * c_c + c
  type regs_t is
  record
    p_valid : boolean;
    p : q_complex_vector(0 to p_c * c_c - 1);
    y_valid : boolean;
    y : q_complex_vector(0 to p_c * c_c - 1);
  end record;

  signal r, rin : regs_t;

begin

  assert in_c.is_complex and out_c.is_complex
    report "complex_mixer: streams must carry complex samples"
    severity failure;
  assert in_c.channels = 2 * c_c and in_c.samples_per_beat = p_c
    report "complex_mixer: input must have twice the channels of the output, the same samples per beat"
    severity failure;
  assert not in_c.stream.has_ready and not out_c.stream.has_ready
    report "complex_mixer: streams must not have ready"
    severity failure;
  assert in_c.user = 0 and in_c.lane_user = 0 and out_c.user = 0 and out_c.lane_user = 0
    report "complex_mixer: streams must not carry sideband"
    severity failure;

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;
    if reset_n_i = '0' then
      r.p_valid <= false;
      r.y_valid <= false;
    end if;
  end process;

  transition: process(r, in_i) is
    variable a, b : q_complex_t;
  begin
    rin <= r;

    rin.p_valid <= is_valid(in_c, in_i);
    if is_valid(in_c, in_i) then
      for s in 0 to p_c - 1
      loop
        for c in 0 to c_c - 1
        loop
          a := complex_sample(in_c, in_i, c, s);
          b := complex_sample(in_c, in_i, c_c + c, s);
          if conjugate_c then
            b := conj(b_c, x_c, b);
          end if;
          rin.p(s * c_c + c) <= mul(prod_c, x_c, a, b_c, b, impl_c);
        end loop;
      end loop;
    end if;

    rin.y_valid <= r.p_valid;
    if r.p_valid then
      for i in r.p'range
      loop
        rin.y(i) <= resize(out_c.format, prod_c, r.p(i));
      end loop;
    end if;
  end process;

  out_o <= transfer(out_c, r.y, valid => r.y_valid);

end architecture;
