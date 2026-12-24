library ieee;
use ieee.std_logic_1164.all;

library nsl_isolation;

package bench is

  component decoupler_bench is
    generic(
      name_c : string;
      cycle_count_c : positive;
      -- The region acknowledges shutdown, when it is idle
      ack_c : boolean;
      -- With ack_c, the region never acknowledges: every request is
      -- withdrawn after a while, and must have changed nothing
      never_ack_c : boolean;
      -- Probability for a request to be withdrawn early (cancel)
      cancel_c : real;
      in_policy_c, out_policy_c : nsl_isolation.decoupler.stream_policy_t;
      -- Region is a pipeline (output starts before the input packet
      -- ends, no buffer) rather than store-and-forward
      pipelined_c : boolean;
      -- Probability for the consumer to stall a cycle
      stall_c : real;
      -- Expectation
      lossless_c : boolean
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
use nsl_isolation.decoupler.all;

-- Packets go from producer, through a gate, a region, a gate, to a
-- consumer. The region is a store-and-forward copy (it takes a whole
-- packet, then sends it) or a pipeline (output starts before the input
-- packet ends, no buffer). With ack_c, it honours shutdown: no new
-- packet once asked, acknowledges when empty. In reset, it offers junk
-- and accepts everything, as a partition under reconfiguration could.
--
-- The region is decoupled at random times, as a driver would: request,
-- wait for decoupled, release. Some requests are withdrawn before
-- (cancel). The consumer checks that every packet it gets is a whole
-- one: packets are never cut, duplicated nor reordered. With
-- lossless_c, none is lost either. Decoupling never takes long:
-- boundaries always come.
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
    ack_c : boolean;
    never_ack_c : boolean;
    cancel_c : real;
    in_policy_c, out_policy_c : nsl_isolation.decoupler.stream_policy_t;
    pipelined_c : boolean;
    stall_c : real;
    lossless_c : boolean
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
  signal shutdown_s, decouple_in_s, decouple_out_s : std_ulogic;
  signal ack_s : std_ulogic_vector(0 to 0);
  -- in_gate, raw_gate, no_ready_gate
  signal closed_in_s : std_ulogic_vector(0 to 2);
  -- out_gate
  signal closed_out_s : std_ulogic_vector(0 to 0);
  signal cancels_s, completed_s : natural := 0;
  signal region_shutdown_s : std_ulogic;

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

  -- Resets of everything during traffic: gates lose their state, so
  -- packets may break there
  signal resets_s : natural := 0;

begin

  reset_and_cuts: process
    variable seed1 : positive := 42;
    variable seed2 : positive := cycle_count_c + 17;
    variable u : real;
    variable cancels : natural := 0;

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
      uniform(seed1, seed2, u);
      if never_ack_c or u < cancel_c then
        -- Give up after a while: as a driver timing out
        if never_ack_c then
          cycles(50, 300);
        else
          cycles(1, 40);
        end if;
        if decoupled_s = '0' then
          cancels := cancels + 1;
          cancels_s <= cancels;
        end if;
      else
        wait until decoupled_s = '1' for 20 us;
        wait until falling_edge(clock_i);
        cycles(1, 60);
      end if;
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
    variable lost, whole, broken, resets, expected : natural := 0;
    variable done : boolean := false;
  begin
    done_o(0) <= '0';
    out_s.s <= accept(cfg_c, false);
    wait until falling_edge(clock_i);

    while not done
    loop
      receive(cfg_c, clock_i, out_s.m, out_s.s, rx);

      assert keep(cfg_c, rx) /= "0000"
        report name_c & ": empty beat" severity failure;
      if true then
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
      assert lost = 0
        report name_c & ": " & integer'image(lost) & " packets lost"
        severity failure;
    end if;
    assert broken <= 3 * (resets_s + 1)
      report name_c & ": " & integer'image(broken) & " packets broken for "
      & integer'image(resets_s) & " resets"
      severity failure;
    log_info(name_c & ": packets " & integer'image(whole) & " whole, "
             & integer'image(lost) & " lost, " & integer'image(broken)
             & " broken by resets; decouplings " & integer'image(completed_s)
             & ", cancelled " & integer'image(cancels_s));

    done_o(0) <= '1';
    wait;
  end process;

  -- What the region sees of shutdown: a region that never acknowledges
  -- ignores it
  region_shutdown_s <= '0' when never_ack_c else shutdown_s;

  store_and_forward: if not pipelined_c generate
  region: process(clock_i, region_reset_n_s, region_shutdown_s) is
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
          region_in_s.s <= accept(cfg_c, not ack_c or region_shutdown_s = '0');
          region_out_s.m <= transfer_defaults(cfg_c);
        when ST_RECV =>
          region_in_s.s <= accept(cfg_c, true);
          region_out_s.m <= transfer_defaults(cfg_c);
        when ST_SEND =>
          region_in_s.s <= accept(cfg_c, false);
          region_out_s.m <= buf(index);
      end case;
      ack_s(0) <= to_logic(state = ST_IDLE and region_shutdown_s = '1');
    end if;
  end process;
  end generate;

  -- Pipeline of depth_c stages: a beat goes out depth_c cycles after it
  -- came in, the whole pipeline stalls while the output waits.
  pipeline: if pipelined_c generate
    constant depth_c : positive := 3;
    type stages_t is array(0 to depth_c-1) of master_t;
    signal stages : stages_t;
    signal in_packet, stall : boolean;
  begin
    stall <= stages(depth_c-1).valid = '1' and region_out_s.s.ready = '0';

    regs: process(clock_i, region_reset_n_s) is
    begin
      if region_reset_n_s = '0' then
        stages <= (others => transfer_defaults(cfg_c));
        in_packet <= false;
      elsif rising_edge(clock_i) then
        if not stall then
          stages(1 to depth_c-1) <= stages(0 to depth_c-2);
          stages(0) <= transfer_defaults(cfg_c);
          if region_in_s.m.valid = '1' and region_in_s.s.ready = '1' then
            stages(0) <= region_in_s.m;
            in_packet <= region_in_s.m.last = '0';
          end if;
        end if;
      end if;
    end process;

    outputs: process(region_reset_n_s, clock_i, stall, in_packet, region_shutdown_s, stages) is
      variable junk : natural := 0;
      variable empty : boolean;
    begin
      if region_reset_n_s = '0' then
        if rising_edge(clock_i) then
          junk := junk + 1;
        end if;
        region_in_s.s <= accept(cfg_c, true);
        region_out_s.m <= transfer(cfg_c, beat(junk mod 1000, 3, 7), force_last => true,
                                   last => junk mod 3 = 0);
        ack_s(0) <= '0';
      else
        empty := true;
        for i in stages'range loop
          if stages(i).valid = '1' then
            empty := false;
          end if;
        end loop;
        region_in_s.s <= accept(cfg_c, not stall
                                and (in_packet or not ack_c or region_shutdown_s = '0'));
        region_out_s.m <= stages(depth_c-1);
        ack_s(0) <= to_logic(region_shutdown_s = '1' and empty and not in_packet);
      end if;
    end process;
  end generate;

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
    variable reset_cycles, release_cycles, cuts, closing : natural := 0;
    variable was_reset, was_decoupled, reported, never_isolated : boolean := false;
    variable decoupled_total, closing_total, total : natural := 0;
    variable decouple_seen : std_ulogic := '0';

    -- A beat shown is held until taken, or withdrawn between packets
    procedure check(what : string; variable pt : inout point_t;
                    signal m : master_t; signal s : slave_t;
                    strict : boolean := false)
    is
    begin
      if pt.shown then
        assert not strict or m.valid = '1'
          report name_c & ": " & what & " beat withdrawn" severity failure;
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
      check("static output", static_out, out_s.m, out_s.s, strict => true);
      if region_reset_n_s = '1' then
        check("region input", region_in, region_in_s.m, region_in_s.s);
      else
        region_in.shown := false;
        region_in.in_packet := false;
      end if;
    end if;

    if region_reset_n_s = '0' then
      assert_equal(name_c & ": decoupled while region in reset", decoupled_s, '1', failure);
      assert_equal(name_c & ": inputs closed while region in reset",
                   closed_in_s, std_ulogic_vector'("111"), failure);
      assert_equal(name_c & ": output closed while region in reset",
                   closed_out_s, std_ulogic_vector'("1"), failure);
    end if;

    -- The region is only reset on a request that was not withdrawn
    if region_reset_n_s = '0' and not was_reset and reset_n_s = '1' then
      -- As the sequencer saw it, on the edge before
      assert_equal(name_c & ": region reset without a request", decouple_seen, '1', failure);
    end if;
    decouple_seen := decouple_s;

    -- Coupled means open: a sender may go as soon as decoupled falls
    -- (a gate dropping a packet drops it to its end)
    if decoupled_s = '0' and was_decoupled and reset_n_s = '1' then
      assert_equal(name_c & ": inputs open once coupled", closed_in_s(1 to 2), std_ulogic_vector'("00"), failure);
      if in_policy_c = STREAM_HOLD then
        assert_equal(name_c & ": input open once coupled", closed_in_s(0), '0', failure);
      end if;
      if out_policy_c = STREAM_HOLD then
        assert_equal(name_c & ": output open once coupled", closed_out_s(0), '0', failure);
      end if;
    end if;

    -- Outputs close once the inputs are closed
    if decouple_out_s = '1' and reset_n_s = '1' then
      assert_equal(name_c & ": output closing with inputs open",
                   closed_in_s, std_ulogic_vector'("111"), failure);
    end if;

    -- Shutdown first, gates once acknowledged
    if ack_c and decouple_in_s = '1' and decoupled_s = '0' and reset_n_s = '1' then
      assert_equal(name_c & ": closing before acknowledge", ack_s(0), '1', failure);
    end if;
    if never_ack_c and decoupled_s = '0' then
      assert_equal(name_c & ": gates closed without acknowledge", decouple_in_s, '0', failure);
    end if;

    -- Policies, as seen from the upstream side
    if reset_n_s = '1' and closed_in_s(0) = '1' then
      assert_equal(name_c & ": closed input gate policy",
                   in_s.s.ready, to_logic(in_policy_c = nsl_isolation.decoupler.STREAM_DROP),
                   failure);
    end if;
    if reset_n_s = '1' and closed_out_s(0) = '1' then
      assert_equal(name_c & ": closed output gate policy",
                   region_out_s.s.ready, to_logic(out_policy_c = nsl_isolation.decoupler.STREAM_DROP),
                   failure);
    end if;

    assert_equal(name_c & ": no ready: valid only when open",
                 no_ready_out_s.m.valid, not closed_in_s(2), failure);

    if decoupled_s = '1' then
      assert_equal(name_c & ": flags at rest", flags_s, std_ulogic_vector'("0110"), failure);
      assert_equal(name_c & ": irq_n at rest", irq_n_s, '1', failure);
    else
      assert_equal(name_c & ": flags passed", flags_s, region_flags_s, failure);
      assert_equal(name_c & ": irq_n passed", irq_n_s, region_irq_n_s, failure);
    end if;

    -- Decoupling never stalls: boundaries always come (the shutdown
    -- phase of a region that never acknowledges aside)
    if decouple_s = '1' and decoupled_s = '0' and reset_n_s = '1' and not never_ack_c then
      closing := closing + 1;
      assert closing < 1500
        report name_c & ": stuck closing for 1500 cycles" severity failure;
    else
      closing := 0;
    end if;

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
        assert_equal(name_c & ": release cycles", release_cycles, cycle_count_c + 1, failure);
        cuts := cuts + 1;
        completed_s <= cuts;
      end if;
    end if;

    if decoupled_s = '1' then
      decoupled_total := decoupled_total + 1;
    end if;
    if decouple_s = '1' and decoupled_s = '0' then
      closing_total := closing_total + 1;
    end if;
    total := total + 1;
    if cuts_done_s and not reported then
      reported := true;
      log_info(name_c & ": decouplings completed " & integer'image(cuts)
               & ", cycles " & integer'image(total) & ", decoupled "
               & integer'image(decoupled_total) & ", closing " & integer'image(closing_total));
    end if;

    was_reset := region_reset_n_s = '0';
    was_decoupled := decoupled_s = '1';
  end process;

  stats: process
  begin
    done_o(2) <= '0';
    wait until cuts_done_s;
    wait for 1 us;
    if never_ack_c then
      -- Only the decoupling of resets: requests never went through
      assert completed_s <= resets_s + 1
        report name_c & ": decoupled without acknowledge" severity failure;
    else
      assert completed_s > cut_count_c / 3
        report name_c & ": only " & integer'image(completed_s) & " decouplings"
        severity failure;
    end if;
    if cancel_c > 0.0 or never_ack_c then
      assert cancels_s > 0 report name_c & ": nothing cancelled" severity failure;
    end if;
    done_o(2) <= '1';
    wait;
  end process;

  sequencer: nsl_isolation.decoupler.decoupler_sequencer
    generic map(
      cycle_count_c => cycle_count_c,
      in_count_c => 3,
      out_count_c => 1,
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
      decouple_in_o => decouple_in_s,
      closed_in_i => closed_in_s,
      decouple_out_o => decouple_out_s,
      closed_out_i => closed_out_s
      );

  in_gate: nsl_isolation.decoupler.axi4_stream_decoupler
    generic map(
      config_c => cfg_c,
      policy_c => in_policy_c,
      to_region_c => true
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_s,
      decouple_i => decouple_in_s,
      closed_o => closed_in_s(0),
      in_i => in_s.m,
      in_o => in_s.s,
      out_o => region_in_s.m,
      out_i => region_in_s.s
      );

  out_gate: nsl_isolation.decoupler.axi4_stream_decoupler
    generic map(
      config_c => cfg_c,
      policy_c => out_policy_c,
      to_region_c => false
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_s,
      upstream_reset_n_i => region_reset_n_s,
      decouple_i => decouple_out_s,
      closed_o => closed_out_s(0),
      in_i => region_out_s.m,
      in_o => region_out_s.s,
      out_o => out_s.m,
      out_i => out_s.s
      );

  -- Static to static, through the boundary: held, never lost
  raw_gate: nsl_isolation.decoupler.axi4_stream_decoupler
    generic map(
      config_c => raw_cfg_c,
      policy_c => nsl_isolation.decoupler.STREAM_HOLD,
      to_region_c => false
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_s,
      decouple_i => decouple_in_s,
      closed_o => closed_in_s(1),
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
      policy_c => nsl_isolation.decoupler.STREAM_HOLD,
      to_region_c => true
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_s,
      decouple_i => decouple_in_s,
      closed_o => closed_in_s(2),
      in_i => no_ready_in_s.m,
      in_o => no_ready_in_s.s,
      out_o => no_ready_out_s.m,
      out_i => no_ready_out_s.s
      );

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
