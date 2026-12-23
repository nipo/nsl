library ieee;
use ieee.std_logic_1164.all;

package bench is

  component decoupler_bench is
    generic(
      cycle_count_c : positive
      );
    port(
      clock_i : in std_ulogic;
      done_o : out std_ulogic_vector(0 to 1)
      );
  end component;

end package;

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

library nsl_amba, nsl_data, nsl_simulation, nsl_isolation;
use nsl_amba.axi4_stream.all;
use nsl_data.endian.all;
use nsl_simulation.assertions.all;
use nsl_simulation.logging.all;

-- A numbered stream goes through gate, region (a register slice), gate.
-- Region is decoupled at random times. Whenever its reset is asserted,
-- region offers junk beats and accepts all it is given, as a partition
-- under reconfiguration could.
entity decoupler_bench is
  generic(
    cycle_count_c : positive
    );
  port(
    clock_i : in std_ulogic;
    done_o : out std_ulogic_vector(0 to 1)
    );
end entity;

architecture beh of decoupler_bench is

  constant cfg_c : config_t := config(2, user => 3, id => 2, dest => 1,
                                      keep => true, strobe => true, last => true);
  constant no_ready_cfg_c : config_t := config(2, ready => false);
  constant elements_c : string := "idskoul";
  constant beat_count_c : natural := 20000;
  constant cut_count_c : natural := 300;
  -- Depth of axi4_stream_slice
  constant region_depth_c : natural := 3;

  function beat(index : natural) return master_t
  is
    constant v : unsigned(15 downto 0) := to_unsigned(index, 16);
  begin
    return transfer(cfg_c,
                    bytes => to_le(v),
                    strobe => std_ulogic_vector(v(1 downto 0)),
                    keep => std_ulogic_vector(v(2 downto 1)),
                    id => std_ulogic_vector(v(3 downto 2)),
                    user => std_ulogic_vector(v(6 downto 4)),
                    dest => std_ulogic_vector(v(7 downto 7)),
                    last => index mod 5 = 4);
  end function;

  signal reset_n_s : std_ulogic := '0';
  signal decouple_s : std_ulogic := '0';
  signal decoupled_s, region_reset_n_s : std_ulogic;

  -- Static side of gates
  signal in_s, out_s : bus_t;
  -- Region side of gates
  signal region_in_s, region_out_s : bus_t;
  -- Actual logic in the region
  signal slice_in_s, slice_out_s : bus_t;

  signal no_ready_in_s, no_ready_out_s : bus_t;

  signal cuts_done_s : boolean := false;

  -- Plain signals out of the region: they change on every cycle, reset
  -- or not, as junk would. Rest values: given ascending, mixed bits.
  constant flags_rest_c : std_ulogic_vector(0 to 3) := "0110";
  signal region_flags_s, flags_s : std_ulogic_vector(3 downto 0);
  signal region_irq_n_s, irq_n_s : std_ulogic;

