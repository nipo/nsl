library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_simulation, nsl_transceiver, nsl_data, nsl_math;
use nsl_simulation.assertions.all;
use nsl_simulation.logging.all;

-- The configuration packages turn a line rate into the multiplier,
-- divider and width settings a GT primitive is built with. Nothing
-- downstream can tell a wrong answer from a right one: a lane
-- configured for the wrong divider comes up and runs at the wrong
-- rate. The search is pure arithmetic over a vendor's divider table,
-- so what it answers is checkable here.
entity tb is
end tb;

architecture arch of tb is

  signal clock_s, reset_n_s : std_ulogic;
  signal done_s : std_ulogic_vector(0 to 4);


  -- Line rates the library is expected to serve, against the
  -- reference clocks a board plausibly carries. SGMII and 1000BASE-X
  -- sit at 1250, the CUFF links above that.
  type rate_case_t is
  record
    line_rate_mbps : natural;
    ref_clock_mhz : natural;
    target_vco_mhz : natural;
  end record;

  type rate_case_vector is array (natural range <>) of rate_case_t;

  constant gtpe2_rates_c : rate_case_vector := (
    (1250, 125, 2500),
    (1250, 100, 2500),
    (2500, 125, 2500),
    (2500, 100, 2500),
    (3125, 125, 3125),
    (5000, 125, 2500),
    (5000, 100, 2500),
    (6250, 125, 3125)
    );

  -- These are the rates of the channel PLL. The ones above are left
  -- to the quad PLL, whose settings are checked further down.
  constant gthe4_rates_c : rate_case_vector := (
    (1250, 125, 2500),
    (2500, 125, 2500),
    (3125, 125, 3125),
    (5000, 125, 2500),
    (5000, 100, 2500),
    (6250, 125, 3125)
    );

