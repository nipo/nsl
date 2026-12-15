library ieee;
use ieee.std_logic_1164.all;

-- Agilex 5 "bulk IO" SERDES implementation of the portable
-- transceiver_cluster contract (see cluster_pkg.vhd).
--
-- Datapath is: HSIO byte LVDS SERDES (nsl_altera.lvds_serdes), 4 bits
-- per core clock cycle, receivers in DPA-FIFO mode; a gearbox and a
-- clock domain crossing to 10-bit words on the word clock; a fabric
-- word aligner; fabric 8b/10b codec.
--
-- HSIO transmitters only serialize by 4, so the periphery runs on a
-- core clock at a quarter of the line rate. The word clock, a tenth
-- of the line rate, comes from the same PLL. Both are frequency
-- locked; words cross between them through small dual-clock FIFOs
-- whose fill level stays put once started. The two clocks are to be
-- treated as asynchronous by timing analysis.
--
-- Receivers pick the best VCO phase by themselves (DPA): the far end
-- must be clocked from the same reference. Word alignment is done on
-- the 10-bit words by sliding a window over two consecutive words,
-- driven by input_delay_aligner as a SERDES bit slip would be.
--
-- Lanes are placed by lane_location_c: each lane names the HSIO byte
-- group it belongs to and the pair index of its TX and RX pins within
-- the byte. Lanes of a group share one byte. Groups are numbered from
-- 0 without gaps. All lanes share one PLL, which must sit in the bank
-- of the bytes, with the reference clock on a pin it can use.
--
-- A lane is either ENCODING_8B10B or ENCODING_PRBS, chosen statically
-- by its configuration. A PRBS lane carries a test pattern instead of a
-- coded stream: the 8b/10b codec is not instantiated and the lane
-- drives nsl_transceiver.prbs.prbs_generator / prbs_checker, one 10-bit
-- word per word clock cycle, in the place of the encoder and decoder.
-- The pattern and the force-error request come from tx_m_i.prbs_*, the
-- expected pattern and the checker restart from rx_s_i.prbs_*, and the
-- checker reports on rx_m_o.prbs_*. TX and RX share the word clock.
--
-- Unlike other bulk IO backends, the pairs of an enabled lane are
-- always instantiated, whatever the loopback mode: they belong to the
-- byte configuration anyway.
--
-- Loopback (lane.config_t.loopback, static per lane). "PCS" is the 8b/10b
-- codec plus the symbol interface, "PMA" is the SERDES + pads.
--   LOOPBACK_NONE         normal operation
--   LOOPBACK_NEAR_END_PCS user TX symbol is registered and returned as the
--                         user RX symbol (looped before the encoder). The
--                         decoder and the receiver are bypassed, the TX pad
--                         keeps transmitting. Errors are 0, align ready is 1.
--   LOOPBACK_NEAR_END_PMA the 10b code word leaving the encoder is fed to
--                         the decoder, bypassing the receiver. The TX pad
--                         keeps transmitting. Align ready is 1.
--   LOOPBACK_FAR_END_PMA  received 4-bit words are sent back on the core
--                         clock, polarity-corrected so the partner gets its
--                         own data back. The RX path keeps working normally
--                         (aligner included), user TX is ignored.
--   LOOPBACK_FAR_END_PCS  the decoded RX symbol feeds the encoder instead
--                         of the user TX symbol. The RX path keeps working
--                         normally, user TX is ignored.
--
-- On a PRBS lane there is no codec, so the PCS loopbacks reduce to:
--   LOOPBACK_NEAR_END_PCS same as NEAR_END_PMA: the generator word is fed to
--                         the checker, bypassing the receiver.
--   LOOPBACK_FAR_END_PCS  the received 10-bit word (after RX polarity
--                         correction) is registered and re-transmitted
--                         instead of the generator's pattern.

library nsl_transceiver, nsl_io, nsl_amba, nsl_line_coding, nsl_clocking,
  nsl_synthesis, nsl_math, nsl_logic, nsl_memory, nsl_altera;
use nsl_math.int_ext.all;
use nsl_amba.apb.all;
use nsl_transceiver.lane.all;
use nsl_transceiver.target.all;
use nsl_altera.lvds_serdes.all;

