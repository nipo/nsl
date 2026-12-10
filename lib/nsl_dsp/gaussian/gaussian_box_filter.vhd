library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_math, nsl_dsp, nsl_fixed_point;
use nsl_fixed_point.stream.all;

-- Gaussian is approximated using successive box filters.  This works
-- because a box filter is a crude approximation of a gaussian, and
-- composition of multiple gaussians is a gaussian.
--
-- Composing multiple box filters while doubling their length each
-- time gets closer to the actual gaussian response.
--
-- Main idea comes from discussions in
-- https://dsp.stackexchange.com/questions/31483
entity gaussian_box_filter is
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

architecture beh of gaussian_box_filter is

  constant w_c : integer := nsl_math.arith.max(0, integer(((real(symbol_sample_count_c) / bt_c) + 0.5) / 4.0));
  constant count_c : integer := nsl_math.arith.max(nsl_math.arith.log2(w_c + 1), 1);
  -- Bit i set: a box of 2 ** (i + 1) samples
  constant mask_c : unsigned(count_c - 1 downto 0) := to_unsigned(w_c, count_c);
  constant mid_c : q_stream_config_t := nsl_dsp.gaussian.stage_config(in_c, out_c);

  function first_box return integer
  is
  begin
    for i in 0 to count_c - 1
    loop
      if mask_c(i) = '1' then
        return i;
      end if;
    end loop;
    return count_c;
  end function;

  function last_box return integer
  is
  begin
    for i in count_c - 1 downto 0
    loop
      if mask_c(i) = '1' then
        return i;
      end if;
    end loop;
    return -1;
  end function;

  constant first_c : integer := first_box;
  constant last_c : integer := last_box;

  -- Stream entering position i
  function link_config(i : natural) return q_stream_config_t
  is
  begin
    if i <= first_c then
      return in_c;
    elsif i > last_c then
      return out_c;
    end if;
    return mid_c;
  end function;

  signal link_m : master_vector(0 to count_c);
  signal link_s : slave_vector(0 to count_c);

begin

  assert w_c >= 1
    report "gaussian_box_filter: symbols are too short for any box"
    severity failure;

  link_m(0) <= in_i;
  in_o <= link_s(0);
  out_o <= link_m(count_c);
  link_s(count_c) <= out_i;

  stages: for i in 0 to count_c - 1
  generate
    has_box: if mask_c(i) = '1'
    generate
      box: nsl_dsp.box.box_filter
        generic map(
          in_c => link_config(i),
          out_c => link_config(i + 1),
          count_l2_c => i + 1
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

    no_box: if mask_c(i) = '0'
    generate
      link_m(i + 1) <= link_m(i);
      link_s(i) <= link_s(i + 1);
    end generate;
  end generate;

end architecture;
