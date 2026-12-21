library ieee;
use ieee.std_logic_1164.all;

library nsl_simulation, nsl_transceiver;
use nsl_simulation.assertions.all;
use nsl_simulation.logging.all;

-- The reset sequencers express a vendor's documented bring-up order
-- as a state machine. They reach no primitive, so what the order is
-- can be checked here rather than on a board, which is where a lane
-- that silently never comes up is at its most expensive to debug.
entity tb is
end tb;

architecture arch of tb is

  signal clock_s, reset_n_s : std_ulogic;
  signal done_s : std_ulogic_vector(0 to 4);

begin

  -- GTPE2 common block ---------------------------------------------

  pll_sequencer: block

    constant delay500ns_c : natural := 10;
    constant delay_pll_rst_c : natural := 3;

    signal pd_s, rst_s, ready_s : std_ulogic;

  begin

    dut: nsl_transceiver.transceiver_utils.gtpe2_pll_reset_fsm
      generic map(
        delay500ns_c => delay500ns_c,
        delay_pll_rst_c => delay_pll_rst_c
        )
      port map(
        clock_i => clock_s,
        reset_n_i => reset_n_s,
        pll_pd_o => pd_s,
        pll_rst_o => rst_s,
        done_o => ready_s
        );

    check: process
      constant ctxt : log_context := "gtpe2 pll reset";
      variable elapsed_v, powerup_v : natural;
      variable reset_seen_v : boolean;
    begin
      done_s(0) <= '0';

      wait until reset_n_s = '1';

      assert_equal(ctxt, "powered down out of reset", pd_s, '1', FAILURE);
      assert_equal(ctxt, "not done out of reset", ready_s, '0', FAILURE);

      -- Resetting a powered-down PLL does nothing, so the order of
      -- the two is the whole point of the sequencer.
      elapsed_v := 0;
      powerup_v := 0;
      reset_seen_v := false;
      while ready_s /= '1' loop
        wait until rising_edge(clock_s);
        elapsed_v := elapsed_v + 1;
        assert elapsed_v < 4 * delay500ns_c + delay_pll_rst_c + 16
          report "gtpe2 pll reset: the sequence never completed"
          severity failure;
        if pd_s = '0' and powerup_v = 0 then
          powerup_v := elapsed_v;
        end if;
        if rst_s = '1' then
          assert_equal(ctxt, "powered up before the reset pulse",
                       pd_s, '0', FAILURE);
          reset_seen_v := true;
        end if;
      end loop;

      assert reset_seen_v
        report "gtpe2 pll reset: the PLL reset was never pulsed"
        severity failure;

      -- The hold times are what makes the sequencer worth having: one
      -- that merely ordered the steps would finish in a handful of
      -- cycles.
      assert powerup_v >= delay500ns_c
        report "gtpe2 pll reset: the power-down hold was cut short"
        severity failure;
      assert elapsed_v >= 2 * delay500ns_c
        report "gtpe2 pll reset: a hold was skipped"
        severity failure;

      assert_equal(ctxt, "reset released once done", rst_s, '0', FAILURE);
      assert_equal(ctxt, "powered up once done", pd_s, '0', FAILURE);

      log_info(ctxt, "brought the plls up in "
               & integer'image(elapsed_v) & " cycles");

      done_s(0) <= '1';
      wait;
    end process;

  end block;

  -- GTHE4 PLL ------------------------------------------------------

  gthe4_pll_sequencer: block

    constant hold_delay_c : natural := 12;
    constant timeout_delay_c : natural := 40;

    signal power_good_s, request_s, locked_s, reset_s, ready_s : std_ulogic;

  begin

    dut: nsl_transceiver.transceiver_utils.gthe4_pll_reset_fsm
      generic map(
        hold_delay_c => hold_delay_c,
        timeout_delay_c => timeout_delay_c
        )
      port map(
        clock_i => clock_s,
        reset_n_i => reset_n_s,
        request_i => request_s,
        power_good_i => power_good_s,
        locked_i => locked_s,
        pll_reset_o => reset_s,
        done_o => ready_s
        );

    check: process
      constant ctxt : log_context := "gthe4 pll reset";
      variable elapsed_v : natural;

      -- Cycles until a signal of the sequencer has the value asked
      -- for.
      procedure wait_reset(value : std_ulogic; limit : natural; what : string) is
      begin
        elapsed_v := 0;
        while reset_s /= value loop
          wait until rising_edge(clock_s);
          elapsed_v := elapsed_v + 1;
          assert elapsed_v < limit
            report "gthe4 pll reset: " & what
            severity failure;
        end loop;
      end procedure;
    begin
      done_s(1) <= '0';
      power_good_s <= '0';
      request_s <= '0';
      locked_s <= '0';

      wait until reset_n_s = '1';

      assert_equal(ctxt, "held out of reset", reset_s, '1', FAILURE);

      -- The reference clock buffer gives nothing without power, so a
      -- supply that never comes good must leave the PLL waiting.
      for i in 0 to 2 * hold_delay_c loop
        wait until rising_edge(clock_s);
      end loop;

      assert_equal(ctxt, "still held without power good",
                   reset_s, '1', FAILURE);
      assert_equal(ctxt, "not done without power good",
                   ready_s, '0', FAILURE);

      power_good_s <= '1';
      wait_reset('0', hold_delay_c + 8, "power good never released the pll");

      -- The hold is the time the reference clock takes to come: one
      -- cut short is a PLL that starts without a reference.
      assert elapsed_v >= hold_delay_c
        report "gthe4 pll reset: the hold was cut short"
        severity failure;

      log_info(ctxt, "released the pll "
               & integer'image(elapsed_v) & " cycles after power good");

      -- A PLL that does not lock is not left there.
      wait_reset('1', timeout_delay_c + 8, "no second try without lock");
      assert elapsed_v >= timeout_delay_c
        report "gthe4 pll reset: the pll did not get its time to lock"
        severity failure;
      assert_equal(ctxt, "not done without lock", ready_s, '0', FAILURE);

      wait_reset('0', hold_delay_c + 8, "the second try never came");
      assert elapsed_v >= hold_delay_c
        report "gthe4 pll reset: the hold of the second try was cut short"
        severity failure;

      locked_s <= '1';
      for i in 0 to 3 loop
        wait until rising_edge(clock_s);
      end loop;
      assert_equal(ctxt, "done once locked", ready_s, '1', FAILURE);

      for i in 0 to 2 * timeout_delay_c loop
        wait until rising_edge(clock_s);
        assert_equal(ctxt, "left alone while locked", reset_s, '0', FAILURE);
        assert_equal(ctxt, "still done", ready_s, '1', FAILURE);
      end loop;

      log_info(ctxt, "retried until the pll locked");

      -- A reference that stops takes the lock away.
      locked_s <= '0';
      wait_reset('1', 4, "losing the lock left the pll alone");
      assert_equal(ctxt, "not done after losing the lock", ready_s, '0', FAILURE);

      locked_s <= '1';
      wait_reset('0', hold_delay_c + 8, "no third try");
      for i in 0 to 3 loop
        wait until rising_edge(clock_s);
      end loop;
      assert_equal(ctxt, "done again", ready_s, '1', FAILURE);

      request_s <= '1';
      wait_reset('1', 4, "the request was ignored");
      request_s <= '0';
      wait_reset('0', hold_delay_c + 8, "the pll stayed in reset after the request");

      log_info(ctxt, "started over on loss of lock and on request");

      done_s(1) <= '1';
      wait;
    end process;

  end block;

  -- GTPE2 channel --------------------------------------------------

  channel_sequencer: block

    constant timeout_delay_c : natural := 1024;
    constant drp_addr_c : std_ulogic_vector(8 downto 0) := "000010001";
    constant drp_initial_c : std_ulogic_vector(15 downto 0) := x"5a5a";

    signal pll_locked_s, pll_reset_done_s, pma_rst_done_s : std_ulogic;
    signal gtp_rst_s : std_ulogic;
    signal drp_addr_s : std_ulogic_vector(8 downto 0);
    signal drp_en_s, drp_wr_s, drp_rdy_s : std_ulogic;
    signal drp_wdata_s, drp_rdata_s : std_ulogic_vector(15 downto 0);

  begin

    dut: nsl_transceiver.transceiver_utils.gtpe2_reset_fsm
      generic map(
        timeout_delay_c => timeout_delay_c
        )
      port map(
        clock_i => clock_s,
        reset_n_i => reset_n_s,
        pll_locked_i => pll_locked_s,
        pll_reset_done_i => pll_reset_done_s,
        pma_rst_done_i => pma_rst_done_s,
        gtp_rst_o => gtp_rst_s,
        drp_addr_o => drp_addr_s,
        drp_en_o => drp_en_s,
        drp_wr_o => drp_wr_s,
        drp_wdata_o => drp_wdata_s,
        drp_rdata_i => drp_rdata_s,
        drp_rdy_i => drp_rdy_s
        );

    -- Stands in for the channel's PMA. Its reset-done flag drops
    -- while the reset is asserted, and pulses once more after the
    -- reset is released: that pulse is what the sequencer waits for
    -- before putting the register it modified back.
    pma: process
    begin
      pll_locked_s <= '0';
      pll_reset_done_s <= '0';
      pma_rst_done_s <= '0';

      wait until reset_n_s = '1';

      for i in 0 to 7 loop
        wait until rising_edge(clock_s);
      end loop;
      pll_locked_s <= '1';
      pll_reset_done_s <= '1';

      wait until gtp_rst_s = '1';
      wait until gtp_rst_s = '0';

      for i in 0 to 3 loop
        wait until rising_edge(clock_s);
      end loop;
      pma_rst_done_s <= '1';

      for i in 0 to 3 loop
        wait until rising_edge(clock_s);
      end loop;
      pma_rst_done_s <= '0';

      for i in 0 to 3 loop
        wait until rising_edge(clock_s);
      end loop;
      pma_rst_done_s <= '1';

      wait;
    end process;

    -- The DRP register the sequencer modifies, and the checker for
    -- the transaction it runs on it: the sequence is a
    -- read-modify-write around the PMA reset, so the model and the
    -- scoreboard are the same thing.
    drp: process
      constant ctxt : log_context := "gtpe2 channel reset";
      variable reg_v : std_ulogic_vector(15 downto 0);
      variable writes_v : natural;
    begin
      done_s(2) <= '0';
      drp_rdy_s <= '0';
      drp_rdata_s <= (others => '0');
      reg_v := drp_initial_c;
      writes_v := 0;

      loop
        wait until rising_edge(clock_s);

        drp_rdy_s <= '0';

        if drp_en_s = '1' then
          assert_equal(ctxt, "accessed register address",
                       drp_addr_s, drp_addr_c, FAILURE);

          if drp_wr_s = '1' then
            writes_v := writes_v + 1;

            if writes_v = 1 then
              assert_equal(ctxt, "channel held in reset over the write",
                           gtp_rst_s, '1', FAILURE);
              assert_equal(ctxt, "the write clears bit 11",
                           drp_wdata_s(11), '0', FAILURE);
              assert_equal(ctxt, "the write leaves the bits above alone",
                           drp_wdata_s(15 downto 12),
                           drp_initial_c(15 downto 12), FAILURE);
              assert_equal(ctxt, "the write leaves the bits below alone",
                           drp_wdata_s(10 downto 0),
                           drp_initial_c(10 downto 0), FAILURE);
            else
              assert_equal(ctxt, "the channel is out of reset by the restore",
                           gtp_rst_s, '0', FAILURE);
              assert_equal(ctxt, "the restore puts the register back",
                           drp_wdata_s, drp_initial_c, FAILURE);
            end if;

            reg_v := drp_wdata_s;
          end if;

          drp_rdata_s <= reg_v;
          drp_rdy_s <= '1';

          exit when writes_v = 2;
        end if;
      end loop;

      assert_equal(ctxt, "only two writes were needed", writes_v, 2, FAILURE);

      log_info(ctxt, "read, modified, reset and restored "
               & "the channel's pma register");

      done_s(2) <= '1';
      wait;
    end process;

  end block;

  -- GTHE4 channel, one direction -----------------------------------

  direction_sequencer: block

    constant settle_delay_c : natural := 8;
    constant timeout_delay_c : natural := 64;

    -- What the model of the channel answers to: the bench keeps each
    -- of its answers back in turn.
    signal pma_works_s, divider_works_s, digital_works_s : std_ulogic;
    -- Cycles the analog part takes to drop its flag.
    constant pma_drop_delay_c : natural := 5;

    signal request_s, pll_locked_s : std_ulogic;
    signal pma_done_s, divider_done_s, reset_done_s : std_ulogic;
    signal gt_reset_s, divider_reset_s, user_ready_s, ready_s : std_ulogic;

  begin

    dut: nsl_transceiver.transceiver_utils.gthe4_reset_fsm
      generic map(
        settle_delay_c => settle_delay_c,
        timeout_delay_c => timeout_delay_c
        )
      port map(
        clock_i => clock_s,
        reset_n_i => reset_n_s,
        request_i => request_s,
        pll_locked_i => pll_locked_s,
        pma_reset_done_i => pma_done_s,
        progdiv_reset_done_i => divider_done_s,
        reset_done_i => reset_done_s,
        gt_reset_o => gt_reset_s,
        progdiv_reset_o => divider_reset_s,
        user_ready_o => user_ready_s,
        done_o => ready_s
        );

    -- Stands in for the channel: the analog part and the divider run
    -- a few cycles after their reset is released, the digital part
    -- once it is told the user clock is stable.
    channel: process(clock_s)
      variable pma_v, divider_v, digital_v : natural range 0 to 16 := 0;
    begin
      if rising_edge(clock_s) then
        if gt_reset_s = '1' then
          if pma_v = 0 then
            pma_done_s <= '0';
          else
            pma_v := pma_v - 1;
          end if;
          digital_v := 0;
          reset_done_s <= '0';
        else
          if pma_done_s /= '1' and pma_works_s = '1' then
            pma_v := pma_v + 1;
            if pma_v = 4 then
              pma_done_s <= '1';
              pma_v := pma_drop_delay_c;
            end if;
          end if;

          if user_ready_s = '1' and digital_works_s = '1' then
            if digital_v = 4 then
              reset_done_s <= '1';
            else
              digital_v := digital_v + 1;
            end if;
          end if;
        end if;

        if divider_reset_s = '1' then
          divider_done_s <= '0';
          divider_v := 0;
        elsif divider_works_s = '1' then
          if divider_v = 9 then
            divider_done_s <= '1';
          else
            divider_v := divider_v + 1;
          end if;
        end if;
      end if;
    end process;

    check: process
      constant ctxt : log_context := "gthe4 direction reset";
      variable elapsed_v, settle_v : natural;

      -- Follows one run of the sequence up to its end.
      procedure run(what : string) is
      begin
        elapsed_v := 0;
        settle_v := 0;
        while ready_s /= '1' loop
          wait until rising_edge(clock_s);
          elapsed_v := elapsed_v + 1;
          assert elapsed_v < settle_delay_c + 64
            report "gthe4 direction reset: " & what & " never completed"
            severity failure;

          assert_equal(ctxt, "divider and channel released together",
                       divider_reset_s, gt_reset_s, FAILURE);

          if gt_reset_s = '0' and user_ready_s = '0'
            and pma_done_s = '1' and divider_done_s = '1' then
            settle_v := settle_v + 1;
          end if;

          -- The channel takes the user clock as stable from there: it
          -- has to have left the divider for a while.
          if user_ready_s = '1' then
            assert settle_v >= settle_delay_c
              report "gthe4 direction reset: the user clock had no time to settle"
              severity failure;
          end if;
        end loop;
        assert_equal(ctxt, "the channel completed its reset", reset_done_s, '1', FAILURE);
      end procedure;

      -- Waits for the sequence to put the channel back in reset.
      procedure wait_reset(limit : natural; what : string) is
      begin
        elapsed_v := 0;
        while gt_reset_s /= '1' loop
          wait until rising_edge(clock_s);
          elapsed_v := elapsed_v + 1;
          assert elapsed_v < limit
            report "gthe4 direction reset: " & what
            severity failure;
          assert_equal(ctxt, "not done", ready_s, '0', FAILURE);
        end loop;
      end procedure;
    begin
      done_s(3) <= '0';
      request_s <= '0';
      pll_locked_s <= '0';
      pma_works_s <= '1';
      divider_works_s <= '1';
      digital_works_s <= '1';

      wait until reset_n_s = '1';
      wait until rising_edge(clock_s);

      -- A channel released against an unlocked PLL comes up on
      -- whatever rate the PLL happens to be sweeping through.
      for i in 0 to 31 loop
        wait until rising_edge(clock_s);
        assert_equal(ctxt, "channel held while the pll is unlocked",
                     gt_reset_s, '1', FAILURE);
        assert_equal(ctxt, "divider held while the pll is unlocked",
                     divider_reset_s, '1', FAILURE);
        assert_equal(ctxt, "user clock not announced",
                     user_ready_s, '0', FAILURE);
        assert_equal(ctxt, "not ready", ready_s, '0', FAILURE);
      end loop;

      pll_locked_s <= '1';
      run("the first bring-up");
      log_info(ctxt, "brought the direction up in "
               & integer'image(elapsed_v) & " cycles");

      for i in 0 to 2 * timeout_delay_c loop
        wait until rising_edge(clock_s);
        assert_equal(ctxt, "left alone once ready", ready_s, '1', FAILURE);
      end loop;

      -- The flag of the analog part is slow to drop. A sequencer that
      -- read the one of the run before would announce a clock that is
      -- about to stop.
      request_s <= '1';
      wait until rising_edge(clock_s);
      request_s <= '0';
      wait until rising_edge(clock_s);
      wait until rising_edge(clock_s);
      assert_equal(ctxt, "channel reset on request", gt_reset_s, '1', FAILURE);
      assert_equal(ctxt, "the analog part still shows the run before",
                   pma_done_s, '1', FAILURE);
      run("the bring-up after a request");

      -- A PLL that loses lock has taken the lane down with it, so the
      -- sequencer has to run again rather than keep reporting ready.
      pll_locked_s <= '0';
      wait until rising_edge(clock_s);
      wait until rising_edge(clock_s);
      wait until rising_edge(clock_s);
      assert_equal(ctxt, "channel reset after losing the lock",
                   gt_reset_s, '1', FAILURE);
      assert_equal(ctxt, "not ready after losing the lock",
                   ready_s, '0', FAILURE);
      pll_locked_s <= '1';
      run("the bring-up after losing the lock");

      log_info(ctxt, "ran again on request and on loss of pll lock");

      -- A step that stalls puts the channel back in reset, and the
      -- sequence completes as soon as the channel answers.
      pma_works_s <= '0';
      request_s <= '1';
      wait until rising_edge(clock_s);
      request_s <= '0';
      wait until gt_reset_s = '0';
      wait_reset(timeout_delay_c + 8, "stuck on the analog part");
      pma_works_s <= '1';
      run("the bring-up after a stalled analog part");

      divider_works_s <= '0';
      request_s <= '1';
      wait until rising_edge(clock_s);
      request_s <= '0';
      wait until gt_reset_s = '0';
      wait_reset(timeout_delay_c + 8, "stuck on the divider");
      divider_works_s <= '1';
      run("the bring-up after a stalled divider");

      digital_works_s <= '0';
      request_s <= '1';
      wait until rising_edge(clock_s);
      request_s <= '0';
      wait until user_ready_s = '1';
      wait_reset(timeout_delay_c + 8, "stuck on the digital part");
      digital_works_s <= '1';
      run("the bring-up after a stalled digital part");

      log_info(ctxt, "recovered from a stall in every step");

      done_s(3) <= '1';
      wait;
    end process;

  end block;

  -- Stalled bring-up -----------------------------------------------

  watchdog: block

    constant timeout_delay_c : natural := 32;

    signal gt_reset_s, user_ready_s, ready_s : std_ulogic;

  begin

    -- Nothing ever answers this instance, and its divider inputs are
    -- left alone, as for a direction without one.
    dut: nsl_transceiver.transceiver_utils.gthe4_reset_fsm
      generic map(
        settle_delay_c => 4,
        timeout_delay_c => timeout_delay_c
        )
      port map(
        clock_i => clock_s,
        reset_n_i => reset_n_s,
        request_i => '0',
        pll_locked_i => '1',
        pma_reset_done_i => '0',
        reset_done_i => '0',
        gt_reset_o => gt_reset_s,
        progdiv_reset_o => open,
        user_ready_o => user_ready_s,
        done_o => ready_s
        );

    check: process
      constant ctxt : log_context := "gthe4 watchdog";
      variable tries_v : natural;
      variable last_v : std_ulogic;
    begin
      done_s(4) <= '0';

      wait until reset_n_s = '1';

      tries_v := 0;
      last_v := '1';
      for i in 0 to 4 * timeout_delay_c loop
        wait until rising_edge(clock_s);
        assert_equal(ctxt, "user clock never announced while the sequence stalls",
                     user_ready_s, '0', FAILURE);
        assert_equal(ctxt, "never ready while the sequence stalls",
                     ready_s, '0', FAILURE);
        if gt_reset_s = '1' and last_v = '0' then
          tries_v := tries_v + 1;
        end if;
        last_v := gt_reset_s;
      end loop;

      assert tries_v >= 3
        report "gthe4 watchdog: the sequence does not start over"
        severity failure;

      log_info(ctxt, "survived "
               & integer'image(4 * timeout_delay_c)
               & " cycles of a stalled bring-up");

      done_s(4) <= '1';
      wait;
    end process;

  end block;

  driver: nsl_simulation.driver.simulation_driver
    generic map(
      clock_count => 1,
      reset_count => 1,
      done_count => done_s'length
      )
    port map(
      clock_period(0) => 8 ns,
      reset_duration(0) => 20 ns,
      reset_n_o(0) => reset_n_s,
      clock_o(0) => clock_s,
      done_i => done_s
      );

end;
