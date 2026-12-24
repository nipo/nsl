library ieee;
use ieee.std_logic_1164.all;

package bench is

  component decoupler_bench is
    generic(
      name_c : string;
      cycle_count_c : positive;
      timeout_cycles_c : natural;
      -- The region acknowledges shutdown
      ack_c : boolean;
      -- Probability for the consumer to stall a cycle
      stall_c : real;
      -- Expectations
      lossless_c : boolean;
      truncations_c : boolean
      );
    port(
      clock_i : in std_ulogic;
      done_o : out std_ulogic_vector(0 to 2)
      );
  end component;

end package;

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

library nsl_amba, nsl_data, nsl_simulation, nsl_isolation, nsl_logic;
use nsl_amba.axi4_stream.all;
use nsl_data.bytestream.all;
use nsl_data.endian.all;
use nsl_simulation.assertions.all;
use nsl_simulation.logging.all;
use nsl_logic.bool.all;

-- Packets go from producer, through a gate, a region, a gate, to a
-- consumer. The region is a store-and-forward copy: it takes a whole
-- packet, then sends it. With ack_c, it honours shutdown: no new
-- packet once asked, acknowledges when empty. In reset, it offers junk
-- and accepts everything, as a partition under reconfiguration could.
--
-- The region is decoupled at random times. The consumer checks that
-- every packet it gets is a whole one, or the start of one ended by a
-- closing beat (last, no keep) after a forced cut. Packets are never
-- duplicated nor reordered. With lossless_c, none is lost either.
--
-- A stream without last goes from a second producer to a second
-- consumer through a gate of the same region (no logic between): no
-- beat is ever lost, duplicated or reordered.
--
-- At both sides of the region, a beat shown is held until taken, or
-- only withdrawn between packets.
entity decoupler_bench is
  generic(
    name_c : string;
    cycle_count_c : positive;
    timeout_cycles_c : natural;
    ack_c : boolean;
    stall_c : real;
    lossless_c : boolean;
    truncations_c : boolean
    );
  port(
    clock_i : in std_ulogic;
    done_o : out std_ulogic_vector(0 to 2)
    );
end entity;

architecture beh of decoupler_bench is

  constant cfg_c : config_t := config(4, id => 2, dest => 1,
                                      keep => true, strobe => true, last => true);
  constant raw_cfg_c : config_t := config(2);
  constant no_ready_cfg_c : config_t := config(2, ready => false);
  constant elements_c : string := "idsklv";
  constant max_length_c : positive := 12;
  constant cut_count_c : natural := 150;
  constant tail_packets_c : natural := 20;
  constant gates_c : natural := 4;

  -- Packet p, beat i of n: bytes p (16 bits LE), i, n
  function beat(p, i, n : natural) return master_t
  is
    constant pid : unsigned(15 downto 0) := to_unsigned(p, 16);
  begin
    return transfer(cfg_c,
                    bytes => to_le(pid) & to_byte(i) & to_byte(n),
                    id => std_ulogic_vector(pid(1 downto 0)),
                    dest => std_ulogic_vector(pid(2 downto 2)),
                    last => i = n - 1);
  end function;

  function packet_length(p : natural) return positive
  is
  begin
    return 1 + (p * 7 + p / 3) mod max_length_c;
  end function;

  signal reset_n_s : std_ulogic := '0';
  signal decouple_s : std_ulogic := '0';
  signal decoupled_s, region_reset_n_s : std_ulogic;
  signal shutdown_s, gate_decouple_s, force_s : std_ulogic;
  signal ack_s : std_ulogic_vector(0 to 0);
  signal closed_s, truncated_s : std_ulogic_vector(0 to gates_c-1);

  -- Static side of gates
  signal in_s, out_s : bus_t;
  -- Region side of gates
  signal region_in_s, region_out_s : bus_t;
  signal raw_in_s, raw_out_s : bus_t;
  signal no_ready_in_s, no_ready_out_s : bus_t;

  signal cuts_done_s : boolean := false;
  signal last_packet_s : integer := -1;
  signal raw_count_s : integer := -1;

  -- Plain signals out of the region: they change on every cycle, reset
  -- or not, as junk would. Rest values: given ascending, mixed bits.
  constant flags_rest_c : std_ulogic_vector(0 to 3) := "0110";
  signal region_flags_s, flags_s : std_ulogic_vector(3 downto 0);
  signal region_irq_n_s, irq_n_s : std_ulogic;

  signal truncations_s, forced_s : natural := 0;
  -- Resets of everything during traffic: gates lose their state, so
  -- packets may break there
  signal resets_s : natural := 0;

