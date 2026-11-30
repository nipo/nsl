library ieee;
use ieee.std_logic_1164.all;

library nsl_logic;

-- One width pair, both directions. A PRBS bit stream is cut into
-- words fed to gearbox_widen (narrow_width_c to wide_width_c) and to
-- gearbox_narrow (wide_width_c to narrow_width_c); each output is
-- compared, bit for bit, with its own copy of the stream.
--
-- With gaps_c, input words are withheld following a fixed pattern;
-- without, the bench also checks the throughput the contracts state:
-- gearbox_narrow outputs a word every cycle once started, and
-- gearbox_widen never leaves more than ceil(wide / narrow) - 1 cycles
-- between two output words.
--
-- Inputs are driven and outputs sampled on the falling edge.
entity tb_case is
  generic(
    narrow_width_c : positive;
    wide_width_c : positive;
    gaps_c : boolean;
    word_count_c : positive := 200
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;
    done_o : out std_ulogic
    );
end entity;

architecture beh of tb_case is

  subtype lfsr_t is std_ulogic_vector(15 downto 0);
  constant seed_c : lfsr_t := x"ace1";
  constant cycle_max_c : natural := 4 * word_count_c * wide_width_c + 100;

  -- x^16 + x^14 + x^13 + x^11 + 1, Fibonacci form
  procedure lfsr_bit(variable state : inout lfsr_t; variable b : out std_ulogic) is
    variable fb : std_ulogic;
  begin
    b := state(0);
    fb := state(0) xor state(2) xor state(3) xor state(5);
    state := fb & state(15 downto 1);
  end procedure;

  function gap(n : natural) return boolean is
  begin
    return gaps_c and (n mod 7 = 3 or n mod 5 = 1);
  end function;

  signal w_in, n_out : std_ulogic_vector(0 to narrow_width_c - 1);
  signal w_out, n_in : std_ulogic_vector(0 to wide_width_c - 1);
  signal w_in_valid, w_out_valid : std_ulogic;
  signal n_in_valid, n_in_ready, n_out_valid : std_ulogic;
  signal w_done, n_done : std_ulogic := '0';

