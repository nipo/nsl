library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_data, nsl_logic, nsl_amba, nsl_simulation;
use nsl_data.prbs.all;
use nsl_data.text.all;
use nsl_logic.bool.all;
use nsl_amba.axi4_stream.all;
use nsl_simulation.assertions.all;
use nsl_simulation.logging.all;

-- Three axi4_stream_fwd_slice instances, each driven by one stimulus
-- process that holds a reference model of the slice: a one-beat queue
-- and the ready enable that follows the reset. Every cycle the process
-- drives the handshake and the reset at the falling edge, samples the
-- DUT at the rising edge and checks in_o.ready, out_o.valid and every
-- field of the output beat against the model.
--
-- Configurations: one data byte with last; four bytes with every
-- field (id, dest, user, strobe, keep, last); two bytes without
-- ready, where the slice must pass one beat per cycle with one cycle
-- of latency.
--
-- Sequences: ready and valid low until the first edge that samples the
-- reset released, a beat held while the consumer waits (the input is
-- refused, the output does not change), push and pop on empty, full
-- rate in both directions, invalid input while a beat waits (it must
-- not replace it), randomized handshake patterns, then a reset in the
-- middle of the traffic and more random traffic.
entity tb is
end tb;

architecture arch of tb is

  type config_array_t is array(natural range <>) of config_t;

  constant config_c: config_array_t(0 to 2) := (
    config(1, last => true),
    config(4, user => 3, id => 2, dest => 2, keep => true, strobe => true, last => true),
    config(2, ready => false, last => true)
    );

  constant elements_c: string := "idskoul";
  constant random_cycle_count_c: natural := 2000;

  signal clock_s, reset_n_s: std_ulogic;
  signal done_s: std_ulogic_vector(0 to config_c'length-1);

begin

  duts: for dut_index in config_c'range
  generate
    constant cfg_c: config_t := config_c(dut_index);
    constant width_c: natural := vector_length(cfg_c, elements_c);
    constant name_c: log_context := "axi4_stream_fwd_slice " & to_string(dut_index);

    subtype word_t is std_ulogic_vector(0 to width_c-1);

    signal in_s, out_s: bus_t;
    signal local_reset_n_s, dut_reset_n_s: std_ulogic;

  begin

    dut_reset_n_s <= reset_n_s and local_reset_n_s;

    dut: nsl_amba.stream_fifo.axi4_stream_fwd_slice
      generic map(
        config_c => cfg_c
        )
      port map(
        clock_i => clock_s,
        reset_n_i => dut_reset_n_s,

        in_i => in_s.m,
        in_o => in_s.s,

        out_o => out_s.m,
        out_i => out_s.s
        );

    stim: process is
      -- Reference model
      variable held_v: boolean;
      variable queue_v: word_t;
      variable ready_en_v: boolean;
      -- Statistics
      variable pushed_v, popped_v, flushed_v, stalled_v, empty_v: natural;
      variable state_v: prbs_state(30 downto 0) := x"5eed5ee" & "101";
      variable bits_v: std_ulogic_vector(0 to width_c+3);
      variable push_v, pop_v: std_ulogic;

      -- Drives one cycle, checks what the DUT showed during it, then
      -- moves the model by whatever happened on the rising edge. A push
      -- that the slice refuses stays at the producer, as AXI4-Stream
      -- requires: the caller offers it again.
      procedure step(push_req: in std_ulogic;
                     pop_req: in std_ulogic;
                     wdata: in word_t;
                     reset_req: in boolean;
                     accepted: out boolean)
      is
        variable ready_v, pop_ok_v: boolean;
        variable pop_eff_v: std_ulogic;
      begin
        pop_eff_v := pop_req;
        if not cfg_c.has_ready then
          pop_eff_v := '1';
        end if;

        wait until falling_edge(clock_s);
        local_reset_n_s <= to_logic(not reset_req);
        if push_req = '1' then
          in_s.m <= transfer(cfg_c, vector_unpack(cfg_c, elements_c, wdata),
                             force_valid => true, valid => true);
        else
          in_s.m <= transfer(cfg_c, vector_unpack(cfg_c, elements_c, (word_t'range => '-')),
                             force_valid => true, valid => false);
        end if;
        out_s.s <= accept(cfg_c, pop_eff_v = '1');

        wait until rising_edge(clock_s);

        ready_v := ready_en_v and (pop_eff_v = '1' or not held_v);

        if cfg_c.has_ready then
          assert_equal(name_c, "in_o.ready", is_ready(cfg_c, in_s.s), ready_v, failure);
        end if;
        assert_equal(name_c, "out_o.valid", is_valid(cfg_c, out_s.m), held_v, failure);
        if held_v then
          assert_equal(name_c, "out_o payload",
                       vector_pack(cfg_c, elements_c, out_s.m), queue_v, failure);
        end if;

        pop_ok_v := held_v and pop_eff_v = '1';
        if pop_ok_v then
          held_v := false;
          popped_v := popped_v + 1;
        elsif held_v then
          stalled_v := stalled_v + 1;
        else
          empty_v := empty_v + 1;
        end if;

        accepted := push_req = '1' and ready_v;
        if push_req = '1' and ready_v then
          queue_v := wdata;
          held_v := true;
          pushed_v := pushed_v + 1;
        end if;

        if reset_req then
          -- The slice drops what it holds. The producer drives no beat
          -- during the reset, so nothing is lost on its side.
          if held_v then
            flushed_v := flushed_v + 1;
          end if;
          held_v := false;
          ready_en_v := false;
        else
          ready_en_v := true;
        end if;
      end procedure;

      procedure random_word(word: out word_t)
      is
      begin
        bits_v := prbs_bit_string(state_v, prbs31, bits_v'length);
        state_v := prbs_forward(state_v, prbs31, bits_v'length);
        word := bits_v(4 to bits_v'right);
      end procedure;

      variable word_v: word_t;
      variable pending_v: boolean;
      variable accepted_v: boolean;
      variable count_v: natural;

      -- Offers beats with the given duty cycles. A refused beat is kept
      -- and offered again, unchanged, until it is taken.
      procedure random_phase(phase: natural; cycles: natural)
      is
      begin
        for cycle in 0 to cycles-1
        loop
          if not pending_v then
            random_word(word_v);
          else
            bits_v := prbs_bit_string(state_v, prbs31, bits_v'length);
            state_v := prbs_forward(state_v, prbs31, bits_v'length);
          end if;

          case phase is
            when 0 =>
              push_v := bits_v(0) or bits_v(1);
              pop_v := bits_v(2) and bits_v(3);
            when 1 =>
              push_v := bits_v(0) and bits_v(1);
              pop_v := bits_v(2) or bits_v(3);
            when 2 =>
              push_v := bits_v(0);
              pop_v := bits_v(2);
            when others =>
              push_v := bits_v(0) or (bits_v(1) and bits_v(3));
              pop_v := bits_v(2) or (bits_v(1) and bits_v(0));
          end case;

          -- A beat offered once stays offered until it is taken
          if pending_v then
            push_v := '1';
          end if;

          step(push_v, pop_v, word_v, false, accepted_v);
          pending_v := push_v = '1' and not accepted_v;
        end loop;
      end procedure;

      procedure drain
      is
      begin
        while held_v
        loop
          step('0', '1', word_v, false, accepted_v);
        end loop;
      end procedure;

    begin
      held_v := false;
      ready_en_v := false;
      pending_v := false;
      pushed_v := 0;
      popped_v := 0;
      flushed_v := 0;
      stalled_v := 0;
      empty_v := 0;

      local_reset_n_s <= '0';
      in_s.m <= transfer_defaults(cfg_c);
      out_s.s <= accept(cfg_c, false);

      wait until reset_n_s = '1';

      -- Held in the local reset for two edges, released at a falling
      -- edge: ready stays low until the first edge that samples it.
      step('0', '1', word_v, true, accepted_v);
      step('0', '1', word_v, true, accepted_v);
      step('0', '1', word_v, false, accepted_v);
      step('0', '1', word_v, false, accepted_v);

      -- One beat, held while the consumer waits, then taken. Another
      -- beat offered meanwhile is refused and must not replace it.
      random_word(word_v);
      step('1', '0', word_v, false, accepted_v);
      assert_equal(name_c, "first beat taken", accepted_v, true, failure);
      random_word(word_v);
      for i in 1 to 3
      loop
        step('1', '0', word_v, false, accepted_v);
        if cfg_c.has_ready then
          assert_equal(name_c, "beat taken while full", accepted_v, false, failure);
        end if;
        exit when accepted_v;
      end loop;
      if cfg_c.has_ready then
        -- The waiting beat leaves and the offered one enters on the
        -- same edge
        step('1', '1', word_v, false, accepted_v);
        assert_equal(name_c, "beat taken as the held one leaves", accepted_v, true, failure);
      end if;
      drain;

      -- Invalid input while a beat waits: the payload registers keep
      -- the beat.
      random_word(word_v);
      step('1', '0', word_v, false, accepted_v);
      for i in 1 to 3
      loop
        step('0', '0', word_v, false, accepted_v);
      end loop;
      drain;

      -- Push and pop requested while empty: the push proceeds
      random_word(word_v);
      step('1', '1', word_v, false, accepted_v);
      assert_equal(name_c, "push on empty", accepted_v, true, failure);
      drain;

      -- Full rate: one beat per cycle without a gap
      count_v := 0;
      for i in 1 to 200
      loop
        random_word(word_v);
        step('1', '1', word_v, false, accepted_v);
        if accepted_v then
          count_v := count_v + 1;
        end if;
      end loop;
      assert_equal(name_c, "beats taken at full rate", count_v, 200, failure);
      drain;

      -- Randomized handshake patterns
      for phase in 0 to 3
      loop
        random_phase(phase, random_cycle_count_c);
      end loop;

      -- The beat still offered by the last phase is taken first
      while pending_v
      loop
        step('1', '1', word_v, false, accepted_v);
        pending_v := not accepted_v;
      end loop;
      drain;

      -- Reset in the middle of the traffic. The producer withdraws its
      -- beat for the reset, as AXI4-Stream requires (TVALID low during
      -- reset), and offers new beats afterwards.
      random_word(word_v);
      step('1', '0', word_v, false, accepted_v);
      pending_v := false;
      for i in 1 to 3
      loop
        step('0', '0', word_v, true, accepted_v);
      end loop;
      step('0', '1', word_v, false, accepted_v);
      random_phase(2, 500);

      while pending_v
      loop
        step('1', '1', word_v, false, accepted_v);
        pending_v := not accepted_v;
      end loop;
      drain;

      wait until falling_edge(clock_s);
      in_s.m <= transfer_defaults(cfg_c);
      out_s.s <= accept(cfg_c, false);

      assert_equal(name_c, "beats in and out (taken = delivered + dropped by reset)",
                   pushed_v, popped_v + flushed_v, failure);
      assert_equal(name_c, "transferred beat count is too low",
                   pushed_v > 1500, true, failure);
      if cfg_c.has_ready then
        assert_equal(name_c, "cycles with a waiting beat is too low",
                     stalled_v > 500, true, failure);
      end if;
      assert_equal(name_c, "cycles empty is too low",
                   empty_v > 500, true, failure);

      log_info(name_c, "done, " & to_string(pushed_v) & " beats through, "
               & to_string(stalled_v) & " cycles waiting, "
               & to_string(empty_v) & " cycles empty, "
               & to_string(flushed_v) & " dropped by reset");

      done_s(dut_index) <= '1';

      wait;
    end process;

  end generate;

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

end;
