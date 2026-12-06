library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

library nsl_math;
use nsl_math.fixed.all;
use nsl_math.real_ext.all;

entity fir_decimator_sfixed is
  generic(
    coefs_c : nsl_math.real_ext.real_vector;
    coef_right_c : integer;
    decimation_c : positive := 1
    );
  port(
    clock_i: in std_ulogic;
    reset_n_i : in std_ulogic;

    valid_i : in std_ulogic := '1';
    in_i : in sfixed;

    valid_o : out std_ulogic;
    out_o : out sfixed
    );
end entity;

architecture beh of fir_decimator_sfixed is

  constant taps_c : positive := coefs_c'length;
  constant in_w_c : positive := in_i'length;
  constant out_w_c : positive := out_o'length;

  type int_vector is array (natural range <>) of integer;

  function quantized return int_vector
  is
    variable ret : int_vector(0 to taps_c - 1);
    variable v : real;
    variable k : natural := 0;
  begin
    for i in coefs_c'range
    loop
      v := coefs_c(i) * 2.0 ** (-coef_right_c);
      if v >= 0.0 then
        ret(k) := integer(floor(v + 0.5));
      else
        ret(k) := -integer(floor(-v + 0.5));
      end if;
      k := k + 1;
    end loop;
    return ret;
  end function;

  constant hq_c : int_vector(0 to taps_c - 1) := quantized;

  function coef_width return positive
  is
    variable w : positive := 2;
  begin
    for k in hq_c'range
    loop
      while hq_c(k) >= 2 ** (w - 1) or hq_c(k) < -2 ** (w - 1)
      loop
        w := w + 1;
      end loop;
    end loop;
    return w;
  end function;

  constant coef_w_c : positive := coef_width;
  -- Enough for every product and their sum.
  constant acc_w_c : positive
    := in_w_c + coef_w_c + nsl_math.arith.log2(taps_c) + 1;
  -- Weight of the accumulator's LSB against out_o's.
  constant shift_c : integer := out_o'right - (in_i'right + coef_right_c);

  subtype sample_t is signed(in_w_c - 1 downto 0);
  type sample_vector is array (natural range <>) of sample_t;

  type regs_t is
  record
    delay : sample_vector(1 to taps_c - 1);
    phase : natural range 0 to decimation_c - 1;
    valid : std_ulogic;
    y : signed(out_w_c - 1 downto 0);
  end record;

  signal r, rin : regs_t;

  function scaled(acc : signed) return signed
  is
    variable wide : signed(acc_w_c + out_w_c + abs(shift_c) - 1 downto 0);
    variable max_c, min_c : signed(out_w_c - 1 downto 0);
  begin
    max_c := (others => '1');
    max_c(out_w_c - 1) := '0';
    min_c := not max_c;
    wide := resize(acc, wide'length);
    if shift_c >= 0 then
      wide := shift_right(wide, shift_c);
    else
      wide := shift_left(wide, -shift_c);
    end if;
    if wide > resize(max_c, wide'length) then
      return max_c;
    elsif wide < resize(min_c, wide'length) then
      return min_c;
    end if;
    return resize(wide, out_w_c);
  end function;

begin

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;
    if reset_n_i = '0' then
      r.delay <= (others => (others => '0'));
      r.phase <= 0;
      r.valid <= '0';
      r.y <= (others => '0');
    end if;
  end process;

  transition: process(r, valid_i, in_i) is
    variable x : sample_t;
    variable acc : signed(acc_w_c - 1 downto 0);
  begin
    rin <= r;
    rin.valid <= '0';

    if valid_i = '1' then
      x := to_signed(in_i);
      for k in r.delay'range
      loop
        if k = 1 then
          rin.delay(k) <= x;
        else
          rin.delay(k) <= r.delay(k - 1);
        end if;
      end loop;

      if r.phase = decimation_c - 1 then
        rin.phase <= 0;
        acc := resize(x * to_signed(hq_c(0), coef_w_c), acc_w_c);
        for k in 1 to taps_c - 1
        loop
          acc := acc + resize(r.delay(k) * to_signed(hq_c(k), coef_w_c),
                              acc_w_c);
        end loop;
        rin.y <= scaled(acc);
        rin.valid <= '1';
      else
        rin.phase <= r.phase + 1;
      end if;
    end if;
  end process;

  valid_o <= r.valid;
  out_o <= to_sfixed(r.y);

end architecture;
