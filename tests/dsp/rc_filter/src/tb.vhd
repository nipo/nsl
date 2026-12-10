library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

library nsl_dsp, nsl_fixed_point;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;

-- One filter on pseudo-random samples with random gaps and, when asked,
-- random backpressure, against a model computed in real arithmetic,
-- which is exact at these widths: every result must come out in order
-- with the model's value.  With a constant tail, the input settles and
-- the last result must be the input itself.
entity chain is
  generic(
    in_c : q_stream_config_t;
    out_c : q_stream_config_t;
    smoothing_l2_c : positive;
    backpressure_c : boolean;
    constant_tail_c : boolean;
    samples_c : positive;
    salt_c : natural
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;
    done_o : out std_ulogic
    );
end entity;

architecture sim of chain is

  function min(a, b : integer) return integer
  is
  begin
    if a < b then
      return a;
    end if;
    return b;
  end function;

  constant x_c : q_config_t := in_c.format;
  constant in_w_c : positive := width(x_c);
  constant y_lsb_c : integer := min(x_c.lsb, out_c.format.lsb) - smoothing_l2_c;
  constant tail_c : natural := samples_c / 2;

  signal in_m, out_m : master_t;
  signal in_s, out_s : slave_t;

  function mix(a, b : natural) return natural
  is
    variable x : unsigned(31 downto 0);
  begin
    x := to_unsigned(a, 32) xor rotate_left(to_unsigned(b + 16#5bd1#, 32), 16);
    x := resize(x * to_unsigned(16#045d9f3b#, 32), 32);
    x := x xor shift_right(x, 16);
    x := resize(x * to_unsigned(16#045d9f3b#, 32), 32);
    x := x xor shift_right(x, 16);
    return to_integer(x(30 downto 0));
  end function;

  -- Sample i, over the whole input range: extremes included.
  function sample(i : natural) return real
  is
    constant span_c : natural := 2 ** in_w_c;
    variable raw : integer;
  begin
    if constant_tail_c and i >= tail_c then
      raw := mix(0, salt_c) mod span_c;
    else
      case mix(i, salt_c + 7) mod 16 is
        when 0 => raw := span_c - 1;
        when 1 => raw := 0;
        when others => raw := mix(i, salt_c) mod span_c;
      end case;
    end if;
    if x_c.is_signed then
      raw := raw - span_c / 2;
    end if;
    return real(raw) * 2.0 ** x_c.lsb;
  end function;

  function truncated(v : real; lsb : integer) return real
  is
  begin
    return floor(v * 2.0 ** (-lsb)) * 2.0 ** lsb;
  end function;

begin

  dut: nsl_dsp.rc.rc_filter
    generic map(
      in_c => in_c,
      out_c => out_c,
      smoothing_l2_c => smoothing_l2_c
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_i,
      in_i => in_m,
      in_o => in_s,
      out_o => out_m,
      out_i => out_s
      );

  stim: process
    variable n, gaps : natural := 0;
  begin
    in_m <= transfer_defaults(in_c);
    wait until reset_n_i = '1';
    while n < samples_c
    loop
      wait until falling_edge(clock_i);
      if mix(n + gaps, salt_c + 3) mod 3 = 0 then
        gaps := gaps + 1;
        in_m <= transfer(in_c, zero(x_c), valid => false);
      else
        in_m <= transfer(in_c, to_q(x_c, sample(n)));
        loop
          wait until rising_edge(clock_i);
          exit when is_ready(in_c, in_s);
        end loop;
        n := n + 1;
      end if;
    end loop;
    wait until falling_edge(clock_i);
    in_m <= transfer(in_c, zero(x_c), valid => false);
    wait;
  end process;

  sink: process
    variable cycle : natural := 0;
  begin
    out_s <= accept(out_c, false);
    wait until reset_n_i = '1';
    loop
      wait until falling_edge(clock_i);
      out_s <= accept(out_c, not backpressure_c or mix(cycle, salt_c + 11) mod 4 /= 0);
      cycle := cycle + 1;
    end loop;
  end process;

  check: process
    variable results : natural := 0;
    variable y : real := 0.0;
    variable want : q_t;
  begin
    done_o <= '0';
    wait until reset_n_i = '1';
    while results < samples_c
    loop
      wait until rising_edge(clock_i);
      if not backpressure_c then
        assert is_ready(in_c, in_s)
          report "input stalled without backpressure"
          severity failure;
      end if;
      if is_taken(out_c, out_m, out_s) then
        y := y - truncated(y * 2.0 ** (-smoothing_l2_c), y_lsb_c)
             + sample(results) * 2.0 ** (-smoothing_l2_c);
        want := to_q(out_c.format, y);
        assert to_suv(out_c.format, sample(out_c, out_m)) = to_suv(out_c.format, want)
          report "result " & integer'image(results) & ": got "
            & to_string(out_c.format, sample(out_c, out_m)) & ", want "
            & to_string(out_c.format, want)
          severity failure;
        results := results + 1;
      end if;
    end loop;

    if constant_tail_c then
      assert to_real(out_c.format, sample(out_c, out_m)) = sample(samples_c - 1)
        report "settled at " & to_string(out_c.format, sample(out_c, out_m))
          & " rather than the input"
        severity failure;
    end if;

    for i in 0 to 20
    loop
      wait until rising_edge(clock_i);
      assert not is_valid(out_c, out_m)
        report "extra result"
        severity failure;
    end loop;
    done_o <= '1';
    wait;
  end process;

end architecture;

library ieee;
use ieee.std_logic_1164.all;

library nsl_simulation, nsl_fixed_point;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;

entity tb is
end entity;

architecture sim of tb is

  signal clock_s, reset_n_s : std_ulogic;
  signal done_s : std_ulogic_vector(0 to 4);

begin

  -- Unsigned, same format both ways, settling back to the input.
  same: entity work.chain
    generic map(
      in_c => q_stream_config(uq(0, -8)),
      out_c => q_stream_config(uq(0, -8)),
      smoothing_l2_c => 3,
      backpressure_c => true, constant_tail_c => true,
      samples_c => 400, salt_c => 1)
    port map(clock_s, reset_n_s, done_s(0));

  -- Signed, settling back to the input.
  signed_settle: entity work.chain
    generic map(
      in_c => q_stream_config(sq(0, -7)),
      out_c => q_stream_config(sq(0, -7)),
      smoothing_l2_c => 4,
      backpressure_c => true, constant_tail_c => true,
      samples_c => 600, salt_c => 2)
    port map(clock_s, reset_n_s, done_s(1));

  -- A finer output exposes the guard bits.
  fine: entity work.chain
    generic map(
      in_c => q_stream_config(sq(0, -7)),
      out_c => q_stream_config(sq(1, -10)),
      smoothing_l2_c => 2,
      backpressure_c => true, constant_tail_c => false,
      samples_c => 300, salt_c => 3)
    port map(clock_s, reset_n_s, done_s(2));

  -- A coarser unsigned output from a signed input, rounded to nearest
  -- and saturating at zero.
  coarse: entity work.chain
    generic map(
      in_c => q_stream_config(sq(0, -11)),
      out_c => q_stream_config(uq(-1, -6, Q_ROUND_HALF_UP, Q_OVERFLOW_SATURATE)),
      smoothing_l2_c => 1,
      backpressure_c => true, constant_tail_c => false,
      samples_c => 300, salt_c => 4)
    port map(clock_s, reset_n_s, done_s(3));

  -- Streams without ready.
  no_ready: entity work.chain
    generic map(
      in_c => q_stream_config(uq(3, 0), ready => false),
      out_c => q_stream_config(uq(3, 0), ready => false),
      smoothing_l2_c => 5,
      backpressure_c => false, constant_tail_c => true,
      samples_c => 600, salt_c => 5)
    port map(clock_s, reset_n_s, done_s(4));

  watchdog: process
  begin
    wait for 1 ms;
    assert false report "timeout" severity failure;
    wait;
  end process;

  simdrv: nsl_simulation.driver.simulation_driver
    generic map(
      clock_count => 1,
      reset_count => 1,
      done_count => done_s'length
      )
    port map(
      clock_period(0) => 10 ns,
      reset_duration => (others => 32 ns),
      clock_o(0) => clock_s,
      reset_n_o(0) => reset_n_s,
      done_i => done_s
      );

end architecture;
