library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_math, nsl_fixed_point, nsl_signal_generator;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;

entity sinus_stream_table is
  generic (
    in_c : nsl_fixed_point.stream.q_stream_config_t;
    out_c : nsl_fixed_point.stream.q_stream_config_t;
    scale_c : real := 1.0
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

architecture beh of sinus_stream_table is

  constant angle_c : q_config_t := nsl_signal_generator.sinus.turn_config(in_c.format);
  constant angle_w_c : integer := -angle_c.lsb;
  -- Angle bits: half turn, quarter turn, then the table address
  subtype address_t is unsigned(angle_w_c - 3 downto 0);
  constant y_c : q_config_t := out_c.format;
  constant magnitude_c : q_config_t := q_config(
    y_c.msb - 1, y_c.lsb, false, y_c.round, Q_OVERFLOW_SATURATE);

  type regs_t is
  record
    a_valid, b_valid, y_valid : boolean;
    a_address : address_t;
    a_negate, b_negate : boolean;
    y : q_t;
  end record;

  signal r, rin : regs_t;
  signal enable_s : boolean;
  signal read_s : std_ulogic;
  signal magnitude_s : q_t;

begin

  assert in_c.lanes = 1 and out_c.lanes = 1
    report "sinus_stream_table: streams must have a single lane"
    severity failure;
  assert in_c.stream.has_ready or not out_c.stream.has_ready
    report "sinus_stream_table: an input stream without ready needs an output stream without ready"
    severity failure;
  assert in_c.format.msb >= -1 and in_c.format.lsb <= -3
    report "sinus_stream_table: angle must span from 2^-1 to 2^-3 at least"
    severity failure;
  assert y_c.is_signed
    report "sinus_stream_table: result must be signed"
    severity failure;

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;
    if reset_n_i = '0' then
      r.a_valid <= false;
      r.b_valid <= false;
      r.y_valid <= false;
    end if;
  end process;

  enable_s <= not r.y_valid or is_ready(out_c, out_i);

  transition: process(r, in_i, enable_s, magnitude_s) is
    variable bits : std_ulogic_vector(angle_w_c - 1 downto 0);
    variable address : address_t;
  begin
    rin <= r;

    if enable_s then
      rin.a_valid <= is_valid(in_c, in_i);
      if is_valid(in_c, in_i) then
        bits := to_suv(angle_c, resize(angle_c, in_c.format, sample(in_c, in_i)));
        address := unsigned(bits(address_t'range));
        if bits(angle_w_c - 2) = '1' then
          address := not address;
        end if;
        rin.a_address <= address;
        rin.a_negate <= bits(angle_w_c - 1) = '1';
      end if;

      rin.b_valid <= r.a_valid;
      rin.b_negate <= r.a_negate;

      rin.y_valid <= r.b_valid;
      if r.b_valid then
        if r.b_negate then
          rin.y <= neg(y_c, magnitude_c, magnitude_s);
        else
          rin.y <= resize(y_c, magnitude_c, magnitude_s);
        end if;
      end if;
    end if;
  end process;

  read_s <= '1' when enable_s and r.a_valid else '0';

  storage: nsl_fixed_point.rom.q_rom
    generic map(
      format_c => magnitude_c,
      values_c => nsl_signal_generator.sinus.quarter_sinus(address_t'length, scale_c)
      )
    port map(
      clock_i => clock_i,

      read_i => read_s,
      address_i => r.a_address,
      value_o => magnitude_s
      );

  in_o <= accept(in_c, enable_s);
  out_o <= transfer(out_c, r.y, valid => r.y_valid);

end architecture;
