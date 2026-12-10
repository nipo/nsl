library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_math, nsl_fixed_point, nsl_signal_generator;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;

entity sinus_stream_table_interpolated is
  generic (
    in_c : nsl_fixed_point.stream.q_stream_config_t;
    out_c : nsl_fixed_point.stream.q_stream_config_t;
    scale_c : real := 1.0;
    lookup_bits_c : positive := 9;
    table_bits_c : positive := 16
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

architecture beh of sinus_stream_table_interpolated is

  constant y_c : q_config_t := out_c.format;
  constant x_c : q_config_t := nsl_signal_generator.sinus.turn_config(in_c.format);
  -- Table entries cover a full turn with 2 ** step_l2_c steps, entry k
  -- being the sinus at (k + 1/2) steps.
  constant step_l2_c : positive := lookup_bits_c + 2;
  -- Angle where interpolation starts: x + lsb / 2 - step / 2, in
  -- steps, as an entry k and a fraction f.
  constant e_c : q_config_t := q_config(
    -1, nsl_math.arith.min(x_c.lsb - 1, -step_l2_c - 1), false,
    Q_ROUND_TRUNCATE, Q_OVERFLOW_WRAP);
  constant e_offset_c : real := 2.0 ** (x_c.lsb - 1) - 2.0 ** (-step_l2_c - 1);
  constant f_c : q_config_t := q_config(-1, e_c.lsb + step_l2_c, false,
                                        Q_ROUND_TRUNCATE, Q_OVERFLOW_WRAP);
  subtype entry_t is unsigned(step_l2_c - 1 downto 0);
  subtype address_t is unsigned(lookup_bits_c - 1 downto 0);

  constant magnitude_c : q_config_t := q_config(
    y_c.msb - 1, y_c.msb - table_bits_c, false, y_c.round, Q_OVERFLOW_SATURATE);
  -- Arithmetic below is exact
  constant point_c : q_config_t := q_config(
    y_c.msb, magnitude_c.lsb, true, Q_ROUND_TRUNCATE, Q_OVERFLOW_WRAP);
  constant d_c : q_config_t := with_overflow(sub_config(point_c, point_c), Q_OVERFLOW_WRAP);
  constant p_c : q_config_t := with_overflow(mul_config(d_c, f_c), Q_OVERFLOW_WRAP);
  constant sum_c : q_config_t := with_overflow(add_config(point_c, p_c), Q_OVERFLOW_WRAP);

  function wrap_offset return real
  is
  begin
    if e_offset_c < 0.0 then
      return e_offset_c + 1.0;
    end if;
    return e_offset_c;
  end function;

  type regs_t is
  record
    s1_valid, s2_valid, s3_valid, s4_valid, y_valid : boolean;
    s1_entry : entry_t;
    s1_f, s2_f, s3_f : q_t;
    s2_a_negate, s2_b_negate : boolean;
    s3_a, s4_a : q_t;
    s3_d : q_t;
    s4_p : q_t;
    y : q_t;
  end record;

  signal r, rin : regs_t;
  signal enable_s : boolean;
  signal read_s : std_ulogic;
  signal a_address_s, b_address_s : address_t;
  signal a_negate_s, b_negate_s : boolean;
  signal a_magnitude_s, b_magnitude_s : q_t;

  procedure fold(entry : in entry_t;
                 address : out address_t;
                 negate : out boolean)
  is
  begin
    if entry(step_l2_c - 2) = '1' then
      address := not entry(address_t'range);
    else
      address := entry(address_t'range);
    end if;
    negate := entry(step_l2_c - 1) = '1';
  end procedure;

begin

  assert in_c.lanes = 1 and out_c.lanes = 1
    report "sinus_stream_table_interpolated: streams must have a single lane"
    severity failure;
  assert in_c.stream.has_ready or not out_c.stream.has_ready
    report "sinus_stream_table_interpolated: an input stream without ready needs an output stream without ready"
    severity failure;
  assert in_c.format.msb >= -1
    report "sinus_stream_table_interpolated: angle must span from 2^-1"
    severity failure;
  assert y_c.is_signed
    report "sinus_stream_table_interpolated: result must be signed"
    severity failure;

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;
    if reset_n_i = '0' then
      r.s1_valid <= false;
      r.s2_valid <= false;
      r.s3_valid <= false;
      r.s4_valid <= false;
      r.y_valid <= false;
    end if;
  end process;

  enable_s <= not r.y_valid or is_ready(out_c, out_i);

  lookup: process(r) is
    variable address : address_t;
    variable negate : boolean;
  begin
    fold(r.s1_entry, address, negate);
    a_address_s <= address;
    a_negate_s <= negate;
    fold(r.s1_entry + 1, address, negate);
    b_address_s <= address;
    b_negate_s <= negate;
  end process;

  transition: process(r, in_i, enable_s, a_negate_s, b_negate_s,
                      a_magnitude_s, b_magnitude_s) is
    variable e : q_t;
    variable bits : std_ulogic_vector(width(e_c) - 1 downto 0);
    variable a, b : q_t;
  begin
    rin <= r;

    if enable_s then
      rin.s1_valid <= is_valid(in_c, in_i);
      if is_valid(in_c, in_i) then
        e := add(e_c, e_c, resize(e_c, in_c.format, sample(in_c, in_i)), wrap_offset);
        bits := to_suv(e_c, e);
        rin.s1_entry <= unsigned(bits(bits'left downto bits'left - step_l2_c + 1));
        rin.s1_f <= from_suv(f_c, bits(bits'left - step_l2_c downto 0));
      end if;

      rin.s2_valid <= r.s1_valid;
      rin.s2_f <= r.s1_f;
      rin.s2_a_negate <= a_negate_s;
      rin.s2_b_negate <= b_negate_s;

      rin.s3_valid <= r.s2_valid;
      if r.s2_valid then
        if r.s2_a_negate then
          a := neg(point_c, magnitude_c, a_magnitude_s);
        else
          a := resize(point_c, magnitude_c, a_magnitude_s);
        end if;
        if r.s2_b_negate then
          b := neg(point_c, magnitude_c, b_magnitude_s);
        else
          b := resize(point_c, magnitude_c, b_magnitude_s);
        end if;
        rin.s3_a <= a;
        rin.s3_d <= sub(d_c, point_c, b, point_c, a);
        rin.s3_f <= r.s2_f;
      end if;

      rin.s4_valid <= r.s3_valid;
      if r.s3_valid then
        rin.s4_a <= r.s3_a;
        rin.s4_p <= mul(p_c, d_c, r.s3_d, f_c, r.s3_f);
      end if;

      rin.y_valid <= r.s4_valid;
      if r.s4_valid then
        rin.y <= resize(y_c, sum_c, add(sum_c, point_c, r.s4_a, p_c, r.s4_p));
      end if;
    end if;
  end process;

  read_s <= '1' when enable_s and r.s1_valid else '0';

  storage: nsl_fixed_point.rom.q_rom_2p
    generic map(
      format_c => magnitude_c,
      values_c => nsl_signal_generator.sinus.quarter_sinus(lookup_bits_c, scale_c)
      )
    port map(
      clock_i => clock_i,

      a_read_i => read_s,
      a_address_i => a_address_s,
      a_value_o => a_magnitude_s,

      b_read_i => read_s,
      b_address_i => b_address_s,
      b_value_o => b_magnitude_s
      );

  in_o <= accept(in_c, enable_s);
  out_o <= transfer(out_c, r.y, valid => r.y_valid);

end architecture;
