library ieee;
use ieee.std_logic_1164.all;

-- Ultrascale Plus "bulk IO" SERDES implementation of the portable
-- transceiver_cluster contract (see cluster_pkg.vhd).
--
-- Datapath is: ISERDESE3/OSERDESE3 based DDR 10:1 SERDES
-- (nsl_io.serdes), input_delay_variable based bit aligner, and fabric 8b/10b codec.
--
-- A lane is either ENCODING_8B10B or ENCODING_PRBS, chosen statically
-- by its configuration. A PRBS lane carries a test pattern instead of a
-- coded stream: the 8b/10b codec is not instantiated and the lane
-- drives nsl_transceiver.prbs.prbs_generator / prbs_checker, one 10-bit
-- SERDES word per parallel clock, in the place of the encoder and
-- decoder. Everything between the code word and the pads (polarity,
-- SERDES, aligner, pads) is shared with the 8b/10b lane. The pattern
-- and the force-error request come from tx_m_i.prbs_*, the expected
-- pattern and the checker restart from rx_s_i.prbs_*, and the checker
-- reports on rx_m_o.prbs_*. TX and RX share the parallel clock, so
-- nothing here crosses a clock domain.
--
-- Hardware bypassed by the selected loopback mode is not instantiated.
--
-- Loopback (lane.config_t.loopback, static per lane). "PCS" is the 8b/10b
-- codec plus the symbol interface, "PMA" is the SERDES + pads.
--   LOOPBACK_NONE         normal operation
--   LOOPBACK_NEAR_END_PCS user TX symbol is registered and returned as the
--                         user RX symbol (looped before the encoder). The
--                         decoder, SERDES and RX pad are bypassed, the TX pad
--                         keeps transmitting. Errors are 0, align ready is 1.
--   LOOPBACK_NEAR_END_PMA the 10b code word leaving the encoder is fed to
--                         the decoder, bypassing SERDES, input_delay_variable and pads
--                         (the 8b/10b logic is tested, not the IO). The TX
--                         pad keeps transmitting. Align ready is 1.
--   LOOPBACK_FAR_END_PMA  the RX pad net drives the TX pad directly in
--                         fabric, polarity-corrected so the partner gets its
--                         own data back. The RX path keeps working normally
--                         (aligner included), user TX is ignored.
--   LOOPBACK_FAR_END_PCS  the decoded RX symbol feeds the encoder instead
--                         of the user TX symbol. The RX path keeps working
--                         normally, user TX is ignored. There is no rate
--                         matching: the RX word clock is the local clock, not
--                         the partner's.
--
-- On a PRBS lane there is no codec, so the PCS loopbacks reduce to:
--   LOOPBACK_NEAR_END_PCS same as NEAR_END_PMA: the generator word is fed to
--                         the checker, bypassing SERDES and pads.
--   LOOPBACK_FAR_END_PCS  the received 10-bit word (after RX polarity
--                         correction) is registered and re-transmitted
--                         instead of the generator's pattern.

library nsl_transceiver, nsl_io, nsl_amba, nsl_line_coding, nsl_clocking, nsl_synthesis, nsl_math;
use nsl_math.int_ext.all;
use nsl_amba.apb.all;
use nsl_clocking.pll.all;
use nsl_clocking.pll_backend.all;
use nsl_transceiver.lane.all;
use nsl_transceiver.target.all;

library unisim;
use unisim.vcomponents.all;