begin

  done_o <= w_done and n_done;

  widen: nsl_logic.gearbox.gearbox_widen
    generic map(
      input_width_c => narrow_width_c,
      output_width_c => wide_width_c
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_i,
      in_i => w_in,
      in_valid_i => w_in_valid,
      out_o => w_out,
      out_valid_o => w_out_valid
      );

  narrow: nsl_logic.gearbox.gearbox_narrow
    generic map(
      input_width_c => wide_width_c,
      output_width_c => narrow_width_c
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_i,
      in_i => n_in,
      in_valid_i => n_in_valid,
      in_ready_o => n_in_ready,
      out_o => n_out,
      out_valid_o => n_out_valid
      );

  widen_bench: process
    variable src, ref : lfsr_t := seed_c;
    variable b : std_ulogic;
    variable cycle, received, idle : natural := 0;
    variable started : boolean := false;
    constant idle_max_c : natural := (wide_width_c + narrow_width_c - 1) / narrow_width_c - 1;
  begin
    w_in_valid <= '0';
    w_in <= (others => '-');
    wait until reset_n_i = '1';

    while received < word_count_c
    loop
      wait until falling_edge(clock_i);

      if w_out_valid = '1' then
        for i in w_out'range
        loop
          lfsr_bit(ref, b);
          assert w_out(i) = b
            report "widen " & integer'image(narrow_width_c) & "->" & integer'image(wide_width_c)
            & ": word " & integer'image(received) & " bit " & integer'image(i) & " mismatch"
            severity failure;
        end loop;
        received := received + 1;
        started := true;
        idle := 0;
      elsif started and not gaps_c then
        idle := idle + 1;
        assert idle <= idle_max_c
          report "widen " & integer'image(narrow_width_c) & "->" & integer'image(wide_width_c)
          & ": " & integer'image(idle) & " cycles without output on continuous input"
          severity failure;
      end if;

      if gap(cycle) then
        w_in_valid <= '0';
        w_in <= (others => '-');
      else
        w_in_valid <= '1';
        for i in w_in'range
        loop
          lfsr_bit(src, b);
          w_in(i) <= b;
        end loop;
      end if;

      cycle := cycle + 1;
      assert cycle < cycle_max_c
        report "widen " & integer'image(narrow_width_c) & "->" & integer'image(wide_width_c)
        & ": timeout"
        severity failure;
    end loop;

    w_done <= '1';
    wait;
  end process;

  narrow_bench: process
    variable src, ref : lfsr_t := seed_c;
    variable b : std_ulogic;
    variable cycle, received : natural := 0;
    variable started, offered, taken : boolean := false;
    variable word : std_ulogic_vector(0 to wide_width_c - 1);
  begin
    n_in_valid <= '0';
    n_in <= (others => '-');
    wait until reset_n_i = '1';

    for i in word'range
    loop
      lfsr_bit(src, b);
      word(i) := b;
    end loop;

    while received < word_count_c
    loop
      wait until falling_edge(clock_i);

      -- The offer of the previous half period met the rising edge
      -- with the ready sampled then: in_ready_o only moves on edges.
      if taken then
        for i in word'range
        loop
          lfsr_bit(src, b);
          word(i) := b;
        end loop;
      end if;

      if n_out_valid = '1' then
        for i in n_out'range
        loop
          lfsr_bit(ref, b);
          assert n_out(i) = b
            report "narrow " & integer'image(wide_width_c) & "->" & integer'image(narrow_width_c)
            & ": word " & integer'image(received) & " bit " & integer'image(i) & " mismatch"
            severity failure;
        end loop;
        received := received + 1;
        started := true;
      else
        assert not (started and not gaps_c)
          report "narrow " & integer'image(wide_width_c) & "->" & integer'image(narrow_width_c)
          & ": output stalled on continuous input"
          severity failure;
      end if;

      offered := not gap(cycle);
      if offered then
        n_in_valid <= '1';
        n_in <= word;
      else
        n_in_valid <= '0';
        n_in <= (others => '-');
      end if;
      taken := offered and n_in_ready = '1';

      cycle := cycle + 1;
      assert cycle < cycle_max_c
        report "narrow " & integer'image(wide_width_c) & "->" & integer'image(narrow_width_c)
        & ": timeout"
        severity failure;
    end loop;

    n_done <= '1';
    wait;
  end process;

end architecture;

library ieee;
use ieee.std_logic_1164.all;

library nsl_simulation;

entity tb is
end entity;

architecture beh of tb is

  type case_t is
  record
    narrow, wide : positive;
    gaps : boolean;
  end record;

  type case_vector is array (natural range <>) of case_t;

  constant cases_c : case_vector := (
    (8, 10, false),
    (8, 10, true),
    (3, 10, false),
    (3, 10, true),
    (10, 10, false),
    (1, 7, false),
    (5, 16, true),
    (7, 8, false)
    );

  signal clock, reset_n : std_ulogic;
  signal done : std_ulogic_vector(0 to cases_c'length - 1);

begin

  cases: for i in cases_c'range
  generate
    c: entity work.tb_case
      generic map(
        narrow_width_c => cases_c(i).narrow,
        wide_width_c => cases_c(i).wide,
        gaps_c => cases_c(i).gaps
        )
      port map(
        clock_i => clock,
        reset_n_i => reset_n,
        done_o => done(i)
        );
  end generate;

  driver: nsl_simulation.driver.simulation_driver
    generic map(
      clock_count => 1,
      reset_count => 1,
      done_count => done'length
      )
    port map(
      clock_period(0) => 10 ns,
      reset_duration(0) => 25 ns,
      reset_n_o(0) => reset_n,
      clock_o(0) => clock,
      done_i => done
      );

end architecture;