begin

  reset_and_cuts: process
    variable seed1 : positive := 42;
    variable seed2 : positive := cycle_count_c;

    procedure cycles(low, high : natural)
    is
      variable u : real;
    begin
      uniform(seed1, seed2, u);
      for i in 1 to low + integer(floor(u * real(high - low + 1)))
      loop
        wait until falling_edge(clock_i);
      end loop;
    end procedure;
  begin
    reset_n_s <= '0';
    cycles(5, 5);
    reset_n_s <= '1';

    for i in 1 to cut_count_c
    loop
      case i mod 4 is
        -- Anywhere in the release sequence of the previous cut
        when 0 => cycles(1, 3 * cycle_count_c);
        when others => cycles(10, 60);
      end case;

      decouple_s <= '1';
      case i mod 3 is
        when 0 => cycles(1, 1);
        when others => cycles(1, 40);
      end case;
      decouple_s <= '0';

      -- Reset during activity
      if i mod 50 = 0 then
        cycles(1, 30);
        reset_n_s <= '0';
        cycles(1, 3);
        reset_n_s <= '1';
      end if;
    end loop;

    cuts_done_s <= true;
    wait;
  end process;

  producer: process
    variable seed1 : positive := 7;
    variable seed2 : positive := 7;
    variable u : real;
  begin
    done_o(0) <= '0';
    in_s.m <= transfer_defaults(cfg_c);
    wait until falling_edge(clock_i);

    for i in 0 to beat_count_c-1
    loop
      -- Last beat has to go through
      if i = beat_count_c-1 and not cuts_done_s then
        assert false report "Cuts must end before traffic" severity failure;
      end if;

      send(cfg_c, clock_i, in_s.s, in_s.m, beat(i));

      uniform(seed1, seed2, u);
      if u < 0.2 then
        wait until falling_edge(clock_i);
      end if;
    end loop;

    done_o(0) <= '1';
    wait;
  end process;

  consumer: process
    variable seed1 : positive := 99;
    variable seed2 : positive := 99;
    variable u : real;
    variable rx : master_t;
    variable index, next_index, lost : natural := 0;
  begin
    done_o(1) <= '0';
    out_s.s <= accept(cfg_c, false);
    wait until falling_edge(clock_i);

    while next_index /= beat_count_c
    loop
      receive(cfg_c, clock_i, out_s.m, out_s.s, rx);

      index := to_integer(from_le(bytes(cfg_c, rx)));
      assert_equal("payload",
                   vector_pack(cfg_c, elements_c, rx),
                   vector_pack(cfg_c, elements_c, beat(index)),
                   failure);
      -- Beats get lost when decoupling, but only the ones stored in
      -- the region. They never get duplicated or reordered.
      assert index >= next_index
        report "Duplicate or reordered beat " & integer'image(index)
        severity failure;
      assert index - next_index <= region_depth_c
        report "Too many beats lost before " & integer'image(index)
        severity failure;
      lost := lost + index - next_index;
      next_index := index + 1;

      uniform(seed1, seed2, u);
      if u < 0.2 then
        wait until falling_edge(clock_i);
        wait until falling_edge(clock_i);
      end if;
    end loop;

    assert lost /= 0
      report "Region was never cut while holding data"
      severity failure;
    log_info("cycle_count=" & integer'image(cycle_count_c)
             & ", beats lost in region: " & integer'image(lost));

    done_o(1) <= '1';
    wait;
  end process;

  -- Check the sequencer and the gates on every cycle. Signals are
  -- stable just before the rising edge.
  monitor: process
    variable reset_cycles, release_cycles, cut_seen, junk_seen, held_seen : natural := 0;
    variable was_requested, was_reset, was_decoupled : boolean := false;
  begin
    wait until rising_edge(clock_i);

    if reset_n_s = '0' then
      assert_equal("decoupled on reset", decoupled_s, '1', failure);
      assert_equal("region reset on reset", region_reset_n_s, '0', failure);
    end if;

    if was_requested then
      assert_equal("decoupled on request", decoupled_s, '1', failure);
      assert_equal("region reset on request", region_reset_n_s, '0', failure);
    end if;

    if decoupled_s = '1' then
      assert_equal("region input valid", region_in_s.m.valid, '0', failure);
      assert_equal("region output ready", region_out_s.s.ready, '0', failure);
      assert_equal("static input ready", in_s.s.ready, '0', failure);
      assert_equal("static output valid", out_s.m.valid, '0', failure);

      if region_out_s.m.valid = '1' and region_in_s.s.ready = '1'
        and out_s.s.ready = '1' then
        junk_seen := junk_seen + 1;
      end if;
      if in_s.m.valid = '1' then
        held_seen := held_seen + 1;
      end if;
    else
      assert_equal("decoupled", decoupled_s, '0', failure);
      assert_equal("region runs when coupled", region_reset_n_s, '1', failure);
      assert_equal("region input valid", region_in_s.m.valid, in_s.m.valid, failure);
      assert_equal("static input ready", in_s.s.ready, region_in_s.s.ready, failure);
      assert_equal("static output valid", out_s.m.valid, region_out_s.m.valid, failure);
      assert_equal("region output ready", region_out_s.s.ready, out_s.s.ready, failure);
    end if;

    assert_equal("no ready: valid", no_ready_out_s.m.valid, not decoupled_s, failure);

    if decoupled_s = '1' then
      assert_equal("flags at rest", flags_s, std_ulogic_vector'("0110"), failure);
      assert_equal("irq_n at rest", irq_n_s, '1', failure);
    else
      assert_equal("flags passed", flags_s, region_flags_s, failure);
      assert_equal("irq_n passed", irq_n_s, region_irq_n_s, failure);
    end if;

    -- Durations
    if region_reset_n_s = '0' then
      reset_cycles := reset_cycles + 1;
      release_cycles := 0;
    else
      if was_reset then
        assert reset_cycles >= cycle_count_c
          report "Region reset too short" severity failure;
      end if;
      reset_cycles := 0;
      if decoupled_s = '1' then
        release_cycles := release_cycles + 1;
      elsif was_decoupled then
        assert_equal("release cycles", release_cycles, cycle_count_c, failure);
        cut_seen := cut_seen + 1;
      end if;
    end if;

    was_requested := decouple_s = '1' and reset_n_s = '1';
    was_reset := region_reset_n_s = '0';
    was_decoupled := decoupled_s = '1';

    if cuts_done_s and decoupled_s = '0' and held_seen /= 0 then
      assert cut_seen > cut_count_c / 2 and junk_seen > cut_count_c
        report "Too few events" severity failure;
      log_info("cycle_count=" & integer'image(cycle_count_c)
               & ", cuts: " & integer'image(cut_seen)
               & ", junk cycles: " & integer'image(junk_seen)
               & ", input held cycles: " & integer'image(held_seen));
      held_seen := 0;
    end if;
  end process;

  sequencer: nsl_isolation.decoupler.decoupler_sequencer
    generic map(
      cycle_count_c => cycle_count_c
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_s,
      decouple_i => decouple_s,
      decoupled_o => decoupled_s,
      region_reset_n_o => region_reset_n_s
      );

  in_gate: nsl_isolation.decoupler.axi4_stream_decoupler
    generic map(
      config_c => cfg_c
      )
    port map(
      decouple_i => decoupled_s,
      in_i => in_s.m,
      in_o => in_s.s,
      out_o => region_in_s.m,
      out_i => region_in_s.s
      );

  out_gate: nsl_isolation.decoupler.axi4_stream_decoupler
    generic map(
      config_c => cfg_c
      )
    port map(
      decouple_i => decoupled_s,
      in_i => region_out_s.m,
      in_o => region_out_s.s,
      out_o => out_s.m,
      out_i => out_s.s
      );

  no_ready_in_s.m <= transfer(no_ready_cfg_c, bytes => to_le(unsigned'(x"cafe")));
  no_ready_out_s.s <= accept(no_ready_cfg_c, true);

  no_ready_gate: nsl_isolation.decoupler.axi4_stream_decoupler
    generic map(
      config_c => no_ready_cfg_c
      )
    port map(
      decouple_i => decoupled_s,
      in_i => no_ready_in_s.m,
      in_o => no_ready_in_s.s,
      out_o => no_ready_out_s.m,
      out_i => no_ready_out_s.s
      );

  region: nsl_amba.stream_fifo.axi4_stream_slice
    generic map(
      config_c => cfg_c
      )
    port map(
      clock_i => clock_i,
      reset_n_i => region_reset_n_s,
      in_i => slice_in_s.m,
      in_o => slice_in_s.s,
      out_o => slice_out_s.m,
      out_i => slice_out_s.s
      );

  slice_in_s.m <= region_in_s.m;
  slice_out_s.s <= region_out_s.s;
  region_in_s.s <= slice_in_s.s when region_reset_n_s = '1' else accept(cfg_c, true);
  region_out_s.m <= slice_out_s.m when region_reset_n_s = '1'
                    else transfer(cfg_c, beat(0), force_last => true, last => true);

  region_signals: process(clock_i) is
    variable count : unsigned(4 downto 0) := (others => '0');
  begin
    if rising_edge(clock_i) then
      count := count + 1;
    end if;
    region_flags_s <= std_ulogic_vector(count(3 downto 0));
    region_irq_n_s <= count(4);
  end process;

  flags_gate: nsl_isolation.decoupler.signal_decoupler
    generic map(
      rest_c => flags_rest_c
      )
    port map(
      decouple_i => decoupled_s,
      value_i => region_flags_s,
      value_o => flags_s
      );

  irq_gate: nsl_isolation.decoupler.signal_decoupler
    generic map(
      rest_c => "1"
      )
    port map(
      decouple_i => decoupled_s,
      value_i(0) => region_irq_n_s,
      value_o(0) => irq_n_s
      );

end architecture;