begin

  reset_and_cuts: process
    variable seed1 : positive := 42;
    variable seed2 : positive := cycle_count_c + timeout_cycles_c;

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
        when others => cycles(10, 120);
      end case;

      if i mod 25 = 0 then
        log_info(name_c & ": cut " & integer'image(i));
      end if;
      decouple_s <= '1';
      case i mod 3 is
        when 0 => cycles(1, 1);
        when others => cycles(1, 60);
      end case;
      decouple_s <= '0';

      -- Reset during activity
      if i mod 50 = 0 then
        cycles(1, 30);
        reset_n_s <= '0';
        resets_s <= resets_s + 1;
        cycles(1, 3);
        reset_n_s <= '1';
      end if;
    end loop;

    cuts_done_s <= true;
    log_info(name_c & ": cuts done");
    wait;
  end process;

  producer: process
    variable seed1 : positive := 7;
    variable seed2 : positive := 7;
    variable u : real;
    variable p, tail : natural := 0;
  begin
    in_s.m <= transfer_defaults(cfg_c);
    wait until falling_edge(clock_i);

    loop
      for i in 0 to packet_length(p) - 1
      loop
        send(cfg_c, clock_i, in_s.s, in_s.m, beat(p, i, packet_length(p)));
        uniform(seed1, seed2, u);
        if u < 0.2 then
          wait until falling_edge(clock_i);
        end if;
      end loop;

      if cuts_done_s then
        tail := tail + 1;
        if tail = tail_packets_c then
          last_packet_s <= p;
          exit;
        end if;
      end if;
      p := p + 1;
    end loop;

    wait;
  end process;

  consumer: process
    variable seed1 : positive := 99;
    variable seed2 : positive := 99;
    variable u : real;
    variable rx : master_t;
    variable p, i, n, prev_p : integer := -1;
    variable in_packet : boolean := false;
    variable lost, truncated, whole, broken, resets, expected : natural := 0;
    variable done : boolean := false;
  begin
    done_o(0) <= '0';
    out_s.s <= accept(cfg_c, false);
    wait until falling_edge(clock_i);

    while not done
    loop
      receive(cfg_c, clock_i, out_s.m, out_s.s, rx);

      if keep(cfg_c, rx) = "0000" then
        -- Closing beat of a cut packet
        assert in_packet report name_c & ": closing beat outside of a packet"
          severity failure;
        assert is_last(cfg_c, rx) report name_c & ": closing beat without last"
          severity failure;
        assert_equal(name_c & ": closing beat id", rx.id, beat(p, 0, 1).id, failure);
        assert_equal(name_c & ": closing beat dest", rx.dest, beat(p, 0, 1).dest, failure);
        truncated := truncated + 1;
        in_packet := false;
        resets := resets_s;
      else
        p := to_integer(from_le(bytes(cfg_c, rx)(0 to 1)));
        i := to_integer(unsigned(bytes(cfg_c, rx)(2)));
        assert_equal(name_c & ": beat",
                     vector_pack(cfg_c, elements_c, rx),
                     vector_pack(cfg_c, elements_c, beat(p, i, packet_length(p))),
                     failure);
        if in_packet and (p /= prev_p or i /= expected) then
          assert resets /= resets_s
            report name_c & ": packet " & integer'image(prev_p) & " broken by packet "
            & integer'image(p) & " beat " & integer'image(i)
            severity failure;
          in_packet := false;
          broken := broken + 1;
        end if;
        if not in_packet and i /= 0 and resets /= resets_s then
          -- The end of a packet the producer resumed after a reset
          broken := broken + 1;
          in_packet := true;
          prev_p := p;
          resets := resets_s;
        end if;
        if not in_packet then
          assert i = 0
            report name_c & ": packet " & integer'image(p) & " starts at beat "
            & integer'image(i)
            severity failure;
          assert p > prev_p
            report name_c & ": packet " & integer'image(p) & " after "
            & integer'image(prev_p)
            severity failure;
          if resets = resets_s then
            lost := lost + p - prev_p - 1;
          end if;
          in_packet := true;
          prev_p := p;
          resets := resets_s;
        end if;
        expected := i + 1;
        if is_last(cfg_c, rx) then
          in_packet := false;
          whole := whole + 1;
          done := p = last_packet_s;
        end if;
      end if;

      uniform(seed1, seed2, u);
      while u < stall_c
      loop
        wait until falling_edge(clock_i);
        uniform(seed1, seed2, u);
      end loop;
    end loop;

    if lossless_c then
      assert lost = 0 and truncated = 0
        report name_c & ": " & integer'image(lost) & " packets lost, "
        & integer'image(truncated) & " truncated"
        severity failure;
    end if;
    if truncations_c then
      assert truncated /= 0 report name_c & ": no packet was ever truncated"
        severity failure;
    else
      assert truncated = 0 report name_c & ": packets truncated" severity failure;
    end if;
    assert broken <= 3 * (resets_s + 1)
      report name_c & ": " & integer'image(broken) & " packets broken for "
      & integer'image(resets_s) & " resets"
      severity failure;
    log_info(name_c & ": packets " & integer'image(whole) & " whole, "
             & integer'image(truncated) & " truncated, "
             & integer'image(lost) & " lost, " & integer'image(broken)
             & " broken by resets, forced cuts "
             & integer'image(forced_s));

    done_o(0) <= '1';
    wait;
  end process;

  region: process(clock_i, region_reset_n_s, shutdown_s) is
    type beats_t is array(0 to max_length_c) of master_t;
    type state_t is (ST_IDLE, ST_RECV, ST_SEND);
    variable state : state_t := ST_IDLE;
    variable buf : beats_t;
    variable count, index : natural := 0;
    variable junk : natural := 0;
  begin
    if region_reset_n_s = '0' then
      state := ST_IDLE;
      count := 0;
      index := 0;
      if rising_edge(clock_i) then
        junk := junk + 1;
      end if;
      region_in_s.s <= accept(cfg_c, true);
      region_out_s.m <= transfer(cfg_c, beat(junk mod 1000, 3, 7), force_last => true,
                                 last => junk mod 3 = 0);
      ack_s(0) <= '0';
    else
      if rising_edge(clock_i) then
        case state is
          when ST_IDLE | ST_RECV =>
            if region_in_s.m.valid = '1' and region_in_s.s.ready = '1' then
              buf(count) := region_in_s.m;
              count := count + 1;
              state := ST_RECV;
              if region_in_s.m.last = '1' or count = buf'length then
                state := ST_SEND;
                index := 0;
              end if;
            end if;
          when ST_SEND =>
            if region_out_s.s.ready = '1' then
              index := index + 1;
              if index = count then
                state := ST_IDLE;
                count := 0;
              end if;
            end if;
        end case;
      end if;

      case state is
        when ST_IDLE =>
          region_in_s.s <= accept(cfg_c, not ack_c or shutdown_s = '0');
          region_out_s.m <= transfer_defaults(cfg_c);
        when ST_RECV =>
          region_in_s.s <= accept(cfg_c, true);
          region_out_s.m <= transfer_defaults(cfg_c);
        when ST_SEND =>
          region_in_s.s <= accept(cfg_c, false);
          region_out_s.m <= buf(index);
      end case;
      ack_s(0) <= to_logic(state = ST_IDLE and shutdown_s = '1');
    end if;
  end process;

  raw_producer: process
    variable seed1 : positive := 3;
    variable seed2 : positive := 5;
    variable u : real;
    variable i : natural := 0;
    variable count : integer := -1;
  begin
    raw_in_s.m <= transfer_defaults(raw_cfg_c);
    wait until falling_edge(clock_i);
    while count < 0 or i < count
    loop
      -- Told before the last beats, so that the consumer knows when to stop
      if count < 0 and cuts_done_s then
        count := i + 100;
        raw_count_s <= count;
      end if;
      send(raw_cfg_c, clock_i, raw_in_s.s, raw_in_s.m,
           transfer(raw_cfg_c, bytes => to_le(to_unsigned(i, 16))));
      i := i + 1;
      uniform(seed1, seed2, u);
      if u < 0.3 then
        wait until falling_edge(clock_i);
      end if;
    end loop;
    wait;
  end process;

  raw_consumer: process
    variable seed1 : positive := 11;
    variable seed2 : positive := 13;
    variable u : real;
    variable rx : master_t;
    variable i : natural := 0;
  begin
    done_o(1) <= '0';
    raw_out_s.s <= accept(raw_cfg_c, false);
    wait until falling_edge(clock_i);
    while raw_count_s < 0 or i /= raw_count_s
    loop
      receive(raw_cfg_c, clock_i, raw_out_s.m, raw_out_s.s, rx);
      assert_equal(name_c & ": raw beat", to_integer(from_le(bytes(raw_cfg_c, rx))),
                   i, failure);
      i := i + 1;
      uniform(seed1, seed2, u);
      if u < stall_c then
        wait until falling_edge(clock_i);
        wait until falling_edge(clock_i);
      end if;
    end loop;
    log_info(name_c & ": raw beats " & integer'image(i) & ", none lost");
    done_o(1) <= '1';
    wait;
  end process;

  -- Check the sequencer and the gates on every cycle. Signals are
  -- stable just before the rising edge.
  monitor: process
    type point_t is record
      shown, in_packet : boolean;
      beat : master_t;
    end record;
    variable static_out, region_in : point_t := (false, false, transfer_defaults(cfg_c));
    variable reset_cycles, release_cycles, cuts, forced : natural := 0;
    variable was_reset, was_decoupled, was_forced : boolean := false;

    -- A beat shown is held until taken, or withdrawn between packets
    procedure check(what : string; variable pt : inout point_t;
                    signal m : master_t; signal s : slave_t)
    is
    begin
      if pt.shown then
        if m.valid = '1' then
          assert_equal(name_c & ": " & what & " held beat",
                       vector_pack(cfg_c, elements_c, m),
                       vector_pack(cfg_c, elements_c, pt.beat),
                       failure);
        else
          assert not pt.in_packet
            report name_c & ": " & what & " beat withdrawn inside a packet"
            severity failure;
        end if;
      end if;
      pt.shown := m.valid = '1' and s.ready = '0';
      pt.beat := m;
      if m.valid = '1' and s.ready = '1' then
        pt.in_packet := m.last = '0';
      end if;
    end procedure;
  begin
    wait until rising_edge(clock_i);

    if reset_n_s = '0' then
      assert_equal(name_c & ": decoupled on reset", decoupled_s, '1', failure);
      assert_equal(name_c & ": region reset on reset", region_reset_n_s, '0', failure);
      static_out := (false, false, transfer_defaults(cfg_c));
      region_in := (false, false, transfer_defaults(cfg_c));
    else
      check("static output", static_out, out_s.m, out_s.s);
      if region_reset_n_s = '1' then
        check("region input", region_in, region_in_s.m, region_in_s.s);
      else
        region_in.shown := false;
        region_in.in_packet := false;
      end if;
    end if;

    if region_reset_n_s = '0' then
      assert_equal(name_c & ": decoupled while region in reset", decoupled_s, '1', failure);
      assert_equal(name_c & ": streams closed or forced while region in reset",
                   gate_decouple_s, '1', failure);
    end if;

    assert_equal(name_c & ": no ready: valid only when open",
                 no_ready_out_s.m.valid, not closed_s(3), failure);

    if decoupled_s = '1' then
      assert_equal(name_c & ": flags at rest", flags_s, std_ulogic_vector'("0110"), failure);
      assert_equal(name_c & ": irq_n at rest", irq_n_s, '1', failure);
    else
      assert_equal(name_c & ": flags passed", flags_s, region_flags_s, failure);
      assert_equal(name_c & ": irq_n passed", irq_n_s, region_irq_n_s, failure);
    end if;

    if force_s = '1' then
      assert_equal(name_c & ": region runs while forcing", region_reset_n_s, '1', failure);
      assert not was_forced report name_c & ": force longer than a cycle" severity failure;
      forced := forced + 1;
      forced_s <= forced;
    end if;
    was_forced := force_s = '1';

    -- Durations
    if region_reset_n_s = '0' then
      reset_cycles := reset_cycles + 1;
      release_cycles := 0;
    else
      if was_reset then
        assert reset_cycles >= cycle_count_c
          report name_c & ": region reset too short" severity failure;
      end if;
      reset_cycles := 0;
      if decoupled_s = '1' then
        release_cycles := release_cycles + 1;
      elsif was_decoupled then
        assert_equal(name_c & ": release cycles", release_cycles, cycle_count_c, failure);
        cuts := cuts + 1;
      end if;
    end if;

    was_reset := region_reset_n_s = '0';
    was_decoupled := decoupled_s = '1';
  end process;

  stats: process
  begin
    done_o(2) <= '0';
    wait until cuts_done_s;
    if timeout_cycles_c /= 0 and not truncations_c then
      assert forced_s = 0
        report name_c & ": " & integer'image(forced_s) & " forced cuts" severity failure;
    end if;
    done_o(2) <= '1';
    wait;
  end process;

  sequencer: nsl_isolation.decoupler.decoupler_sequencer
    generic map(
      cycle_count_c => cycle_count_c,
      timeout_cycles_c => timeout_cycles_c,
      closed_count_c => gates_c,
      ack_count_c => boolean'pos(ack_c)
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_s,
      decouple_i => decouple_s,
      decoupled_o => decoupled_s,
      region_reset_n_o => region_reset_n_s,
      shutdown_o => shutdown_s,
      ack_i => ack_s(0 to boolean'pos(ack_c) - 1),
      decouple_o => gate_decouple_s,
      force_o => force_s,
      closed_i => closed_s
      );

  in_gate: nsl_isolation.decoupler.axi4_stream_decoupler
    generic map(
      config_c => cfg_c,
      in_from_region_c => false
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_s,
      decouple_i => gate_decouple_s,
      force_i => force_s,
      closed_o => closed_s(0),
      truncated_o => truncated_s(0),
      in_i => in_s.m,
      in_o => in_s.s,
      out_o => region_in_s.m,
      out_i => region_in_s.s
      );

  out_gate: nsl_isolation.decoupler.axi4_stream_decoupler
    generic map(
      config_c => cfg_c,
      in_from_region_c => true
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_s,
      decouple_i => gate_decouple_s,
      force_i => force_s,
      closed_o => closed_s(1),
      truncated_o => truncated_s(1),
      in_i => region_out_s.m,
      in_o => region_out_s.s,
      out_o => out_s.m,
      out_i => out_s.s
      );

  raw_gate: nsl_isolation.decoupler.axi4_stream_decoupler
    generic map(
      config_c => raw_cfg_c,
      in_from_region_c => false
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_s,
      decouple_i => gate_decouple_s,
      force_i => force_s,
      closed_o => closed_s(2),
      truncated_o => truncated_s(2),
      in_i => raw_in_s.m,
      in_o => raw_in_s.s,
      out_o => raw_out_s.m,
      out_i => raw_out_s.s
      );

  no_ready_in_s.m <= transfer(no_ready_cfg_c, bytes => to_le(unsigned'(x"cafe")));
  no_ready_out_s.s <= accept(no_ready_cfg_c, true);

  no_ready_gate: nsl_isolation.decoupler.axi4_stream_decoupler
    generic map(
      config_c => no_ready_cfg_c,
      in_from_region_c => false
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_s,
      decouple_i => gate_decouple_s,
      force_i => force_s,
      closed_o => closed_s(3),
      truncated_o => truncated_s(3),
      in_i => no_ready_in_s.m,
      in_o => no_ready_in_s.s,
      out_o => no_ready_out_s.m,
      out_i => no_ready_out_s.s
      );

  -- Truncations reported by gates: only on forced cuts, never by the
  -- stream without last
  truncation_check: process
  begin
    wait until rising_edge(clock_i);
    if truncated_s /= "0000" then
      assert_equal(name_c & ": raw stream truncated", truncated_s(2), '0', failure);
    end if;
  end process;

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