entity transceiver_cluster_bulkio is
  generic(
    config_c    : nsl_transceiver.cluster.config_t;
    ref_clock_c : integer_vector;
    -- Unused, lanes are placed by their pins alone on this target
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

architecture ultrascaleplus_serdes of transceiver_cluster_bulkio is

  -- Constants ---------------------------------------------------------------------------
  constant ref_index_c : natural := 0;

  -- Error messages
  constant lane_count_msg_c    : string := "transceiver_cluster/ultrascaleplus_serdes: at least one lane is required";
  constant ref_clk_msg_c       : string := "transceiver_cluster/ultrascaleplus_serdes: a reference clock is required";
  constant cluster_valid_msg_c : string := "transceiver_cluster/ultrascaleplus_serdes: configuration failed target-agnostic consistency check";
  constant encoding_msg_c      : string := "transceiver_cluster/ultrascaleplus_serdes: lane encoding must be ENCODING_8B10B or ENCODING_PRBS";
  constant byte_count_msg_c    : string := "transceiver_cluster/ultrascaleplus_serdes: lane data_byte_count must be 1";

  constant ref_clk_ok_c : boolean := ref_index_c < ref_clock_c'length;

  -- True when at least one enabled lane instantiates an RX SERDES path
  -- (input_delay_variable + ISERDES), i.e. when an delay_reference is needed.
  function uses_idelay(cfg : nsl_transceiver.cluster.config_t) return boolean is
  begin
    for i in 0 to cfg.lane_count-1 loop
      if cfg.lanes(i).enabled
        and cfg.lanes(i).loopback /= nsl_transceiver.lane.LOOPBACK_NEAR_END_PCS
        and cfg.lanes(i).loopback /= nsl_transceiver.lane.LOOPBACK_NEAR_END_PMA then
        return true;
      end if;
    end loop;
    return false;
  end function;

  constant idelay_used_c : boolean := uses_idelay(config_c);

  -- Clocking
  constant ref_hz_c            : positive := config_c.refclks(0).ref_clock_mhz * 1_000_000;
  constant serial_clock_hz_c   : positive := positive(real(config_c.lanes(0).line_rate_mbps) / 2.0) * 1_000_000;
  constant parallel_clock_hz_c : positive := positive(real(config_c.lanes(0).line_rate_mbps) / 2.0) * 200_000;  
  constant gearbox_clock_hz_c  : positive := positive(real(config_c.lanes(0).line_rate_mbps) / 2.0) * 250_000;

  signal s_ref_clk               : std_ulogic;
  signal s_gearbox_clock         : std_ulogic;
  signal s_gearbox_clock_buff    : std_ulogic;
  signal s_serial_clock          : std_ulogic;
  signal s_serial_clock_buff     : std_ulogic;
  signal s_parallel_clock        : std_ulogic;
  signal s_parallel_clock_buff   : std_ulogic;
  signal s_domain_a_pll_locked   : std_ulogic;
  signal s_general_reset_sync_n  : std_ulogic;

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

  -- Common Clocking between lanes: MMCM, BUFGCE_DIV, BUFGCE  -------------------------------------------------
  s_ref_clk <= ref_clock_i(ref_index_c) when ref_index_c < ref_clock_c'length else '0';

  domain_a_pll_inst : nsl_clocking.pll.pll_multi
    generic map (
      config_c         => pll_config(
        implementation => pll_implementation_id("MMCM"),
        input_hz       => ref_hz_c,
        o0             => pll_output(parallel_clock_hz_c, 0, true),
        o1             => pll_output(serial_clock_hz_c)
        )
      )
    port map (
      clock_i    => s_ref_clk,
      clock_o(0) => s_parallel_clock,
      clock_o(1) => s_serial_clock,
      reset_n_i  => reset_n_i,
      locked_o   => s_domain_a_pll_locked
      );  

  general_reset_sync : nsl_clocking.async.async_edge
    port map(
      clock_i => s_parallel_clock_buff,
      data_i  => s_domain_a_pll_locked,
      data_o  => s_general_reset_sync_n
      );

  -- The SERDES bit clock and its divided gearbox clock come out of a pair
  -- of BUFGCE_DIV fed by the same MMCM output and released together: a
  -- plain BUFGCE for the bit clock does not match the insertion delay of
  -- the BUFGCE_DIV, and breaks the CLK to CLKDIV skew limit of the
  -- SERDES (UG571, component mode clocking). Their nets also share a
  -- clock delay group of their own (transceiver_cluster_usp_bulkio.tcl),
  -- which finds them by instance name.
  nsl_usp_bulkio_bit_bufg : BUFGCE_DIV
    generic map (
      BUFGCE_DIVIDE => 1,
      IS_CE_INVERTED => '0',
      IS_CLR_INVERTED => '1',
      IS_I_INVERTED => '0',
      SIM_DEVICE => "ULTRASCALE_PLUS"
      )
    port map (
      O => s_serial_clock_buff,
      CE => '1',
      CLR => s_domain_a_pll_locked,
      I => s_serial_clock
      );

  BUFGCE_inst1 : BUFGCE
    generic map (
      CE_TYPE => "SYNC",               
      IS_CE_INVERTED => '0',           
      IS_I_INVERTED => '0',            
      SIM_DEVICE => "ULTRASCALE_PLUS"  
      )
    port map (
      O => s_parallel_clock_buff,   
      CE => '1', 
      I => s_parallel_clock
      );    

  nsl_usp_bulkio_div_bufg : BUFGCE_DIV
    generic map (
      BUFGCE_DIVIDE => 4,
      IS_CE_INVERTED => '0',           
      IS_CLR_INVERTED => '1',          
      IS_I_INVERTED => '0',            
      SIM_DEVICE => "ULTRASCALE_PLUS"  
      )
    port map (
      O => s_gearbox_clock_buff,     
      CE => '1',   
      CLR => s_domain_a_pll_locked, 
      I => s_serial_clock
      );
  
  -- Lanes ----------------------------------------------------------------------------------
  lanes_gen : for lane_idx in 0 to config_c.lane_count-1 generate

    lane_enabled : if config_c.lanes(lane_idx).enabled generate

      -- Lane constants and signals
      constant lane_c : nsl_transceiver.lane.config_t := config_c.lanes(lane_idx);

      constant is_prbs_c     : boolean                              := lane_c.encoding = nsl_transceiver.lane.ENCODING_PRBS;
      constant encoding_ok_c : boolean                              := lane_c.encoding = nsl_transceiver.lane.ENCODING_8B10B
                                                                       or is_prbs_c;
      constant bytes_ok_c    : boolean                              := lane_c.data_byte_count = 1;
      constant loopback_c    : nsl_transceiver.lane.loopback_mode_t := lane_c.loopback;

      -- Which parts of the lane exist in the selected loopback mode. Hardware
      -- that the mode bypasses is not instantiated.
      --   RX SERDES path (pad, input_delay_variable, ISERDES, aligner): not in near end modes
      --   Decoder                                        : not in near end PCS
      --   TX path (encoder, OSERDES)                     : not in far end PMA
      --   TX pad                                         : always
      constant has_rx_serdes_c : boolean := loopback_c = nsl_transceiver.lane.LOOPBACK_NONE
                                            or loopback_c = nsl_transceiver.lane.LOOPBACK_FAR_END_PMA
                                            or loopback_c = nsl_transceiver.lane.LOOPBACK_FAR_END_PCS;
      --   Decoder (8b/10b lanes only)                    : not in near end PCS
      --   Pattern checker (PRBS lanes only)              : always
      --   Pattern generator (PRBS lanes only)            : with the TX path, except far end PCS
      constant has_decoder_c : boolean := not is_prbs_c
                                          and loopback_c /= nsl_transceiver.lane.LOOPBACK_NEAR_END_PCS;
      -- The checker looks at the SERDES word, or at the generator's word
      -- when the SERDES is bypassed.
      constant code_bits_c   : natural := nsl_line_coding.ibm_8b10b.code_word_t'length;
      constant has_tx_c      : boolean := loopback_c /= nsl_transceiver.lane.LOOPBACK_FAR_END_PMA;

      -- Signals shared between the sections below. Each one is driven in
      -- every mode where it is read.
      signal s_data_p2m_se  : std_ulogic;  -- RX pad net, driven by the RX SERDES path
      signal s_pad_tx_se    : std_ulogic;  -- TX pad source
      signal s_enc2ser_code : nsl_line_coding.ibm_8b10b.code_word_t;  -- Driven by the TX path
      signal s_dec_code_in  : nsl_line_coding.ibm_8b10b.code_word_t;  -- Decoder input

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

      -- RX SERDES path ---------------------------------------------------------------------
      rx_serdes_path : if has_rx_serdes_c generate

        signal s_ser2dec_code : nsl_line_coding.ibm_8b10b.code_word_t;
        signal s_delay_shift  : std_ulogic;
        signal s_delay_mark   : std_ulogic;
        signal s_slip_shift   : std_ulogic;
        signal s_slip_mark    : std_ulogic;
        signal s_delayed_data : std_ulogic;
        signal s_align_ready  : std_ulogic;

      begin

        pad_diff_input_1 : nsl_io.pad.pad_diff_input
          generic map (
            diff_term => true,
            is_clock  => false,
            invert    => false)
          port map (
            p_diff => lane_rx_i(lane_idx),
            p_se   => s_data_p2m_se
            );

        delayer : nsl_io.delay.input_delay_variable
          port map(
            clock_i      => s_parallel_clock_buff,
            line_clock_i => s_gearbox_clock_buff,
            reset_n_i    => s_general_reset_sync_n,
            mark_o       => s_delay_mark,
            shift_i      => s_delay_shift,
            data_i       => s_data_p2m_se,
            data_o       => s_delayed_data
            );

        serdes_ddr10_input_1 : nsl_io.serdes.serdes_ddr10_input
          generic map (
            left_to_right_c => false)
          port map (
            bit_clock_i     => s_serial_clock_buff,
            word_clock_i    => s_parallel_clock_buff,
            gearbox_clock_i => s_gearbox_clock_buff,
            reset_n_i       => s_general_reset_sync_n,
            serial_i        => s_delayed_data,
            parallel_o      => s_ser2dec_code,
            bitslip_i       => s_slip_shift,
            mark_o          => s_slip_mark
            );

        aligner : nsl_io.delay.input_delay_aligner
          generic map(
            stabilization_delay_c => 8,
            stabilization_cycle_c => 8,
            delay_tap_count_max_c => 512
            )
          port map(
            clock_i   => s_parallel_clock_buff,
            reset_n_i => s_general_reset_sync_n,

            delay_shift_o  => s_delay_shift,
            delay_mark_i   => s_delay_mark,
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

      -- Near end modes: the SERDES is bypassed, there is nothing to align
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
            clock_i           => s_parallel_clock_buff,
            reset_n_i         => s_general_reset_sync_n,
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
            clock_i           => s_parallel_clock_buff,
            reset_n_i         => s_general_reset_sync_n,
            mode_i            => rx_s_i(lane_idx).prbs_select,
            restart_i         => rx_s_i(lane_idx).prbs_error_reset,
            data_i            => s_prbs_rx_word,
            valid_i           => '1',
            locked_o          => s_prbs_locked,
            error_o           => s_prbs_error,
            error_bit_count_o => open
            );
      end generate;

      -- Near end PMA: the decoder is fed by the encoder instead of the SERDES.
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
        loop_reg : process(s_parallel_clock_buff)
        begin
          if rising_edge(s_parallel_clock_buff) then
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

      -- TX path (encoder + OSERDES) --------------------------------------------------------
      tx_path : if has_tx_c generate

        signal s_enc_symbol             : nsl_line_coding.ibm_8b10b.data_t;  -- Encoder input
        signal s_enc2ser_processed_code : nsl_line_coding.ibm_8b10b.code_word_t;
        signal s_data_m2p_se            : std_ulogic;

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
              clock_i   => s_parallel_clock_buff,
              reset_n_i => s_general_reset_sync_n,
              valid_i   => '1',
              data_i    => s_enc_symbol,
              data_o    => s_enc2ser_code
              );
        end generate;

        -- Pattern generator: the word is oldest bit first, and index i of
        -- the code word is what the SERDES puts on the line i-th, so the
        -- two are connected index for index.
        generator_path : if is_prbs_c
                            and loopback_c /= nsl_transceiver.lane.LOOPBACK_FAR_END_PCS generate
          signal s_prbs_tx_word : std_ulogic_vector(0 to code_bits_c-1);
        begin
          prbs_generator_1 : nsl_transceiver.prbs.prbs_generator
            generic map (
              bit_count_c => code_bits_c)
            port map (
              clock_i       => s_parallel_clock_buff,
              reset_n_i     => s_general_reset_sync_n,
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
          far_pcs_reg : process(s_parallel_clock_buff)
          begin
            if rising_edge(s_parallel_clock_buff) then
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

        serdes_ddr10_output_1 : nsl_io.serdes.serdes_ddr10_output
          generic map (
            left_to_right_c => false)
          port map (
            bit_clock_i     => s_serial_clock_buff,
            word_clock_i    => s_parallel_clock_buff,
            gearbox_clock_i => s_gearbox_clock_buff,
            reset_n_i       => s_general_reset_sync_n,
            parallel_i      => s_enc2ser_processed_code,
            serial_o        => s_data_m2p_se
            );

        s_pad_tx_se <= s_data_m2p_se;

      end generate;  -- tx_path

      -- Far end PMA: the TX pad is fed by the RX pad net. The logical stream
      -- is what the RX path would decode, so the inversion is
      -- rx_invert xor tx_invert.
      pad_tx_far_pma : if loopback_c = nsl_transceiver.lane.LOOPBACK_FAR_END_PMA generate
      begin
        pol_same : if lane_c.polarity_invert_rx = lane_c.polarity_invert_tx generate
          s_pad_tx_se <= s_data_p2m_se;
        end generate;

        pol_diff : if lane_c.polarity_invert_rx /= lane_c.polarity_invert_tx generate
          s_pad_tx_se <= not s_data_p2m_se;
        end generate;
      end generate;

      -- TX pad: always present -------------------------------------------------------------
      pad_diff_output_1 : nsl_io.pad.pad_diff_output
        generic map (
          is_clock => false)
        port map (
          p_se   => s_pad_tx_se,
          p_diff => lane_tx_o(lane_idx)
          );

      -- Lane record outputs ------------------------------------------------------------------
      -- Clocks to the user
      lane_tx_clock_o(lane_idx) <= s_parallel_clock_buff;
      lane_rx_clock_o(lane_idx) <= s_parallel_clock_buff;

      tx_s_o(lane_idx).ready    <= s_domain_a_pll_locked;
      tx_s_o(lane_idx).pll_lock <= s_domain_a_pll_locked;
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
      rx_m_o(lane_idx).pma_lock        <= s_domain_a_pll_locked;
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
      tx_s_o(lane_idx)          <= nsl_transceiver.lane.null_tx_slave_c;
      rx_m_o(lane_idx)          <= nsl_transceiver.lane.null_rx_master_c;
    end generate;

  end generate;  -- lanes_gen

end architecture ultrascaleplus_serdes;