entity transceiver_cluster_bulkio is
  generic(
    config_c    : nsl_transceiver.cluster.config_t;
    ref_clock_c : integer_vector;
    lane_location_c : integer_vector := null_integer_vector
    );
  port(
    reset_n_i : in std_ulogic;

    ref_clock_i : in std_ulogic_vector(0 to ref_clock_c'length-1);

    lane_tx_o : out nsl_io.diff.diff_pair_vector(0 to config_c.lane_count-1);
    lane_rx_i : in  nsl_io.diff.diff_pair_vector(0 to config_c.lane_count-1);

    lane_tx_clock_o : out std_ulogic_vector(0 to config_c.lane_count-1);
    lane_rx_clock_o : out std_ulogic_vector(0 to config_c.lane_count-1);

    tx_m_i : in  nsl_transceiver.lane.tx_master_vector(0 to config_c.lane_count-1);
    tx_s_o : out nsl_transceiver.lane.tx_slave_vector(0 to config_c.lane_count-1);
    rx_m_o : out nsl_transceiver.lane.rx_master_vector(0 to config_c.lane_count-1);
    rx_s_i : in  nsl_transceiver.lane.rx_slave_vector(0 to config_c.lane_count-1);

    pma_reset_n_i : in std_ulogic_vector(0 to config_c.lane_count-1);

    apb_clock_o   : out std_ulogic;
    apb_reset_n_i : in  std_ulogic;
    apb_m_i       : in  nsl_amba.apb.master_t;
    apb_s_o       : out nsl_amba.apb.slave_t
    );
end entity;

architecture agilex5_serdes of transceiver_cluster_bulkio is

  -- Constants ---------------------------------------------------------------------------
  constant ref_index_c : natural := 0;

  -- Error messages
  constant lane_count_msg_c    : string := "transceiver_cluster/agilex5_serdes: at least one lane is required";
  constant ref_clk_msg_c       : string := "transceiver_cluster/agilex5_serdes: a reference clock is required";
  constant cluster_valid_msg_c : string := "transceiver_cluster/agilex5_serdes: configuration failed target-agnostic consistency check";
  constant encoding_msg_c      : string := "transceiver_cluster/agilex5_serdes: lane encoding must be ENCODING_8B10B or ENCODING_PRBS";
  constant byte_count_msg_c    : string := "transceiver_cluster/agilex5_serdes: lane data_byte_count must be 1";
  constant location_msg_c      : string := "transceiver_cluster/agilex5_serdes: lane_location_c needs a group, a TX pair and a RX pair per lane";
  constant placement_msg_c     : string := "transceiver_cluster/agilex5_serdes: lane placement uses a pair twice or a pair index above 5";
  constant rate_msg_c          : string := "transceiver_cluster/agilex5_serdes: all enabled lanes must have the line rate of lane 0";

  constant ref_clk_ok_c : boolean := ref_index_c < ref_clock_c'length;

  constant code_bits_c : natural := nsl_line_coding.ibm_8b10b.code_word_t'length;
  constant serdes_bits_c : natural := lvds_serdes_word_t'length;

  -- Clocking
  constant ref_hz_c      : positive := config_c.refclks(0).ref_clock_mhz * 1_000_000;
  constant bit_rate_hz_c : positive := config_c.lanes(0).line_rate_mbps * 1_000_000;

  -- Placement -------------------------------------------------------------------------
  constant location_ok_c : boolean := lane_location_c'length >= 3 * config_c.lane_count;

  -- Field k (0: group, 1: TX pair, 2: RX pair) of a lane location
  function location(lane, field : natural) return natural is
  begin
    if not location_ok_c then
      return 0;
    end if;
    return lane_location_c(lane_location_c'low + 3 * lane + field);
  end function;

  function group_count return natural is
    variable ret : natural := 0;
  begin
    for l in 0 to config_c.lane_count-1 loop
      if config_c.lanes(l).enabled and location(l, 0) + 1 > ret then
        ret := location(l, 0) + 1;
      end if;
    end loop;
    return ret;
  end function;

  constant group_count_c : natural := group_count;

  -- Lane using a pair of a group for a field (1: TX, 2: RX), -1 if none
  function pair_lane(group_index, pair, field : natural) return integer is
  begin
    for l in 0 to config_c.lane_count-1 loop
      if config_c.lanes(l).enabled
        and location(l, 0) = group_index
        and location(l, field) = pair then
        return l;
      end if;
    end loop;
    return -1;
  end function;

  function group_usage(group_index : natural) return lvds_serdes_pair_usage_vector is
    variable ret : lvds_serdes_pair_usage_vector(0 to 5) := (others => LVDS_SERDES_UNUSED);
  begin
    for p in ret'range loop
      if pair_lane(group_index, p, 1) >= 0 then
        ret(p) := LVDS_SERDES_TX;
      elsif pair_lane(group_index, p, 2) >= 0 then
        ret(p) := LVDS_SERDES_RX;
      end if;
    end loop;
    return ret;
  end function;

  function placement_ok return boolean is
    variable count : natural;
  begin
    for l in 0 to config_c.lane_count-1 loop
      if config_c.lanes(l).enabled then
        if location(l, 1) > 5 or location(l, 2) > 5 then
          return false;
        end if;
        count := 0;
        for m in 0 to config_c.lane_count-1 loop
          if config_c.lanes(m).enabled and location(m, 0) = location(l, 0) then
            for f in 1 to 2 loop
              if location(m, f) = location(l, 1) then
                count := count + 1;
              end if;
              if location(m, f) = location(l, 2) then
                count := count + 1;
              end if;
            end loop;
          end if;
        end loop;
        -- Each of its two pairs matches itself once
        if count /= 2 then
          return false;
        end if;
      end if;
    end loop;
    return true;
  end function;

  function rate_ok return boolean is
  begin
    for l in 0 to config_c.lane_count-1 loop
      if config_c.lanes(l).enabled
        and config_c.lanes(l).line_rate_mbps /= config_c.lanes(0).line_rate_mbps then
        return false;
      end if;
    end loop;
    return true;
  end function;

  type byte_pads_vector is array(natural range <>) of nsl_io.diff.diff_pair_vector(0 to 5);
  type byte_words_vector is array(natural range <>) of lvds_serdes_word_vector(0 to 5);
  type byte_bits_vector is array(natural range <>) of std_ulogic_vector(0 to 5);

  -- Clocks and resets
  signal s_ref_clk          : std_ulogic;
  signal s_clocks           : lvds_serdes_clocks_t;
  signal s_core_clock       : std_ulogic;
  signal s_word_clock       : std_ulogic;
  signal s_pll_locked       : std_ulogic;
  signal s_core_reset_n     : std_ulogic;
  signal s_word_reset_n     : std_ulogic;

  -- Between lanes and bytes, on the core clock
  signal s_lane_tx_word     : lvds_serdes_word_vector(0 to config_c.lane_count-1);
  signal s_lane_dpa_reset   : std_ulogic_vector(0 to config_c.lane_count-1);
  signal s_lane_fifo_reset  : std_ulogic_vector(0 to config_c.lane_count-1);
  signal s_group_pad        : byte_pads_vector(0 to group_count_c-1);
  signal s_group_rx_word    : byte_words_vector(0 to group_count_c-1);
  signal s_group_dpa_locked : byte_bits_vector(0 to group_count_c-1);

begin

  -- Cluster-level checks ----------------------------------------------------------------
  assert config_c.lane_count >= 1
    report lane_count_msg_c severity failure;

  lane_count_check : nsl_synthesis.assertion.synth_assert
    generic map(
      message_c   => lane_count_msg_c,
      condition_c => config_c.lane_count >= 1
      )
    port map(
      unused_i => '0'
      );

  assert ref_clk_ok_c
    report ref_clk_msg_c severity failure;

  ref_clk_check : nsl_synthesis.assertion.synth_assert
    generic map(
      message_c   => ref_clk_msg_c,
      condition_c => ref_clk_ok_c
      )
    port map(
      unused_i => '0'
      );

  assert nsl_transceiver.cluster.is_valid(config_c)
    report cluster_valid_msg_c severity failure;

  cluster_valid_check : nsl_synthesis.assertion.synth_assert
    generic map(
      message_c   => cluster_valid_msg_c,
      condition_c => nsl_transceiver.cluster.is_valid(config_c)
      )
    port map(
      unused_i => '0'
      );

  assert location_ok_c
    report location_msg_c severity failure;

  location_check : nsl_synthesis.assertion.synth_assert
    generic map(
      message_c   => location_msg_c,
      condition_c => location_ok_c
      )
    port map(
      unused_i => '0'
      );

  assert placement_ok
    report placement_msg_c severity failure;

  placement_check : nsl_synthesis.assertion.synth_assert
    generic map(
      message_c   => placement_msg_c,
      condition_c => placement_ok
      )
    port map(
      unused_i => '0'
      );

  assert rate_ok
    report rate_msg_c severity failure;

  rate_check : nsl_synthesis.assertion.synth_assert
    generic map(
      message_c   => rate_msg_c,
      condition_c => rate_ok
      )
    port map(
      unused_i => '0'
      );

  -- APB: no runtime configuration exists for this backend.
  apb_clock_o <= s_ref_clk;

  csr: nsl_amba.apb.apb_slave
    generic map(
      config_c => nsl_transceiver.cluster.csr_config_c
      )
    port map(
      clock_i => s_ref_clk,
      reset_n_i => apb_reset_n_i,

      apb_i => apb_m_i,
      apb_o => apb_s_o,

      address_o => open,

      w_data_o => open,
      w_mask_o => open,
      w_error_i => '1',
      w_valid_o => open,

      r_data_i => (others => x"00"),
      r_ready_o => open,
      r_error_i => '1'
      );

  -- Common clocking between lanes: one LVDS PLL ---------------------------------------
  s_ref_clk <= ref_clock_i(ref_index_c) when ref_index_c < ref_clock_c'length else '0';

  pll: nsl_altera.lvds_serdes.lvds_serdes_pll
    generic map(
      reference_hz_c => ref_hz_c,
      bit_rate_c => bit_rate_hz_c,
      fabric_divisor_c => code_bits_c
      )
    port map(
      reset_n_i => reset_n_i,
      reference_i => s_ref_clk,
      clocks_o => s_clocks,
      core_clock_o => s_core_clock,
      fabric_clock_o => s_word_clock,
      locked_o => s_pll_locked
      );

  core_reset_sync : nsl_clocking.async.async_edge
    port map(
      clock_i => s_core_clock,
      data_i  => s_pll_locked,
      data_o  => s_core_reset_n
      );

  word_reset_sync : nsl_clocking.async.async_edge
    port map(
      clock_i => s_word_clock,
      data_i  => s_pll_locked,
      data_o  => s_word_reset_n
      );

  -- HSIO bytes -------------------------------------------------------------------------
  groups_gen : for group_idx in 0 to group_count_c-1 generate
    signal s_pad_i      : nsl_io.diff.diff_pair_vector(0 to 5);
    signal s_tx_word    : lvds_serdes_word_vector(0 to 5);
    signal s_dpa_reset  : std_ulogic_vector(0 to 5);
    signal s_fifo_reset : std_ulogic_vector(0 to 5);
  begin

    pairs_gen : for pair_idx in 0 to 5 generate
      constant tx_lane_c : integer := pair_lane(group_idx, pair_idx, 1);
      constant rx_lane_c : integer := pair_lane(group_idx, pair_idx, 2);
    begin
      tx_pair : if tx_lane_c >= 0 generate
        s_tx_word(pair_idx) <= s_lane_tx_word(tx_lane_c);
      end generate;

      no_tx_pair : if tx_lane_c < 0 generate
        s_tx_word(pair_idx) <= (others => '0');
      end generate;

      rx_pair : if rx_lane_c >= 0 generate
        s_pad_i(pair_idx) <= lane_rx_i(rx_lane_c);
        s_dpa_reset(pair_idx) <= s_lane_dpa_reset(rx_lane_c);
        s_fifo_reset(pair_idx) <= s_lane_fifo_reset(rx_lane_c);
      end generate;

      no_rx_pair : if rx_lane_c < 0 generate
        s_pad_i(pair_idx) <= (p => '0', n => '1');
        s_dpa_reset(pair_idx) <= '0';
        s_fifo_reset(pair_idx) <= '0';
      end generate;
    end generate;

    byte: nsl_altera.lvds_serdes.lvds_serdes_byte
      generic map(
        pair_c => group_usage(group_idx)
        )
      port map(
        clocks_i => s_clocks,
        core_clock_i => s_core_clock,

        pad_o => s_group_pad(group_idx),
        pad_i => s_pad_i,

        tx_data_i => s_tx_word,
        rx_data_o => s_group_rx_word(group_idx),

        rx_bitslip_i => (others => '0'),
        rx_bitslip_reset_i => s_fifo_reset,
        rx_dpa_reset_i => s_dpa_reset,
        rx_fifo_reset_i => s_fifo_reset,
        rx_dpa_locked_o => s_group_dpa_locked(group_idx),
        rx_bitslip_max_o => open
        );

  end generate;

  -- Lanes ----------------------------------------------------------------------------------
  lanes_gen : for lane_idx in 0 to config_c.lane_count-1 generate

    lane_enabled : if config_c.lanes(lane_idx).enabled generate

      -- Lane constants and signals
      constant lane_c : nsl_transceiver.lane.config_t := config_c.lanes(lane_idx);

      constant group_c   : natural := location(lane_idx, 0);
      constant tx_pair_c : natural := location(lane_idx, 1);
      constant rx_pair_c : natural := location(lane_idx, 2);

      constant is_prbs_c     : boolean                              := lane_c.encoding = nsl_transceiver.lane.ENCODING_PRBS;
      constant encoding_ok_c : boolean                              := lane_c.encoding = nsl_transceiver.lane.ENCODING_8B10B
                                                                       or is_prbs_c;
      constant bytes_ok_c    : boolean                              := lane_c.data_byte_count = 1;
      constant loopback_c    : nsl_transceiver.lane.loopback_mode_t := lane_c.loopback;

      -- Which parts of the lane are in use in the selected loopback mode.
      --   Receiver to aligner: not in near end modes
      --   Decoder (8b/10b lanes only)              : not in near end PCS
      --   Pattern checker (PRBS lanes only)        : always
      --   TX path (encoder or generator to TX pair): not in far end PMA
      constant has_rx_serdes_c : boolean := loopback_c = nsl_transceiver.lane.LOOPBACK_NONE
                                            or loopback_c = nsl_transceiver.lane.LOOPBACK_FAR_END_PMA
                                            or loopback_c = nsl_transceiver.lane.LOOPBACK_FAR_END_PCS;
      constant has_decoder_c : boolean := not is_prbs_c
                                          and loopback_c /= nsl_transceiver.lane.LOOPBACK_NEAR_END_PCS;
      constant has_tx_c      : boolean := loopback_c /= nsl_transceiver.lane.LOOPBACK_FAR_END_PMA;

      -- Core clock side
      signal s_rx_serdes_word : lvds_serdes_word_t;
      signal s_dpa_locked     : std_ulogic;
      signal s_pma_reset_n    : std_ulogic;
      signal s_rx_ready_core  : std_ulogic;

      -- Word clock side
      signal s_rx_ready       : std_ulogic;
      signal s_enc2ser_code   : nsl_line_coding.ibm_8b10b.code_word_t;  -- Driven by the TX path
      signal s_dec_code_in    : nsl_line_coding.ibm_8b10b.code_word_t;  -- Decoder input

      signal s_tx_symbol        : nsl_line_coding.ibm_8b10b.data_t;  -- From user
      signal s_dec_symbol       : nsl_line_coding.ibm_8b10b.data_t;  -- Decoder output
      signal s_dec_code_err     : std_ulogic;
      signal s_dec_disp_err     : std_ulogic;
      signal s_loop_symbol      : nsl_line_coding.ibm_8b10b.data_t;  -- Near end PCS loop register
      signal s_rx_symbol        : nsl_line_coding.ibm_8b10b.data_t;  -- To user
      signal s_code_err         : std_ulogic;
      signal s_disp_err         : std_ulogic;
      signal s_user_align_ready : std_ulogic;                        -- To user
      signal s_align_valid      : std_ulogic;                        -- To the aligner

      -- PRBS lanes only
      signal s_prbs_rx_word : std_ulogic_vector(0 to code_bits_c-1);  -- Checker input, oldest bit first
      signal s_prbs_locked  : std_ulogic;
      signal s_prbs_error   : std_ulogic;

    begin

      -- Lane checks
      assert encoding_ok_c report encoding_msg_c severity failure;
      encoding_check : nsl_synthesis.assertion.synth_assert
        generic map(message_c => encoding_msg_c, condition_c => encoding_ok_c)
        port map(unused_i     => '0');

      assert bytes_ok_c report byte_count_msg_c severity failure;
      bytes_check : nsl_synthesis.assertion.synth_assert
        generic map(message_c => byte_count_msg_c, condition_c => bytes_ok_c)
        port map(unused_i     => '0');

      symbol_in : if not is_prbs_c generate
      begin
        s_tx_symbol.data    <= tx_m_i(lane_idx).data(0);
        s_tx_symbol.control <= tx_m_i(lane_idx).aux(0)(0);
      end generate;

      lane_tx_o(lane_idx) <= s_group_pad(group_c)(tx_pair_c);
      s_rx_serdes_word <= s_group_rx_word(group_c)(rx_pair_c);

      -- Receiver bring-up, on the core clock ----------------------------------------------
      -- The DPA circuit is reset until the PLL is locked and the lane
      -- out of reset, then left to find its phase. Once it reports a
      -- lock, the receiver FIFO is recentered and the receiver
      -- declared ready.
      rx_bringup : block
        type state_t is (ST_DPA_RESET, ST_WAIT_LOCK, ST_FIFO_RESET, ST_READY);
        constant reset_cycles_c : natural := 16;

        type regs_t is
        record
          state : state_t;
          count : natural range 0 to reset_cycles_c-1;
        end record;

        signal r, rin : regs_t;
        signal s_dpa_locked_async : std_ulogic_vector(0 downto 0);
        signal s_dpa_locked_sync  : std_ulogic_vector(0 downto 0);
      begin

        pma_reset_sync : nsl_clocking.async.async_edge
          port map(
            clock_i => s_core_clock,
            data_i  => pma_reset_n_i(lane_idx),
            data_o  => s_pma_reset_n
            );

        s_dpa_locked_async(0) <= s_group_dpa_locked(group_c)(rx_pair_c);

        dpa_locked_sync : nsl_clocking.async.async_sampler
          generic map(
            cycle_count_c => 2,
            data_width_c => 1
            )
          port map(
            clock_i => s_core_clock,
            data_i  => s_dpa_locked_async,
            data_o  => s_dpa_locked_sync
            );

        s_dpa_locked <= s_dpa_locked_sync(0);

        regs : process(s_core_clock, s_core_reset_n, s_pma_reset_n)
        begin
          if rising_edge(s_core_clock) then
            r <= rin;
          end if;

          if s_core_reset_n = '0' or s_pma_reset_n = '0' then
            r.state <= ST_DPA_RESET;
            r.count <= reset_cycles_c-1;
          end if;
        end process;

        transition : process(r, s_dpa_locked)
        begin
          rin <= r;

          case r.state is
            when ST_DPA_RESET =>
              if r.count /= 0 then
                rin.count <= r.count - 1;
              else
                rin.state <= ST_WAIT_LOCK;
              end if;

            when ST_WAIT_LOCK =>
              if s_dpa_locked = '1' then
                rin.state <= ST_FIFO_RESET;
                rin.count <= reset_cycles_c-1;
              end if;

            when ST_FIFO_RESET =>
              if r.count /= 0 then
                rin.count <= r.count - 1;
              else
                rin.state <= ST_READY;
              end if;

            when ST_READY =>
              null;
          end case;
        end process;

        moore : process(r)
        begin
          s_lane_dpa_reset(lane_idx) <= '0';
          s_lane_fifo_reset(lane_idx) <= '0';
          s_rx_ready_core <= '0';

          case r.state is
            when ST_DPA_RESET =>
              s_lane_dpa_reset(lane_idx) <= '1';
              s_lane_fifo_reset(lane_idx) <= '1';
            when ST_WAIT_LOCK =>
              s_lane_fifo_reset(lane_idx) <= '1';
            when ST_FIFO_RESET =>
              s_lane_fifo_reset(lane_idx) <= '1';
            when ST_READY =>
              s_rx_ready_core <= '1';
          end case;
        end process;

      end block;

      rx_ready_sync : nsl_clocking.async.async_edge
        port map(
          clock_i => s_word_clock,
          data_i  => s_rx_ready_core,
          data_o  => s_rx_ready
          );

      -- Receiver to aligner --------------------------------------------------------------
      rx_serdes_path : if has_rx_serdes_c generate

        constant fifo_c : nsl_memory.fifo.fifo_config_t := nsl_memory.fifo.fifo_config(
          data_width => code_bits_c,
          word_count => 8,
          clock_count => 2,
          counters => true);

        signal s_gear_word      : std_ulogic_vector(0 to code_bits_c-1);
        signal s_gear_valid     : std_ulogic;
        signal s_fifo_in        : std_ulogic_vector(code_bits_c-1 downto 0);
        signal s_fifo_out       : std_ulogic_vector(code_bits_c-1 downto 0);
        signal s_fifo_valid     : std_ulogic;
        signal s_fifo_available : integer range 0 to fifo_c.word_count;
        signal s_fifo_reset_n   : std_ulogic;
        signal s_started        : std_ulogic;
        signal s_ser2dec_code   : nsl_line_coding.ibm_8b10b.code_word_t;
        signal s_slip_shift     : std_ulogic;
        signal s_slip_mark      : std_ulogic;
        signal s_align_ready    : std_ulogic;

        -- Oldest bit first, previous word then current one
        signal s_window_stream  : std_ulogic_vector(0 to 2*code_bits_c-1);
        signal s_slip_count     : natural range 0 to code_bits_c-1;

      begin

        -- 4 bits per core clock cycle to a 10-bit word 2 cycles out of 5
        rx_gearbox : nsl_logic.gearbox.gearbox_widen
          generic map(
            input_width_c => serdes_bits_c,
            output_width_c => code_bits_c
            )
          port map(
            clock_i => s_core_clock,
            reset_n_i => s_core_reset_n,
            in_i => s_rx_serdes_word,
            in_valid_i => '1',
            out_o => s_gear_word,
            out_valid_o => s_gear_valid
            );

        fifo_in : for i in 0 to code_bits_c-1 generate
          s_fifo_in(i) <= s_gear_word(i);
        end generate;

        s_fifo_reset_n <= s_core_reset_n and s_rx_ready_core;

        -- One word per word clock cycle once a few are buffered
        rx_fifo : nsl_memory.fifo.fifo_auto
          generic map(
            config_c => fifo_c
            )
          port map(
            reset_n_i => s_fifo_reset_n,
            clock_i(0) => s_core_clock,
            clock_i(1) => s_word_clock,

            out_data_o => s_fifo_out,
            out_ready_i => s_started,
            out_valid_o => s_fifo_valid,
            out_available_min_o => s_fifo_available,
            out_available_o => open,

            in_data_i => s_fifo_in,
            in_valid_i => s_gear_valid,
            in_ready_o => open,
            in_free_o => open
            );

        -- Word slipper: the aligner moves the 10-bit window over the
        -- stream one bit at a time, s_slip_mark is high once per turn.
        slipper : process(s_word_clock, s_word_reset_n)
        begin
          if rising_edge(s_word_clock) then
            if s_fifo_available >= 3 then
              s_started <= '1';
            end if;

            s_window_stream(0 to code_bits_c-1) <= s_window_stream(code_bits_c to 2*code_bits_c-1);
            for i in 0 to code_bits_c-1 loop
              s_window_stream(code_bits_c+i) <= s_fifo_out(i) and s_fifo_valid and s_started;
            end loop;

            if s_slip_shift = '1' then
              if s_slip_count = 0 then
                s_slip_count <= code_bits_c-1;
              else
                s_slip_count <= s_slip_count - 1;
              end if;
            end if;

            if s_rx_ready = '0' then
              s_started <= '0';
              s_slip_count <= code_bits_c-1;
            end if;
          end if;

          if s_word_reset_n = '0' then
            s_started <= '0';
            s_slip_count <= code_bits_c-1;
          end if;
        end process;

        s_slip_mark <= '1' when s_slip_count = 0 else '0';

        window : for i in 0 to code_bits_c-1 generate
          s_ser2dec_code(i) <= s_window_stream(code_bits_c-1 - s_slip_count + i);
        end generate;

        aligner : nsl_io.delay.input_delay_aligner
          generic map(
            stabilization_delay_c => 8,
            stabilization_cycle_c => 8
            )
          port map(
            clock_i   => s_word_clock,
            reset_n_i => s_rx_ready,

            delay_shift_o  => open,
            delay_mark_i   => '1',
            serdes_shift_o => s_slip_shift,
            serdes_mark_i  => s_slip_mark,

            restart_i => rx_s_i(lane_idx).align_trigger,
            valid_i   => s_align_valid,
            ready_o   => s_align_ready
            );

        s_user_align_ready <= s_align_ready;

        invert_in : if lane_c.polarity_invert_rx generate
          s_dec_code_in <= not s_ser2dec_code;
        end generate;

        not_invert_in : if not lane_c.polarity_invert_rx generate
          s_dec_code_in <= s_ser2dec_code;
        end generate;

      end generate;  -- rx_serdes_path

      -- What tells the aligner the current sampling point is good. An
      -- 8b/10b lane's protocol adapter says so through control(0). A PRBS
      -- lane has no adapter-side symbol to judge, so it is the checker:
      -- a pattern is being looked for and this word was predicted.
      align_valid_adapter : if not is_prbs_c generate
      begin
        s_align_valid <= tx_m_i(lane_idx).control(0);
      end generate;

      align_valid_prbs : if is_prbs_c generate
      begin
        s_align_valid <= nsl_transceiver.prbs.is_active(rx_s_i(lane_idx).prbs_select)
                         and not s_prbs_error;
      end generate;

      -- Near end modes: the receiver is bypassed, there is nothing to align
      no_rx_serdes_path : if not has_rx_serdes_c generate
      begin
        s_user_align_ready <= '1';
      end generate;

      -- Decoder ----------------------------------------------------------------------------
      decoder_path : if has_decoder_c generate
      begin
        ibm_8b10b_decoder_1 : nsl_line_coding.ibm_8b10b.ibm_8b10b_decoder
          generic map (
            implementation_c => "logic")
          port map (
            clock_i           => s_word_clock,
            reset_n_i         => s_word_reset_n,
            valid_i           => '1',
            data_i            => s_dec_code_in,
            data_o            => s_dec_symbol,
            code_error_o      => s_dec_code_err,
            disparity_error_o => s_dec_disp_err
            );
      end generate;

      -- Pattern checker -------------------------------------------------------------------
      checker_path : if is_prbs_c generate
      begin
        checker_in : for i in 0 to code_bits_c-1 generate
          s_prbs_rx_word(i) <= s_dec_code_in(i);
        end generate;

        prbs_checker_1 : nsl_transceiver.prbs.prbs_checker
          generic map (
            bit_count_c => code_bits_c)
          port map (
            clock_i           => s_word_clock,
            reset_n_i         => s_word_reset_n,
            mode_i            => rx_s_i(lane_idx).prbs_select,
            restart_i         => rx_s_i(lane_idx).prbs_error_reset,
            data_i            => s_prbs_rx_word,
            valid_i           => '1',
            locked_o          => s_prbs_locked,
            error_o           => s_prbs_error,
            error_bit_count_o => open
            );
      end generate;

      -- Near end PMA: the decoder is fed by the encoder instead of the receiver.
      -- Near end PCS on a PRBS lane has no codec to loop around, so it is the
      -- same loop.
      dec_in_loopback : if loopback_c = nsl_transceiver.lane.LOOPBACK_NEAR_END_PMA
                           or (is_prbs_c and loopback_c = nsl_transceiver.lane.LOOPBACK_NEAR_END_PCS) generate
      begin
        s_dec_code_in <= s_enc2ser_code;
      end generate;

      -- RX symbol seen by the user ---------------------------------------------------------
      rx_user_loopback_pcs : if not is_prbs_c
                                and loopback_c = nsl_transceiver.lane.LOOPBACK_NEAR_END_PCS generate
      begin
        loop_reg : process(s_word_clock)
        begin
          if rising_edge(s_word_clock) then
            s_loop_symbol <= s_tx_symbol;
          end if;
        end process;

        s_rx_symbol <= s_loop_symbol;
        s_code_err  <= '0';
        s_disp_err  <= '0';
      end generate;

      rx_user_decoder : if not is_prbs_c
                           and loopback_c /= nsl_transceiver.lane.LOOPBACK_NEAR_END_PCS generate
      begin
        s_rx_symbol <= s_dec_symbol;
        s_code_err  <= s_dec_code_err;
        s_disp_err  <= s_dec_disp_err;
      end generate;

      -- TX path (encoder or generator, to the TX pair) -------------------------------------
      tx_path : if has_tx_c generate

        constant fifo_c : nsl_memory.fifo.fifo_config_t := nsl_memory.fifo.fifo_config(
          data_width => code_bits_c,
          word_count => 8,
          clock_count => 2,
          counters => true);

        signal s_enc_symbol             : nsl_line_coding.ibm_8b10b.data_t;  -- Encoder input
        signal s_enc2ser_processed_code : nsl_line_coding.ibm_8b10b.code_word_t;
        signal s_fifo_out               : std_ulogic_vector(code_bits_c-1 downto 0);
        signal s_fifo_valid             : std_ulogic;
        signal s_fifo_ready             : std_ulogic;
        signal s_fifo_available         : integer range 0 to fifo_c.word_count;
        signal s_gear_in                : std_ulogic_vector(0 to code_bits_c-1);
        signal s_gear_ready             : std_ulogic;
        signal s_gear_in_valid          : std_ulogic;
        signal s_gear_word              : lvds_serdes_word_t;
        signal s_gear_valid             : std_ulogic;
        signal s_started                : std_ulogic;

      begin

        encoder_path : if not is_prbs_c generate
        begin
          -- Encoder input: user, or the decoded RX symbol for far end PCS loopback
          enc_in_user : if loopback_c /= nsl_transceiver.lane.LOOPBACK_FAR_END_PCS generate
            s_enc_symbol <= s_tx_symbol;
          end generate;

          enc_in_loopback : if loopback_c = nsl_transceiver.lane.LOOPBACK_FAR_END_PCS generate
            s_enc_symbol <= s_dec_symbol;
          end generate;

          ibm_8b10b_encoder_1 : nsl_line_coding.ibm_8b10b.ibm_8b10b_encoder
            generic map (
              implementation_c => "logic")
            port map (
              clock_i   => s_word_clock,
              reset_n_i => s_word_reset_n,
              valid_i   => '1',
              data_i    => s_enc_symbol,
              data_o    => s_enc2ser_code
              );
        end generate;

        -- Pattern generator: the word is oldest bit first, and index i of
        -- the code word is what goes on the line i-th, so the two are
        -- connected index for index.
        generator_path : if is_prbs_c
                            and loopback_c /= nsl_transceiver.lane.LOOPBACK_FAR_END_PCS generate
          signal s_prbs_tx_word : std_ulogic_vector(0 to code_bits_c-1);
        begin
          prbs_generator_1 : nsl_transceiver.prbs.prbs_generator
            generic map (
              bit_count_c => code_bits_c)
            port map (
              clock_i       => s_word_clock,
              reset_n_i     => s_word_reset_n,
              mode_i        => tx_m_i(lane_idx).prbs_select,
              force_error_i => tx_m_i(lane_idx).prbs_force_error,
              ready_i       => '1',
              data_o        => s_prbs_tx_word,
              valid_o       => open
              );

          generator_out : for i in 0 to code_bits_c-1 generate
            s_enc2ser_code(i) <= s_prbs_tx_word(i);
          end generate;
        end generate;

        -- Far end PCS on a PRBS lane: send back what was received
        prbs_far_pcs : if is_prbs_c
                          and loopback_c = nsl_transceiver.lane.LOOPBACK_FAR_END_PCS generate
        begin
          far_pcs_reg : process(s_word_clock)
          begin
            if rising_edge(s_word_clock) then
              s_enc2ser_code <= s_dec_code_in;
            end if;
          end process;
        end generate;

        invert_out : if lane_c.polarity_invert_tx generate
          s_enc2ser_processed_code <= not s_enc2ser_code;
        end generate;

        not_invert_out : if not lane_c.polarity_invert_tx generate
          s_enc2ser_processed_code <= s_enc2ser_code;
        end generate;

        -- One word per word clock cycle in, taken 2 core clock cycles
        -- out of 5 once a few are buffered
        tx_fifo : nsl_memory.fifo.fifo_auto
          generic map(
            config_c => fifo_c
            )
          port map(
            reset_n_i => s_pll_locked,
            clock_i(0) => s_word_clock,
            clock_i(1) => s_core_clock,

            out_data_o => s_fifo_out,
            out_ready_i => s_fifo_ready,
            out_valid_o => s_fifo_valid,
            out_available_min_o => s_fifo_available,
            out_available_o => open,

            in_data_i => s_enc2ser_processed_code,
            in_valid_i => '1',
            in_ready_o => open,
            in_free_o => open
            );

        start : process(s_core_clock, s_core_reset_n)
        begin
          if rising_edge(s_core_clock) then
            if s_fifo_available >= 3 then
              s_started <= '1';
            end if;
          end if;

          if s_core_reset_n = '0' then
            s_started <= '0';
          end if;
        end process;

        s_fifo_ready <= s_started and s_gear_ready;
        s_gear_in_valid <= s_started and s_fifo_valid;

        gear_in : for i in 0 to code_bits_c-1 generate
          s_gear_in(i) <= s_fifo_out(i);
        end generate;

        -- A 10-bit word to 4 bits per core clock cycle
        tx_gearbox : nsl_logic.gearbox.gearbox_narrow
          generic map(
            input_width_c => code_bits_c,
            output_width_c => serdes_bits_c
            )
          port map(
            clock_i => s_core_clock,
            reset_n_i => s_core_reset_n,
            in_i => s_gear_in,
            in_valid_i => s_gear_in_valid,
            in_ready_o => s_gear_ready,
            out_o => s_gear_word,
            out_valid_o => s_gear_valid
            );

        s_lane_tx_word(lane_idx) <= s_gear_word when s_gear_valid = '1' else (others => '0');

      end generate;  -- tx_path

      -- Far end PMA: the TX pair is fed by the RX pair. The logical stream
      -- is what the RX path would decode, so the inversion is
      -- rx_invert xor tx_invert.
      tx_far_pma : if loopback_c = nsl_transceiver.lane.LOOPBACK_FAR_END_PMA generate
      begin
        far_pma_reg : process(s_core_clock)
        begin
          if rising_edge(s_core_clock) then
            if lane_c.polarity_invert_rx = lane_c.polarity_invert_tx then
              s_lane_tx_word(lane_idx) <= s_rx_serdes_word;
            else
              s_lane_tx_word(lane_idx) <= not s_rx_serdes_word;
            end if;
          end if;
        end process;
      end generate;

      -- Lane record outputs ------------------------------------------------------------------
      -- Clocks to the user
      lane_tx_clock_o(lane_idx) <= s_word_clock;
      lane_rx_clock_o(lane_idx) <= s_word_clock;

      tx_s_o(lane_idx).ready    <= s_word_reset_n;
      tx_s_o(lane_idx).pll_lock <= s_pll_locked;
      tx_s_o(lane_idx).status   <= (others => '0');

      rx_out_8b10b : if not is_prbs_c generate
      begin
        rx_m_o(lane_idx).data <= (
          0      => s_rx_symbol.data,
          others => (others => '-')
          );
        rx_m_o(lane_idx).aux <= (
          0      => (0 => s_rx_symbol.control, 1 => s_code_err, 2 => s_disp_err, others => '0'),
          others => (others => '-')
          );
        rx_m_o(lane_idx).prbs_locked <= '-';
        rx_m_o(lane_idx).prbs_error  <= '-';
      end generate;

      -- A PRBS lane's data bus carries nothing
      rx_out_prbs : if is_prbs_c generate
      begin
        rx_m_o(lane_idx).data        <= (others => (others => '-'));
        rx_m_o(lane_idx).aux         <= (others => (others => '-'));
        rx_m_o(lane_idx).prbs_locked <= s_prbs_locked;
        rx_m_o(lane_idx).prbs_error  <= s_prbs_error;
      end generate;
      rx_m_o(lane_idx).valid           <= '1';
      rx_m_o(lane_idx).pma_lock        <= s_rx_ready;
      rx_m_o(lane_idx).pcs_aligned     <= s_user_align_ready;
      rx_m_o(lane_idx).clock_corrected <= '0';  -- No clock correction for
                                                -- SERDES backend
      rx_m_o(lane_idx).elec_idle       <= '0';
      rx_m_o(lane_idx).status          <= (others => '-');

    end generate;  -- lane_enabled

    lane_disabled : if not config_c.lanes(lane_idx).enabled generate
    begin
      lane_tx_o(lane_idx).p     <= '0';
      lane_tx_o(lane_idx).n     <= '1';
      lane_tx_clock_o(lane_idx) <= '0';
      lane_rx_clock_o(lane_idx) <= '0';
      s_lane_tx_word(lane_idx)  <= (others => '0');
      s_lane_dpa_reset(lane_idx) <= '0';
      s_lane_fifo_reset(lane_idx) <= '0';
      tx_s_o(lane_idx)          <= nsl_transceiver.lane.null_tx_slave_c;
      rx_m_o(lane_idx)          <= nsl_transceiver.lane.null_rx_master_c;
    end generate;

  end generate;  -- lanes_gen

end architecture agilex5_serdes;