begin

  gtpe2_config: block
  begin

    check: process
      constant ctxt : log_context := "gtpe2 config";

      -- The PLL output the primitive is left running at, from the
      -- settings the search returned. Reproducing it from the
      -- multipliers is the only way to tell a converged search from
      -- one that merely returned something in range.
      function line_rate_of(cfg : nsl_transceiver.transceiver_config_gtpe2.pll_mult_div_t;
                            ref_clock_mhz : natural) return real
      is
        variable vco_v : real;
      begin
        vco_v := real(ref_clock_mhz) * real(cfg.N1) * real(cfg.N2) / real(cfg.M);
        return 2.0 * vco_v / real(cfg.D);
      end function;

      function loopback_of(mode : nsl_transceiver.lane.loopback_mode_t)
        return std_logic_vector
      is
      begin
        return nsl_transceiver.transceiver_config_gtpe2.loopback_configure(mode);
      end function;

      function prbs_of(mode : nsl_transceiver.lane.prbs_mode_t)
        return std_logic_vector
      is
      begin
        return nsl_transceiver.transceiver_config_gtpe2.prbs_configure(mode);
      end function;

      variable cfg_v : nsl_transceiver.transceiver_config_gtpe2.pll_mult_div_t;
      variable width_v : nsl_transceiver.transceiver_config_gtpe2.data_width_t;
      variable rate_v, vco_v : real;
    begin
      done_s(0) <= '0';

      for i in gtpe2_rates_c'range loop
        cfg_v := nsl_transceiver.transceiver_config_gtpe2.pll_mult_div_assign(
          gtpe2_rates_c(i).line_rate_mbps,
          gtpe2_rates_c(i).target_vco_mhz,
          gtpe2_rates_c(i).ref_clock_mhz);

        rate_v := line_rate_of(cfg_v, gtpe2_rates_c(i).ref_clock_mhz);
        vco_v := rate_v * real(cfg_v.D) / 2.0;

        -- A line rate is a line rate: the dividers either reproduce
        -- the one that was asked for or the lane runs at the wrong
        -- speed.
        assert abs(rate_v - real(gtpe2_rates_c(i).line_rate_mbps)) < 1.0
          report "gtpe2 config: " & integer'image(gtpe2_rates_c(i).line_rate_mbps)
          & " Mbps off " & integer'image(gtpe2_rates_c(i).ref_clock_mhz)
          & " MHz came back as " & real'image(rate_v) & " Mbps"
          severity failure;

        -- UG482 Table 2-7: outside this window the PLL does not lock
        -- at all, and the search is the only thing standing between
        -- a configuration and that outcome.
        assert vco_v >= 1600.0 and vco_v <= 3300.0
          report "gtpe2 config: " & integer'image(gtpe2_rates_c(i).line_rate_mbps)
          & " Mbps put the vco at " & real'image(vco_v) & " MHz"
          severity failure;
      end loop;

      log_info(ctxt, "resolved " & integer'image(gtpe2_rates_c'length)
               & " line rates onto the pll divider table");

      -- The interface width decides how many bytes a lane carries
      -- per cycle, so a lane that asks for more bytes than the
      -- interface holds would drop the rest.
      for byte_count in 1 to 4 loop
        width_v := nsl_transceiver.transceiver_config_gtpe2.determine_data_width(byte_count);
        assert width_v.interface_width >= byte_count * 8
          report "gtpe2 config: a " & integer'image(byte_count)
          & " byte lane was given a " & integer'image(width_v.interface_width)
          & " bit interface"
          severity failure;
        assert width_v.internal_width = width_v.interface_width * 10 / 8
          report "gtpe2 config: a " & integer'image(width_v.interface_width)
          & " bit interface was given a " & integer'image(width_v.internal_width)
          & " bit internal width, which is not its 8b/10b expansion"
          severity failure;
      end loop;

      log_info(ctxt, "sized the interface for one to four byte lanes");

      -- Each loopback mode has to reach the primitive as its own
      -- encoding: two that collided would make a lane loop back
      -- somewhere other than where it was asked to.
      -- Table 2-27 UG482. A mode that reached the primitive as another one's
      -- encoding would loop the lane back somewhere other than
      -- where it was asked to, which looks exactly like a link that
      -- works.
      assert_equal(ctxt, "loopback off",
                   loopback_of(nsl_transceiver.lane.LOOPBACK_NONE),
                   "000", FAILURE);
      assert_equal(ctxt, "near end pma loopback",
                   loopback_of(nsl_transceiver.lane.LOOPBACK_NEAR_END_PMA),
                   "010", FAILURE);
      assert_equal(ctxt, "near end pcs loopback",
                   loopback_of(nsl_transceiver.lane.LOOPBACK_NEAR_END_PCS),
                   "001", FAILURE);
      assert_equal(ctxt, "far end pma loopback",
                   loopback_of(nsl_transceiver.lane.LOOPBACK_FAR_END_PMA),
                   "100", FAILURE);
      assert_equal(ctxt, "far end pcs loopback",
                   loopback_of(nsl_transceiver.lane.LOOPBACK_FAR_END_PCS),
                   "110", FAILURE);

      log_info(ctxt, "encoded every loopback mode as documented");

      -- Table 3-20 UG482. Each order has to reach the channel as its
      -- own selection: two that collided would put a different
      -- pattern on the line than the far end predicts, which looks
      -- exactly like a line with a very high error rate rather than
      -- like a misconfiguration.
      assert_equal(ctxt, "pattern off",
                   prbs_of(nsl_transceiver.lane.PRBS_NONE),
                   "000", FAILURE);
      assert_equal(ctxt, "order 7 pattern",
                   prbs_of(nsl_transceiver.lane.PRBS_7),
                   "001", FAILURE);
      assert_equal(ctxt, "order 15 pattern",
                   prbs_of(nsl_transceiver.lane.PRBS_15),
                   "010", FAILURE);
      assert_equal(ctxt, "order 23 pattern",
                   prbs_of(nsl_transceiver.lane.PRBS_23),
                   "011", FAILURE);
      assert_equal(ctxt, "order 31 pattern",
                   prbs_of(nsl_transceiver.lane.PRBS_31),
                   "100", FAILURE);

      log_info(ctxt, "selected every pattern the channel offers");

      done_s(0) <= '1';
      wait;
    end process;

  end block;

  gthe4_config: block
  begin

    check: process
      constant ctxt : log_context := "gthe4 config";

      function line_rate_of(cfg : nsl_transceiver.transceiver_config_gthe4.pll_mult_div_t;
                            ref_clock_mhz : natural) return real
      is
        variable vco_v : real;
      begin
        vco_v := real(ref_clock_mhz) * real(cfg.N1) * real(cfg.N2) / real(cfg.M);
        return 2.0 * vco_v / real(cfg.D);
      end function;

      function loopback_of(mode : nsl_transceiver.lane.loopback_mode_t)
        return std_logic_vector
      is
      begin
        return nsl_transceiver.transceiver_config_gthe4.loopback_configure(mode);
      end function;

      function prbs_of(mode : nsl_transceiver.lane.prbs_mode_t)
        return std_logic_vector
      is
      begin
        return nsl_transceiver.transceiver_config_gthe4.prbs_configure(mode);
      end function;

      variable cfg_v : nsl_transceiver.transceiver_config_gthe4.pll_mult_div_t;
      variable width_v : nsl_transceiver.transceiver_config_gthe4.data_width_t;
      variable rate_v, vco_v : real;
    begin
      done_s(1) <= '0';

      for i in gthe4_rates_c'range loop
        cfg_v := nsl_transceiver.transceiver_config_gthe4.pll_mult_div_assign(
          gthe4_rates_c(i).line_rate_mbps,
          gthe4_rates_c(i).target_vco_mhz,
          gthe4_rates_c(i).ref_clock_mhz);

        rate_v := line_rate_of(cfg_v, gthe4_rates_c(i).ref_clock_mhz);
        vco_v := rate_v * real(cfg_v.D) / 2.0;

        -- The reference clocks are not all integer divisors of the
        -- rates they serve, so a rate is close enough when it lands
        -- inside the 100 ppm an 8b/10b receiver tracks.
        assert abs(rate_v - real(gthe4_rates_c(i).line_rate_mbps))
          < real(gthe4_rates_c(i).line_rate_mbps) * 1.0e-4
          report "gthe4 config: " & integer'image(gthe4_rates_c(i).line_rate_mbps)
          & " Mbps off " & integer'image(gthe4_rates_c(i).ref_clock_mhz)
          & " MHz came back as " & real'image(rate_v) & " Mbps"
          severity failure;

        -- UG576, "Channel PLL": the CPLL VCO runs from 2 to 6.25 GHz.
        assert vco_v >= 2000.0 and vco_v <= 6250.0
          report "gthe4 config: " & integer'image(gthe4_rates_c(i).line_rate_mbps)
          & " Mbps put the vco at " & real'image(vco_v) & " MHz"
          severity failure;
      end loop;

      log_info(ctxt, "resolved " & integer'image(gthe4_rates_c'length)
               & " line rates onto the cpll divider table");

      for byte_count in 1 to 8 loop
        width_v := nsl_transceiver.transceiver_config_gthe4.determine_data_width(byte_count);
        assert width_v.interface_width >= byte_count * 8
          report "gthe4 config: a " & integer'image(byte_count)
          & " byte lane was given a " & integer'image(width_v.interface_width)
          & " bit interface"
          severity failure;
        assert width_v.internal_width = width_v.interface_width * 10 / 8
          report "gthe4 config: a " & integer'image(width_v.interface_width)
          & " bit interface was given a " & integer'image(width_v.internal_width)
          & " bit internal width, which is not its 8b/10b expansion"
          severity failure;
      end loop;

      log_info(ctxt, "sized the interface for one to eight byte lanes");

      -- Table 2-36 UG576. A mode that reached the primitive as another one's
      -- encoding would loop the lane back somewhere other than
      -- where it was asked to, which looks exactly like a link that
      -- works.
      assert_equal(ctxt, "loopback off",
                   loopback_of(nsl_transceiver.lane.LOOPBACK_NONE),
                   "000", FAILURE);
      assert_equal(ctxt, "near end pma loopback",
                   loopback_of(nsl_transceiver.lane.LOOPBACK_NEAR_END_PMA),
                   "010", FAILURE);
      assert_equal(ctxt, "near end pcs loopback",
                   loopback_of(nsl_transceiver.lane.LOOPBACK_NEAR_END_PCS),
                   "001", FAILURE);
      assert_equal(ctxt, "far end pma loopback",
                   loopback_of(nsl_transceiver.lane.LOOPBACK_FAR_END_PMA),
                   "100", FAILURE);
      assert_equal(ctxt, "far end pcs loopback",
                   loopback_of(nsl_transceiver.lane.LOOPBACK_FAR_END_PCS),
                   "110", FAILURE);

      log_info(ctxt, "encoded every loopback mode as documented");

      -- Table 3-25 UG576. This channel offers an order 9 pattern
      -- where the series 7 one does not, which is the whole reason
      -- the selection is a per-family table rather than a field of
      -- the portable configuration.
      assert_equal(ctxt, "pattern off",
                   prbs_of(nsl_transceiver.lane.PRBS_NONE),
                   "0000", FAILURE);
      assert_equal(ctxt, "order 7 pattern",
                   prbs_of(nsl_transceiver.lane.PRBS_7),
                   "0001", FAILURE);
      assert_equal(ctxt, "order 9 pattern",
                   prbs_of(nsl_transceiver.lane.PRBS_9),
                   "0010", FAILURE);
      assert_equal(ctxt, "order 15 pattern",
                   prbs_of(nsl_transceiver.lane.PRBS_15),
                   "0011", FAILURE);
      assert_equal(ctxt, "order 23 pattern",
                   prbs_of(nsl_transceiver.lane.PRBS_23),
                   "0100", FAILURE);
      assert_equal(ctxt, "order 31 pattern",
                   prbs_of(nsl_transceiver.lane.PRBS_31),
                   "0101", FAILURE);

      log_info(ctxt, "selected every pattern the channel offers");

      done_s(1) <= '1';
      wait;
    end process;

  end block;

  -- What the vendor wizard (gtwizard_ultrascale 1.7, XCAU15P-2) sets
  -- up for a few lanes. The attributes of the PLL loops, of the phase
  -- interpolators and of the clock recovery are documented nowhere
  -- else, and a wrong one does not fail: the lane comes up, with less
  -- margin than it should have.
  gthe4_attributes: block

    type wizard_case_t is
    record
      line_rate_mbps : natural;
      ref_clock_mhz : natural;
      target_vco_mhz : natural;
      byte_count : natural;
      coded, spread_spectrum : boolean;

      -- Dividers: M, N and D of QPLL0, or M, N2 and N1 of the CPLL
      m, n, n45, d : natural;
      -- QPLL0_CFG0, _CFG2, _CFG4, _LPF, PPF0_CFG, or CPLL_CFG0 to 2
      pll : std_ulogic_vector(79 downto 0);

      -- CH_HSPMUX, RXPI_CFG0, RXPI_CFG1, TXPI_CFG
      clock : std_ulogic_vector(63 downto 0);
      -- TXPI_CFG3, TXPI_CFG4
      txpi : bit_vector(0 to 1);
      biasset, freq_bst : natural;
      -- RXCDR_CFG2, RXCDR_CFG3, TXPH_CFG
      data : std_ulogic_vector(47 downto 0);
      clk25_div : natural;
    end record;

    type wizard_case_vector is array (natural range <>) of wizard_case_t;

    constant cases_c : wizard_case_vector := (
      -- The USB 3 lane: spread spectrum, references 600 ppm apart
      (5000, 125, 10000, 4, true, true,
       1, 80, 0, 2, x"331c_87c3_0003_021f_0600",
       x"2424_0102_0015_0054", "01", 1, 0, x"0234_0012_0723", 5),
      -- SGMII, from the quad PLL and from the channel PLL
      (1250, 125, 10000, 2, true, false,
       1, 80, 0, 8, x"331c_87c3_0003_021f_0600",
       x"2424_0102_0015_0054", "01", 1, 0, x"0239_0012_0723", 5),
      (1250, 125, 2500, 2, true, false,
       1, 5, 4, 4, x"0000_0000_01fa_0023_0002",
       x"3c3c_1300_00fd_03df", "11", 0, 0, x"0249_0012_0723", 5),
      (2500, 125, 2500, 2, true, false,
       1, 5, 4, 2, x"0000_0000_01fa_0023_0002",
       x"3c3c_1300_00fd_03df", "11", 0, 0, x"0259_0012_0323", 5),
      -- 10 Gb/s, no output divider
      (10000, 125, 10000, 4, true, false,
       1, 80, 0, 1, x"331c_87c3_0003_021f_0600",
       x"2424_0102_0015_0054", "01", 1, 0, x"0265_0012_0323", 5),
      -- 156.25 MHz is given rounded
      (3125, 156, 12500, 4, true, false,
       1, 80, 0, 4, x"331c_87c3_0004_021f_0800",
       x"4444_2004_0000_0000", "10", 2, 1, x"0245_0012_0723", 7),
      (6250, 125, 12500, 4, true, false,
       1, 100, 0, 2, x"331c_87c3_0004_021f_0800",
       x"4444_2004_0000_0000", "10", 2, 1, x"0255_0012_0723", 5),
      -- The channel PLL at both ends of its range
      (5000, 250, 2500, 4, true, true,
       1, 2, 5, 1, x"0000_0000_01fa_0023_0002",
       x"3c3c_1300_00fd_03df", "11", 0, 0, x"0244_0012_0323", 10),
      -- Raw lane
      (5000, 125, 10000, 4, false, true,
       1, 80, 0, 2, x"331c_87c3_0003_021f_0600",
       x"2424_0102_0015_0054", "01", 1, 0, x"0238_0012_0723", 5)
      );

  begin

    check: process
      use nsl_transceiver.transceiver_config_gthe4.all;
      constant ctxt : log_context := "gthe4 attributes";
      variable qpll_v : qpll0_config_t;
      variable cpll_v : pll_mult_div_t;
      variable loop_v : qpll0_attributes_t;
      variable cpll_loop_v : cpll_attributes_t;
      variable clock_v : pll_clock_attributes_t;
      variable cdr_v : rxcdr_attributes_t;
      variable width_v : data_width_t;
      variable d_v, clock_mhz_v : natural;
      variable pll_v : std_ulogic_vector(79 downto 0);
    begin
      done_s(2) <= '0';

      for i in cases_c'range loop
        if is_qpll0(cases_c(i).target_vco_mhz) then
          qpll_v := qpll0_config(cases_c(i).line_rate_mbps,
                                 cases_c(i).target_vco_mhz,
                                 cases_c(i).ref_clock_mhz);
          loop_v := qpll0_attributes(qpll_v);
          assert_equal(ctxt, "qpll0 reference divider", qpll_v.m, cases_c(i).m, FAILURE);
          assert_equal(ctxt, "qpll0 feedback divider", qpll_v.n, cases_c(i).n, FAILURE);
          d_v := qpll_v.d;
          clock_mhz_v := qpll_v.vco_mhz / 2;
          pll_v := std_ulogic_vector(loop_v.cfg0) & std_ulogic_vector(loop_v.cfg2)
                   & std_ulogic_vector(loop_v.cfg4) & "000000" & std_ulogic_vector(loop_v.lpf)
                   & std_ulogic_vector(loop_v.ppf_cfg);
        else
          cpll_v := pll_mult_div_assign(cases_c(i).line_rate_mbps,
                                        cases_c(i).target_vco_mhz,
                                        cases_c(i).ref_clock_mhz);
          d_v := cpll_v.d;
          clock_mhz_v := cases_c(i).line_rate_mbps * d_v / 2;
          cpll_loop_v := cpll_attributes(clock_mhz_v);
          assert_equal(ctxt, "cpll reference divider", cpll_v.m, cases_c(i).m, FAILURE);
          assert_equal(ctxt, "cpll feedback divider", cpll_v.n2, cases_c(i).n, FAILURE);
          assert_equal(ctxt, "cpll fixed divider", cpll_v.n1, cases_c(i).n45, FAILURE);
          pll_v := x"00000000" & std_ulogic_vector(cpll_loop_v.cfg0)
                   & std_ulogic_vector(cpll_loop_v.cfg1) & std_ulogic_vector(cpll_loop_v.cfg2);
        end if;

        assert_equal(ctxt, "output divider", d_v, cases_c(i).d, FAILURE);
        assert_equal(ctxt, "pll loop", pll_v, cases_c(i).pll, FAILURE);

        clock_v := pll_clock_attributes(clock_mhz_v);
        assert_equal(ctxt, "channel clock",
                     std_ulogic_vector(clock_v.ch_hspmux) & std_ulogic_vector(clock_v.rxpi_cfg0)
                     & std_ulogic_vector(clock_v.rxpi_cfg1) & std_ulogic_vector(clock_v.txpi_cfg),
                     cases_c(i).clock, FAILURE);
        assert clock_v.txpi_cfg3 = cases_c(i).txpi(0)
          and clock_v.txpi_cfg4 = cases_c(i).txpi(1)
          and clock_v.tx_pi_biasset = cases_c(i).biasset
          and clock_v.preiq_freq_bst = cases_c(i).freq_bst
          report "gthe4 attributes: phase interpolator settings of case " & integer'image(i)
          severity failure;

        width_v := determine_data_width(cases_c(i).byte_count, cases_c(i).coded);
        cdr_v := rxcdr_attributes(cases_c(i).line_rate_mbps, d_v, width_v,
                                  cases_c(i).coded, cases_c(i).spread_spectrum);
        assert_equal(ctxt, "clock recovery",
                     std_ulogic_vector(cdr_v.cfg2) & std_ulogic_vector(cdr_v.cfg3)
                     & std_ulogic_vector(txph_cfg(d_v, width_v)),
                     cases_c(i).data, FAILURE);
        assert_equal(ctxt, "25 MHz divider", clk25_div(cases_c(i).ref_clock_mhz),
                     cases_c(i).clk25_div, FAILURE);
      end loop;

      log_info(ctxt, "matched the wizard on " & integer'image(cases_c'length) & " lanes");

      -- An uncoded lane moves eight bits per byte.
      width_v := determine_data_width(4, true);
      assert_equal(ctxt, "internal data path", width_v.internal_width, 40, FAILURE);
      width_v := determine_data_width(4, false);
      assert_equal(ctxt, "uncoded internal data path", width_v.internal_width, 32, FAILURE);

      done_s(2) <= '1';
      wait;
    end process;

  end block;

  -- The clocks of a lane all come from one output of the channel,
  -- through the programmable divider then one buffer each. A ratio
  -- off by two gives a lane that takes every word twice, or every
  -- other one.
  gthe4_clocks: block
  begin

    check: process
      use nsl_transceiver.transceiver_config_gthe4.all;
      constant ctxt : log_context := "gthe4 clocks";
      variable width_v : data_width_t;
      variable d_v, bytes_v, multiple_v : natural;
      variable coded_v : boolean;
      variable out_v, interface_v, user_v, ratio_v : real;
      variable div_v : std_ulogic_vector(2 downto 0);

      -- MHz, for 1000 Mb/s: the ratios do not depend on the rate.
      constant rate_c : real := 1000.0;
    begin
      done_s(4) <= '0';

      for d_l2 in 0 to 3 loop
        for bytes_l2 in 0 to 2 loop
          for coding in 0 to 1 loop
            d_v := 2 ** d_l2;
            bytes_v := 2 ** bytes_l2;
            coded_v := coding = 1;
            width_v := determine_data_width(bytes_v, coded_v);
            multiple_v := out_clock_multiple(d_v, width_v, bytes_v);

            -- The PLL gives half the line rate times the output
            -- divider of the lane.
            out_v := rate_c * real(d_v) / 2.0 / prog_div_assign(d_v, width_v, multiple_v);

            div_v := std_ulogic_vector(bufg_gt_div_assign(1.0, multiple_v));
            interface_v := out_v / real(to_integer(unsigned(div_v)) + 1);
            assert abs(interface_v * real(width_v.internal_width) - rate_c) < 1.0e-3
              report "gthe4 clocks: the interface of a " & integer'image(bytes_v)
              & " byte lane, output divider " & integer'image(d_v)
              & ", runs at " & real'image(interface_v)
              severity failure;

            ratio_v := real(width_v.interface_width) / real(bytes_v * 8);
            div_v := std_ulogic_vector(bufg_gt_div_assign(ratio_v, multiple_v));
            user_v := out_v / real(to_integer(unsigned(div_v)) + 1);
            assert abs(user_v - interface_v * ratio_v) < 1.0e-3
              report "gthe4 clocks: the words of a " & integer'image(bytes_v)
              & " byte lane, output divider " & integer'image(d_v)
              & ", run at " & real'image(user_v)
              severity failure;
          end loop;
        end loop;
      end loop;

      log_info(ctxt, "every output divider gives its interface and word clocks");

      -- What the wizard sets up for the USB 3 lane, 5 GHz of PLL for
      -- 125 MHz.
      width_v := determine_data_width(4, true);
      assert_equal(ctxt, "usb 3 clock output", out_clock_multiple(2, width_v, 4), 1, FAILURE);
      assert prog_div_assign(2, width_v, 1) = 40.0
        report "gthe4 clocks: programmable divider of the usb 3 lane"
        severity failure;

      done_s(4) <= '1';
      wait;
    end process;

  end block;

  gthe4_fields: block
  begin

    check: process
      use nsl_transceiver.transceiver_config_gthe4.all;
      use nsl_transceiver.lane.all;
      constant ctxt : log_context := "gthe4 fields";

      -- The lane of USB 3: aligned on K28.5, corrected on SKP SKP.
      constant usb3_sync_c : sync_t := (
        comma_value => (0 => x"bc", others => x"00"),
        comma_mask => (0 => x"ff", others => x"00"),
        comma_k => "1000",
        comma_byte_count => 1,
        comma_negated => false,
        clock_correction_pattern => (0 => x"3c", 1 => x"3c", others => x"00"),
        clock_correction_k => "1100",
        clock_correction_byte_count => 2,
        idle_pattern => (others => x"00"),
        idle_k => "0000",
        idle_byte_count => 0
        );

      -- By identifier, as the target package of this family numbers
      -- them: the one compiled here is the simulation's.
      function refclk_sel_of(id : natural) return std_ulogic_vector
      is
      begin
        return std_ulogic_vector(refclk_sel(id));
      end function;

      function seq_of(sync : sync_t; seq : positive; index : natural)
        return std_ulogic_vector
      is
      begin
        return std_ulogic_vector(clk_cor_seq(sync, seq, index));
      end function;

      procedure check_buffer(what : string;
                             byte_count : natural;
                             sync : sync_t;
                             addr_mode : string;
                             min_lat, max_lat, undflw, ovflw : natural)
      is
        constant buf_c : rxbuf_attributes_t
          := rxbuf_attributes(determine_data_width(byte_count), sync);
      begin
        assert_equal(ctxt, what & ", address mode", buf_c.addr_mode, addr_mode, FAILURE);
        assert_equal(ctxt, what & ", lowest level", buf_c.cor_min_lat, min_lat, FAILURE);
        assert_equal(ctxt, what & ", highest level", buf_c.cor_max_lat, max_lat, FAILURE);
        assert_equal(ctxt, what & ", underflow", buf_c.thresh_undflw, undflw, FAILURE);
        assert_equal(ctxt, what & ", overflow", buf_c.thresh_ovflw, ovflw, FAILURE);
        assert_equal(ctxt, what & ", thresholds in use", buf_c.thresh_ovrd,
                     sync.clock_correction_byte_count = 0, FAILURE);
      end procedure;

      constant refclk_ids_c : nsl_math.int_ext.integer_vector := (6, 0, 4);
      variable vec_v : std_ulogic_vector(0 to refclk_vec_length_c-1);
    begin
      done_s(3) <= '0';

      -- Table 2-7 UG576. 000 is reserved: a PLL left there never
      -- locks.
      assert_equal(ctxt, "first reference", refclk_sel_of(0), "001", FAILURE);
      assert_equal(ctxt, "second reference", refclk_sel_of(1), "010", FAILURE);
      assert_equal(ctxt, "north reference", refclk_sel_of(2), "011", FAILURE);
      assert_equal(ctxt, "south reference", refclk_sel_of(5), "110", FAILURE);

      -- Clocks and identifiers go by position, whatever the bounds of
      -- the two vectors.
      vec_v := build_refclk_vec(refclk_ids_c, std_ulogic_vector'("110"));
      assert_equal(ctxt, "clock routing", vec_v, "1000001", FAILURE);

      -- Table 3-35 UG576.
      assert_equal(ctxt, "lowest swing", txdiffctrl(0), "00000", FAILURE);
      assert_equal(ctxt, "600 mV swing", txdiffctrl(600), "01110", FAILURE);
      assert_equal(ctxt, "1000 mV swing", txdiffctrl(1000), "11110", FAILURE);
      assert_equal(ctxt, "no emphasis", txpostcursor(0), "00000", FAILURE);
      assert_equal(ctxt, "3 dB of emphasis", txpostcursor(3), "01100", FAILURE);
      assert_equal(ctxt, "6 dB of emphasis", txpostcursor(6), "10100", FAILURE);

      log_info(ctxt, "encoded the reference, the swing and the emphasis as documented");

      -- Bit 8 is the K flag, and the unused positions hold the value
      -- that never matches (Table 4-37 UG576).
      assert_equal(ctxt, "first skip", seq_of(usb3_sync_c, 1, 0), "0100111100", FAILURE);
      assert_equal(ctxt, "second skip", seq_of(usb3_sync_c, 1, 1), "0100111100", FAILURE);
      assert_equal(ctxt, "past the skips", seq_of(usb3_sync_c, 1, 2), "0100000000", FAILURE);
      assert not clk_cor_seq_2_use(usb3_sync_c)
        report "gthe4 fields: usb 3 has a single correction sequence"
        severity failure;

      -- A lane that says nothing about its patterns is a 1000BASE-X
      -- one, which corrects on both halves of an idle.
      assert effective_sync(usb3_sync_c) = usb3_sync_c
        report "gthe4 fields: the patterns of the lane were replaced"
        severity failure;
      assert effective_sync(null_sync_c) = sync_1000base_x_c
        report "gthe4 fields: a lane without patterns has to get the 1000base-x ones"
        severity failure;
      assert clk_cor_seq_2_use(sync_1000base_x_c)
        report "gthe4 fields: 1000base-x has two correction sequences"
        severity failure;
      assert_equal(ctxt, "idle comma", seq_of(sync_1000base_x_c, 1, 0), "0110111100", FAILURE);
      assert_equal(ctxt, "idle data", seq_of(sync_1000base_x_c, 1, 1), "0001010000", FAILURE);
      assert_equal(ctxt, "configuration comma", seq_of(sync_1000base_x_c, 2, 0), "0110111100", FAILURE);
      assert_equal(ctxt, "configuration data", seq_of(sync_1000base_x_c, 2, 1), "0010110101", FAILURE);

      assert sync_supported(usb3_sync_c) and sync_supported(null_sync_c)
        report "gthe4 fields: refused patterns the channel can match"
        severity failure;

      log_info(ctxt, "built the clock correction sequences");

      -- The idle of 1000BASE-X starts on an even byte, with the comma,
      -- the skips of USB 3 come anywhere.
      assert_equal(ctxt, "usb 3 alignment", align_comma_word(usb3_sync_c), 1, FAILURE);
      assert_equal(ctxt, "1000base-x alignment", align_comma_word(sync_1000base_x_c), 2, FAILURE);

      -- What the wizard sets for these lanes.
      check_buffer("usb 3 buffer", 4, usb3_sync_c, "FULL", 23, 28, 4, 0);
      check_buffer("usb 3 buffer, two bytes", 2, usb3_sync_c, "FULL", 11, 14, 4, 0);
      check_buffer("1000base-x buffer", 2, sync_1000base_x_c, "FULL", 12, 15, 4, 0);
      check_buffer("buffer without correction", 4, null_sync_c, "FAST", 8, 12, 3, 57);
      check_buffer("buffer without correction, two bytes", 2, null_sync_c, "FAST", 4, 6, 1, 61);

      log_info(ctxt, "sized the elastic buffer as the wizard");

      done_s(3) <= '1';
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
