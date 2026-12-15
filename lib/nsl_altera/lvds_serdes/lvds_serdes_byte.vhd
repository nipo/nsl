library ieee;
use ieee.std_logic_1164.all;

library nsl_io, nsl_altera;
use nsl_altera.lvds_serdes.all;
use nsl_altera.lvds_serdes_atoms.all;

entity lvds_serdes_byte is
  generic(
    pair_c : lvds_serdes_pair_usage_vector(0 to 5)
    );
  port(
    clocks_i : in lvds_serdes_clocks_t;
    core_clock_i : in std_ulogic;

    pad_o : out nsl_io.diff.diff_pair_vector(0 to 5);
    pad_i : in nsl_io.diff.diff_pair_vector(0 to 5);

    tx_data_i : in lvds_serdes_word_vector(0 to 5);
    rx_data_o : out lvds_serdes_word_vector(0 to 5);

    rx_bitslip_i : in std_ulogic_vector(0 to 5) := (others => '0');
    rx_bitslip_reset_i : in std_ulogic_vector(0 to 5) := (others => '0');
    rx_dpa_reset_i : in std_ulogic_vector(0 to 5) := (others => '0');
    rx_fifo_reset_i : in std_ulogic_vector(0 to 5) := (others => '0');
    rx_dpa_locked_o : out std_ulogic_vector(0 to 5);
    rx_bitslip_max_o : out std_ulogic_vector(0 to 5)
    );
end entity;

-- The byte, its control, its PHY adaptor and its fabric adaptors are
-- wired as the LVDS SERDES IP generator wires them; their many
-- interconnections are dedicated and do not depend on the
-- configuration.  Per pair, a transmitter drives its two pins from
-- the byte output path, a receiver goes from the byte input path
-- through a DPA deserializer back into the byte lane.
--
-- The IP takes words MSB first.  Each transmitter word is laid on 8
-- bits of the core to periphery bus, each bit twice, in the order
-- the generator uses.  Each receiver word comes back on the first 4
-- of the 16 periphery to core bits of its pair.
architecture agilex5 of lvds_serdes_byte is

  function pin_direction(u: lvds_serdes_pair_usage_t; pin: string) return string
  is
  begin
    case u is
      when LVDS_SERDES_TX => return pin & "_direction_out";
      when LVDS_SERDES_RX => return pin & "_direction_in";
      when others => return "qpds_unset";
    end case;
  end function;

  function pin_rx_usage(u: lvds_serdes_pair_usage_t; pin: string) return string
  is
  begin
    if u = LVDS_SERDES_RX then
      return pin & "_rx_usage_data";
    end if;
    return pin & "_rx_usage_gpio";
  end function;

  function pin_tx_usage(u: lvds_serdes_pair_usage_t; pin: string) return string
  is
  begin
    if u = LVDS_SERDES_TX then
      return pin & "_tx_usage_data";
    end if;
    return pin & "_tx_usage_gpio";
  end function;

  function has_rx return boolean
  is
  begin
    for p in pair_c'range loop
      if pair_c(p) = LVDS_SERDES_RX then
        return true;
      end if;
    end loop;
    return false;
  end function;

  function rx_serializer_rate return string
  is
  begin
    if has_rx then
      return "rx_serializer_rate_full_rate";
    end if;
    return "rx_serializer_rate_bypass";
  end function;

  function rx_usage_mode return string
  is
  begin
    if has_rx then
      return "rx_usage_mode_lvds";
    end if;
    return "rx_usage_mode_gpio";
  end function;

  constant rx_serializer_rate_c : string := rx_serializer_rate;
  constant rx_usage_mode_c : string := rx_usage_mode;

  -- Transmitter bit on core to periphery bus bit i of its pair.
  function tx_bit(i: natural) return natural
  is
    constant msb_index : natural := i / 2;
  begin
    if msb_index mod 2 = 0 then
      return 3 - (msb_index + 1);
    end if;
    return 3 - (msb_index - 1);
  end function;

  signal pad_in_s : std_logic_vector(11 downto 0);
  signal c2p_s : std_logic_vector(95 downto 0);
  signal p2c_phy_s : std_logic_vector(95 downto 0);

  signal byte_o_from_phy_rx_x16dqsn_p4 : std_logic;
  signal byte_o_from_phy_rx_x16dqsp_p4 : std_logic;
  signal byte_o_phy_cr_iamca_00 : std_logic;
  signal byte_o_phy_cr_iamca_01 : std_logic;
  signal byte_o_phy_cr_iamca_02 : std_logic;
  signal byte_o_phy_cr_iamca_03 : std_logic;
  signal byte_o_phy_cr_iamca_04 : std_logic;
  signal byte_o_phy_cr_iamca_05 : std_logic;
  signal byte_o_phy_cr_iamca_06 : std_logic;
  signal byte_o_phy_cr_iamca_07 : std_logic;
  signal byte_o_phy_cr_iamca_08 : std_logic;
  signal byte_o_phy_cr_iamca_09 : std_logic;
  signal byte_o_phy_cr_iamca_10 : std_logic;
  signal byte_o_phy_cr_iamca_11 : std_logic;
  signal byte_o_phy_io_pad_doe_0 : std_logic;
  signal byte_o_phy_io_pad_doe_1 : std_logic;
  signal byte_o_phy_io_pad_doe_10 : std_logic;
  signal byte_o_phy_io_pad_doe_11 : std_logic;
  signal byte_o_phy_io_pad_doe_2 : std_logic;
  signal byte_o_phy_io_pad_doe_3 : std_logic;
  signal byte_o_phy_io_pad_doe_4 : std_logic;
  signal byte_o_phy_io_pad_doe_5 : std_logic;
  signal byte_o_phy_io_pad_doe_6 : std_logic;
  signal byte_o_phy_io_pad_doe_7 : std_logic;
  signal byte_o_phy_io_pad_doe_8 : std_logic;
  signal byte_o_phy_io_pad_doe_9 : std_logic;
  signal byte_o_phy_rx_dqs_amp_p5 : std_logic;
  signal byte_o_phy_rx_dqs_amp_p7 : std_logic;
  signal byte_o_phy_rx_dqs_n4 : std_logic;
  signal byte_o_phy_rx_dqs_n6 : std_logic;
  signal byte_o_phy_rx_dqs_p4 : std_logic;
  signal byte_o_phy_rx_dqs_p6 : std_logic;
  signal byte_o_rxdphylprxen_0 : std_logic;
  signal byte_o_rxdphylprxen_1 : std_logic;
  signal byte_o_rxdphylprxen_10 : std_logic;
  signal byte_o_rxdphylprxen_11 : std_logic;
  signal byte_o_rxdphylprxen_2 : std_logic;
  signal byte_o_rxdphylprxen_3 : std_logic;
  signal byte_o_rxdphylprxen_4 : std_logic;
  signal byte_o_rxdphylprxen_5 : std_logic;
  signal byte_o_rxdphylprxen_6 : std_logic;
  signal byte_o_rxdphylprxen_7 : std_logic;
  signal byte_o_rxdphylprxen_8 : std_logic;
  signal byte_o_rxdphylprxen_9 : std_logic;
  signal byte_o_rxlvdien_0 : std_logic;
  signal byte_o_rxlvdien_1 : std_logic;
  signal byte_o_rxlvdien_10 : std_logic;
  signal byte_o_rxlvdien_11 : std_logic;
  signal byte_o_rxlvdien_2 : std_logic;
  signal byte_o_rxlvdien_3 : std_logic;
  signal byte_o_rxlvdien_4 : std_logic;
  signal byte_o_rxlvdien_5 : std_logic;
  signal byte_o_rxlvdien_6 : std_logic;
  signal byte_o_rxlvdien_7 : std_logic;
  signal byte_o_rxlvdien_8 : std_logic;
  signal byte_o_rxlvdien_9 : std_logic;
  signal byte_rxnpathenable_0 : std_logic;
  signal byte_rxnpathenable_1 : std_logic;
  signal byte_rxnpathenable_10 : std_logic;
  signal byte_rxnpathenable_11 : std_logic;
  signal byte_rxnpathenable_2 : std_logic;
  signal byte_rxnpathenable_3 : std_logic;
  signal byte_rxnpathenable_4 : std_logic;
  signal byte_rxnpathenable_5 : std_logic;
  signal byte_rxnpathenable_6 : std_logic;
  signal byte_rxnpathenable_7 : std_logic;
  signal byte_rxnpathenable_8 : std_logic;
  signal byte_rxnpathenable_9 : std_logic;
  signal byte_rxppathenable_0 : std_logic;
  signal byte_rxppathenable_1 : std_logic;
  signal byte_rxppathenable_10 : std_logic;
  signal byte_rxppathenable_11 : std_logic;
  signal byte_rxppathenable_2 : std_logic;
  signal byte_rxppathenable_3 : std_logic;
  signal byte_rxppathenable_4 : std_logic;
  signal byte_rxppathenable_5 : std_logic;
  signal byte_rxppathenable_6 : std_logic;
  signal byte_rxppathenable_7 : std_logic;
  signal byte_rxppathenable_8 : std_logic;
  signal byte_rxppathenable_9 : std_logic;
  signal byte_o_rzq_en : std_logic;
  signal byte_o_ddrcrrxeqrank01_rxdfetap0rank0 : std_logic_vector(4 downto 0);
  signal byte_o_ddrcrrxeqrank01_rxdfetap0rank1 : std_logic_vector(4 downto 0);
  signal byte_o_ddrcrrxeqrank01_rxdfetap1rank0 : std_logic_vector(3 downto 0);
  signal byte_o_ddrcrrxeqrank01_rxdfetap1rank1 : std_logic_vector(3 downto 0);
  signal byte_o_ddrcrrxeqrank01_rxdfetap2rank0 : std_logic_vector(3 downto 0);
  signal byte_o_ddrcrrxeqrank01_rxdfetap2rank1 : std_logic_vector(3 downto 0);
  signal byte_o_ddrcrrxeqrank01_rxdfetap3rank0 : std_logic_vector(2 downto 0);
  signal byte_o_ddrcrrxeqrank01_rxdfetap3rank1 : std_logic_vector(2 downto 0);
  signal byte_o_ddrcrrxeqrank23_rxdfetap0rank2 : std_logic_vector(4 downto 0);
  signal byte_o_ddrcrrxeqrank23_rxdfetap0rank3 : std_logic_vector(4 downto 0);
  signal byte_o_ddrcrrxeqrank23_rxdfetap1rank2 : std_logic_vector(3 downto 0);
  signal byte_o_ddrcrrxeqrank23_rxdfetap1rank3 : std_logic_vector(3 downto 0);
  signal byte_o_ddrcrrxeqrank23_rxdfetap2rank2 : std_logic_vector(3 downto 0);
  signal byte_o_ddrcrrxeqrank23_rxdfetap2rank3 : std_logic_vector(3 downto 0);
  signal byte_o_ddrcrrxeqrank23_rxdfetap3rank2 : std_logic_vector(2 downto 0);
  signal byte_o_ddrcrrxeqrank23_rxdfetap3rank3 : std_logic_vector(2 downto 0);
  signal byte_io_phy_pad_sig_bidir_out : std_logic_vector(11 downto 0);
  signal byte_o_mipi_rb_rxdly_direct_ctrl : std_logic_vector(4 downto 0);
  signal byte_o_mipi_rx_diff_en : std_logic_vector(4 downto 0);
  signal byte_o_mipi_rx_dphylprxen : std_logic_vector(4 downto 0);
  signal byte_o_phy_avbb_avl_out_avm_readdata : std_logic_vector(31 downto 0);
  signal byte_o_phy_gpio_din : std_logic_vector(11 downto 0);
  signal byte_o_phy_tx_wr_data_pl : std_logic_vector(47 downto 0);
  signal byte_o_tx_modectrl_4 : std_logic_vector(2 downto 0);
  signal ctrl_o_phyctrl_sdll0_rx_d0sdlparkvalue : std_logic;
  signal ctrl_o_phyctrl_sdll1_rx_d0sdlparkvalue : std_logic;
  signal ctrl_o_phyctrl_ddrcrdatacontrol0_enodtrotation : std_logic;
  signal ctrl_o_phyctrl_ddrcrdatacontrol4_unmatchedrx : std_logic;
  signal ctrl_o_phyctrl_fifo_pack_select : std_logic;
  signal ctrl_o_phyctrl_gated_rx_phy_clk : std_logic;
  signal ctrl_o_phyctrl_gated_tx_phy_clk : std_logic;
  signal ctrl_o_phyctrl_o_occ_phy_clk : std_logic;
  signal ctrl_o_phyctrl_phyclk_notgated : std_logic;
  signal ctrl_o_phyctrl_sdll0_rx_d0rcvenpre : std_logic;
  signal ctrl_o_phyctrl_sdll0_rx_d0reset : std_logic;
  signal ctrl_o_phyctrl_sdll1_rx_d0rcvenpre : std_logic;
  signal ctrl_o_phyctrl_sdll1_rx_d0reset : std_logic;
  signal ctrl_o_phyctrl_trainreset : std_logic;
  signal ctrl_o_phyctrl_tx_clkrefdivby2 : std_logic;
  signal ctrl_o_phyctrl_u_io12phyctrl_logic_o_phy_clk_gated : std_logic;
  signal ctrl_o_rxfifo_skew : std_logic;
  signal ctrl_o_io12phyctrl_dqsmode : std_logic_vector(1 downto 0);
  signal ctrl_o_n0_odt_seg_rotate_en : std_logic_vector(1 downto 0);
  signal ctrl_o_n1_odt_seg_rotate_en : std_logic_vector(1 downto 0);
  signal ctrl_o_odt_en : std_logic_vector(11 downto 0);
  signal ctrl_o_odt_parken : std_logic_vector(11 downto 0);
  signal ctrl_o_odt_parken_dqsn : std_logic_vector(11 downto 0);
  signal ctrl_o_phyctrl_x1counterdccpin_00_dcccount : std_logic_vector(16 downto 0);
  signal ctrl_o_phyctrl_x1counterdccpin_01_dcccount : std_logic_vector(16 downto 0);
  signal ctrl_o_phyctrl_x1counterdccpin_02_dcccount : std_logic_vector(16 downto 0);
  signal ctrl_o_phyctrl_x1counterdccpin_03_dcccount : std_logic_vector(16 downto 0);
  signal ctrl_o_phyctrl_x1counterdccpin_04_dcccount : std_logic_vector(16 downto 0);
  signal ctrl_o_phyctrl_x1counterdccpin_05_dcccount : std_logic_vector(16 downto 0);
  signal ctrl_o_phyctrl_x1counterdccpin_06_dcccount : std_logic_vector(16 downto 0);
  signal ctrl_o_phyctrl_x1counterdccpin_07_dcccount : std_logic_vector(16 downto 0);
  signal ctrl_o_phyctrl_x1counterdccpin_08_dcccount : std_logic_vector(16 downto 0);
  signal ctrl_o_phyctrl_x1counterdccpin_09_dcccount : std_logic_vector(16 downto 0);
  signal ctrl_o_phyctrl_x1counterdccpin_10_dcccount : std_logic_vector(16 downto 0);
  signal ctrl_o_phyctrl_x1counterdccpin_11_dcccount : std_logic_vector(16 downto 0);
  signal ctrl_o_phyctrl_byte_rx_ctrl : std_logic_vector(31 downto 0);
  signal ctrl_o_phyctrl_byte_tx_ctrl : std_logic_vector(31 downto 0);
  signal ctrl_o_phyctrl_ddrcrcmdbustrain_ddrdqovrddata : std_logic_vector(11 downto 0);
  signal ctrl_o_phyctrl_ddrcrcmdbustrain_ddrdqovrdmodeen : std_logic_vector(11 downto 0);
  signal ctrl_o_phyctrl_dfemuxout_0 : std_logic_vector(11 downto 0);
  signal ctrl_o_phyctrl_dfemuxout_1 : std_logic_vector(11 downto 0);
  signal ctrl_o_phyctrl_fifo_read_enable_lower : std_logic_vector(1 downto 0);
  signal ctrl_o_phyctrl_fifo_read_enable_upper : std_logic_vector(1 downto 0);
  signal ctrl_o_phyctrl_rcvenmuxout_0 : std_logic_vector(11 downto 0);
  signal ctrl_o_phyctrl_rcvenmuxout_1 : std_logic_vector(11 downto 0);
  signal ctrl_o_phyctrl_rddata_en_dly : std_logic_vector(1 downto 0);
  signal ctrl_o_phyctrl_rx_d0cben : std_logic_vector(1 downto 0);
  signal ctrl_o_phyctrl_rx_d0drvsel : std_logic_vector(3 downto 0);
  signal ctrl_o_phyctrl_rx_senseampen : std_logic_vector(11 downto 0);
  signal ctrl_o_phyctrl_rxfifo_rb_avm_wr_pipestage : std_logic_vector(1 downto 0);
  signal ctrl_o_phyctrl_sdll0_dqsn : std_logic_vector(5 downto 0);
  signal ctrl_o_phyctrl_sdll0_dqsp : std_logic_vector(5 downto 0);
  signal ctrl_o_phyctrl_sdll0_rx_d0pienable : std_logic_vector(5 downto 0);
  signal ctrl_o_phyctrl_sdll1_dqsn : std_logic_vector(5 downto 0);
  signal ctrl_o_phyctrl_sdll1_dqsp : std_logic_vector(5 downto 0);
  signal ctrl_o_phyctrl_sdll1_rx_d0pienable : std_logic_vector(5 downto 0);
  signal ctrl_o_phyctrl_tx_clkpi : std_logic_vector(11 downto 0);
  signal ctrl_o_phyctrl_tx_picode0 : std_logic_vector(3 downto 0);
  signal ctrl_o_phyctrl_tx_picode1 : std_logic_vector(3 downto 0);
  signal ctrl_o_phyctrl_tx_picode10 : std_logic_vector(3 downto 0);
  signal ctrl_o_phyctrl_tx_picode11 : std_logic_vector(3 downto 0);
  signal ctrl_o_phyctrl_tx_picode2 : std_logic_vector(3 downto 0);
  signal ctrl_o_phyctrl_tx_picode3 : std_logic_vector(3 downto 0);
  signal ctrl_o_phyctrl_tx_picode4 : std_logic_vector(3 downto 0);
  signal ctrl_o_phyctrl_tx_picode5 : std_logic_vector(3 downto 0);
  signal ctrl_o_phyctrl_tx_picode6 : std_logic_vector(3 downto 0);
  signal ctrl_o_phyctrl_tx_picode7 : std_logic_vector(3 downto 0);
  signal ctrl_o_phyctrl_tx_picode8 : std_logic_vector(3 downto 0);
  signal ctrl_o_phyctrl_tx_picode9 : std_logic_vector(3 downto 0);
  signal ctrl_o_phyctrl_wr_dqs_en4 : std_logic_vector(1 downto 0);
  signal ctrl_o_phyctrl_wr_dqs_en4_del : std_logic_vector(1 downto 0);
  signal ctrl_o_phyctrl_wr_dqs_en5 : std_logic_vector(1 downto 0);
  signal ctrl_o_phyctrl_wr_dqs_en5_del : std_logic_vector(1 downto 0);
  signal ctrl_o_phyctrl_wr_dqs_en6 : std_logic_vector(1 downto 0);
  signal ctrl_o_phyctrl_wr_dqs_en6_del : std_logic_vector(1 downto 0);
  signal ctrl_o_phyctrl_wr_dqs_en7 : std_logic_vector(1 downto 0);
  signal ctrl_o_phyctrl_wr_dqs_en7_del : std_logic_vector(1 downto 0);
  signal ctrl_o_phyctrl_wrdata_en0 : std_logic_vector(1 downto 0);
  signal ctrl_o_phyctrl_wrdata_en0_del : std_logic_vector(1 downto 0);
  signal ctrl_o_phyctrl_wrdata_en1 : std_logic_vector(1 downto 0);
  signal ctrl_o_phyctrl_wrdata_en10 : std_logic_vector(1 downto 0);
  signal ctrl_o_phyctrl_wrdata_en10_del : std_logic_vector(1 downto 0);
  signal ctrl_o_phyctrl_wrdata_en11 : std_logic_vector(1 downto 0);
  signal ctrl_o_phyctrl_wrdata_en11_del : std_logic_vector(1 downto 0);
  signal ctrl_o_phyctrl_wrdata_en1_del : std_logic_vector(1 downto 0);
  signal ctrl_o_phyctrl_wrdata_en2 : std_logic_vector(1 downto 0);
  signal ctrl_o_phyctrl_wrdata_en2_del : std_logic_vector(1 downto 0);
  signal ctrl_o_phyctrl_wrdata_en3 : std_logic_vector(1 downto 0);
  signal ctrl_o_phyctrl_wrdata_en3_del : std_logic_vector(1 downto 0);
  signal ctrl_o_phyctrl_wrdata_en8 : std_logic_vector(1 downto 0);
  signal ctrl_o_phyctrl_wrdata_en8_del : std_logic_vector(1 downto 0);
  signal ctrl_o_phyctrl_wrdata_en9 : std_logic_vector(1 downto 0);
  signal ctrl_o_phyctrl_wrdata_en9_del : std_logic_vector(1 downto 0);
  signal ctrl_o_rxfifo_spare : std_logic_vector(13 downto 0);
  signal pa_o_pa2phy_dram_clock_disable : std_logic;
  signal pa_o_pa2phy_rxanalogen : std_logic;
  signal pa_o_pa2phy_txanalogen : std_logic;
  signal pa_o_pa2phy_gpio_dout_sel : std_logic_vector(11 downto 0);
  signal pa_o_pa2phy_rd_rank : std_logic_vector(3 downto 0);
  signal pa_o_pa2phy_rddata_en : std_logic_vector(1 downto 0);
  signal pa_o_pa2phy_suppression : std_logic_vector(11 downto 0);
  signal pa_o_pa2phy_wr_dqs0_en : std_logic_vector(1 downto 0);
  signal pa_o_pa2phy_wr_dqs1_en : std_logic_vector(1 downto 0);
  signal pa_o_pa2phy_wr_rank : std_logic_vector(3 downto 0);
  signal pa_o_pa2phy_wrdata : std_logic_vector(47 downto 0);
  signal pa_o_pa2phy_wrdata_en : std_logic_vector(1 downto 0);
  signal c2p_o_c2p_phylite : std_logic_vector(95 downto 0);
  signal c2p_o_c2p_phylite_ctrl : std_logic_vector(19 downto 0);
  signal p2c_o_p2c : std_logic_vector(95 downto 0);

begin

  byte_inst: tennm_byte
    generic map(
      pin0_direction => pin_direction(pair_c(0), "pin0"),
      pin0_rx_usage => pin_rx_usage(pair_c(0), "pin0"),
      pin0_tx_usage => pin_tx_usage(pair_c(0), "pin0"),
      pin10_direction => pin_direction(pair_c(5), "pin10"),
      pin10_rx_usage => pin_rx_usage(pair_c(5), "pin10"),
      pin10_tx_usage => pin_tx_usage(pair_c(5), "pin10"),
      pin11_direction => pin_direction(pair_c(5), "pin11"),
      pin11_rx_usage => pin_rx_usage(pair_c(5), "pin11"),
      pin11_tx_usage => pin_tx_usage(pair_c(5), "pin11"),
      pin1_direction => pin_direction(pair_c(0), "pin1"),
      pin1_rx_usage => pin_rx_usage(pair_c(0), "pin1"),
      pin1_tx_usage => pin_tx_usage(pair_c(0), "pin1"),
      pin2_direction => pin_direction(pair_c(1), "pin2"),
      pin2_rx_usage => pin_rx_usage(pair_c(1), "pin2"),
      pin2_tx_usage => pin_tx_usage(pair_c(1), "pin2"),
      pin3_direction => pin_direction(pair_c(1), "pin3"),
      pin3_rx_usage => pin_rx_usage(pair_c(1), "pin3"),
      pin3_tx_usage => pin_tx_usage(pair_c(1), "pin3"),
      pin4_direction => pin_direction(pair_c(2), "pin4"),
      pin4_rx_usage => pin_rx_usage(pair_c(2), "pin4"),
      pin4_tx_usage => pin_tx_usage(pair_c(2), "pin4"),
      pin5_direction => pin_direction(pair_c(2), "pin5"),
      pin5_rx_usage => pin_rx_usage(pair_c(2), "pin5"),
      pin5_tx_usage => pin_tx_usage(pair_c(2), "pin5"),
      pin6_direction => pin_direction(pair_c(3), "pin6"),
      pin6_rx_usage => pin_rx_usage(pair_c(3), "pin6"),
      pin6_tx_usage => pin_tx_usage(pair_c(3), "pin6"),
      pin7_direction => pin_direction(pair_c(3), "pin7"),
      pin7_rx_usage => pin_rx_usage(pair_c(3), "pin7"),
      pin7_tx_usage => pin_tx_usage(pair_c(3), "pin7"),
      pin8_direction => pin_direction(pair_c(4), "pin8"),
      pin8_rx_usage => pin_rx_usage(pair_c(4), "pin8"),
      pin8_tx_usage => pin_tx_usage(pair_c(4), "pin8"),
      pin9_direction => pin_direction(pair_c(4), "pin9"),
      pin9_rx_usage => pin_rx_usage(pair_c(4), "pin9"),
      pin9_tx_usage => pin_tx_usage(pair_c(4), "pin9"),
      rx_serializer_rate => rx_serializer_rate_c
      )
    port map(
      i_phy_sdll0_rx_d0sdlparkvalue => ctrl_o_phyctrl_sdll0_rx_d0sdlparkvalue,
      i_phy_sdll1_rx_d0sdlparkvalue => ctrl_o_phyctrl_sdll1_rx_d0sdlparkvalue,
      i_phy_ddrcrdatacontrol0_enodtrotation => ctrl_o_phyctrl_ddrcrdatacontrol0_enodtrotation,
      i_phy_ddrcrdatacontrol4_unmatchedrx => ctrl_o_phyctrl_ddrcrdatacontrol4_unmatchedrx,
      i_phy_dfi_dram_clock_disable => pa_o_pa2phy_dram_clock_disable,
      i_phy_fifo_pack_select => ctrl_o_phyctrl_fifo_pack_select,
      i_phy_occ_phy_clk => ctrl_o_phyctrl_o_occ_phy_clk,
      i_phy_phy_clk_gated => ctrl_o_phyctrl_u_io12phyctrl_logic_o_phy_clk_gated,
      i_phy_rxclk_gated => ctrl_o_phyctrl_gated_rx_phy_clk,
      i_phy_sdll0_rx_d0rcvenpre => ctrl_o_phyctrl_sdll0_rx_d0rcvenpre,
      i_phy_sdll0_rx_d0reset => ctrl_o_phyctrl_sdll0_rx_d0reset,
      i_phy_sdll1_rx_d0rcvenpre => ctrl_o_phyctrl_sdll1_rx_d0rcvenpre,
      i_phy_sdll1_rx_d0reset => ctrl_o_phyctrl_sdll1_rx_d0reset,
      i_phy_trainreset => ctrl_o_phyctrl_trainreset,
      i_phy_tx_clkrefdivby2 => ctrl_o_phyctrl_tx_clkrefdivby2,
      i_phy_txclk_gated => ctrl_o_phyctrl_gated_tx_phy_clk,
      i_phyclk_notgated => ctrl_o_phyctrl_phyclk_notgated,
      i_rxfifo_skew => ctrl_o_rxfifo_skew,
      i_x1counterdccpin_00_dcccount => ctrl_o_phyctrl_x1counterdccpin_00_dcccount,
      i_x1counterdccpin_01_dcccount => ctrl_o_phyctrl_x1counterdccpin_01_dcccount,
      i_x1counterdccpin_02_dcccount => ctrl_o_phyctrl_x1counterdccpin_02_dcccount,
      i_x1counterdccpin_03_dcccount => ctrl_o_phyctrl_x1counterdccpin_03_dcccount,
      i_x1counterdccpin_04_dcccount => ctrl_o_phyctrl_x1counterdccpin_04_dcccount,
      i_x1counterdccpin_05_dcccount => ctrl_o_phyctrl_x1counterdccpin_05_dcccount,
      i_x1counterdccpin_06_dcccount => ctrl_o_phyctrl_x1counterdccpin_06_dcccount,
      i_x1counterdccpin_07_dcccount => ctrl_o_phyctrl_x1counterdccpin_07_dcccount,
      i_x1counterdccpin_08_dcccount => ctrl_o_phyctrl_x1counterdccpin_08_dcccount,
      i_x1counterdccpin_09_dcccount => ctrl_o_phyctrl_x1counterdccpin_09_dcccount,
      i_x1counterdccpin_10_dcccount => ctrl_o_phyctrl_x1counterdccpin_10_dcccount,
      i_x1counterdccpin_11_dcccount => ctrl_o_phyctrl_x1counterdccpin_11_dcccount,
      i_dqsmode => ctrl_o_io12phyctrl_dqsmode,
      io_phy_pad_sig_bidir_in => pad_in_s,
      i_n0_odt_seg_rotate_en => ctrl_o_n0_odt_seg_rotate_en,
      i_n1_odt_seg_rotate_en => ctrl_o_n1_odt_seg_rotate_en,
      i_odt_en => ctrl_o_odt_en,
      i_odt_parken => ctrl_o_odt_parken,
      i_odt_parken_dqsn => ctrl_o_odt_parken_dqsn,
      i_phy_byte_rx_ctrl => ctrl_o_phyctrl_byte_rx_ctrl,
      i_phy_byte_tx_ctrl => ctrl_o_phyctrl_byte_tx_ctrl,
      i_phy_ddrcrcmdbustrain_ddrdqovrddata => ctrl_o_phyctrl_ddrcrcmdbustrain_ddrdqovrddata,
      i_phy_ddrcrcmdbustrain_ddrdqovrdmodeen => ctrl_o_phyctrl_ddrcrcmdbustrain_ddrdqovrdmodeen,
      i_phy_fifo_read_enable_lower => ctrl_o_phyctrl_fifo_read_enable_lower,
      i_phy_fifo_read_enable_upper => ctrl_o_phyctrl_fifo_read_enable_upper,
      i_phy_gpio_dout_sel => pa_o_pa2phy_gpio_dout_sel,
      i_phy_rddata_en_dly => ctrl_o_phyctrl_rddata_en_dly,
      i_phy_rx_d0cben => ctrl_o_phyctrl_rx_d0cben,
      i_phy_rx_d0drvsel => ctrl_o_phyctrl_rx_d0drvsel,
      i_phy_rx_dfemuxout_0 => ctrl_o_phyctrl_dfemuxout_0,
      i_phy_rx_dfemuxout_1 => ctrl_o_phyctrl_dfemuxout_1,
      i_phy_rx_rcvenmuxout_0 => ctrl_o_phyctrl_rcvenmuxout_0,
      i_phy_rx_rcvenmuxout_1 => ctrl_o_phyctrl_rcvenmuxout_1,
      i_phy_rx_senseampen => ctrl_o_phyctrl_rx_senseampen,
      i_phy_sdll0_dqsn => ctrl_o_phyctrl_sdll0_dqsn,
      i_phy_sdll0_dqsp => ctrl_o_phyctrl_sdll0_dqsp,
      i_phy_sdll0_rx_d0pienable => ctrl_o_phyctrl_sdll0_rx_d0pienable,
      i_phy_sdll1_dqsn(0) => ctrl_o_phyctrl_sdll1_dqsn(0),
      i_phy_sdll1_dqsn(1) => '0',
      i_phy_sdll1_dqsn(2) => '0',
      i_phy_sdll1_dqsn(3) => '0',
      i_phy_sdll1_dqsn(4) => '0',
      i_phy_sdll1_dqsn(5) => '0',
      i_phy_sdll1_dqsp(0) => ctrl_o_phyctrl_sdll1_dqsp(0),
      i_phy_sdll1_dqsp(1) => '0',
      i_phy_sdll1_dqsp(2) => '0',
      i_phy_sdll1_dqsp(3) => '0',
      i_phy_sdll1_dqsp(4) => '0',
      i_phy_sdll1_dqsp(5) => '0',
      i_phy_sdll1_rx_d0pienable(0) => ctrl_o_phyctrl_sdll1_rx_d0pienable(0),
      i_phy_sdll1_rx_d0pienable(1) => '0',
      i_phy_sdll1_rx_d0pienable(2) => '0',
      i_phy_sdll1_rx_d0pienable(3) => '0',
      i_phy_sdll1_rx_d0pienable(4) => '0',
      i_phy_sdll1_rx_d0pienable(5) => '0',
      i_phy_tx_clkpi => ctrl_o_phyctrl_tx_clkpi,
      i_phy_tx_picode0 => ctrl_o_phyctrl_tx_picode0,
      i_phy_tx_picode1 => ctrl_o_phyctrl_tx_picode1,
      i_phy_tx_picode10 => ctrl_o_phyctrl_tx_picode10,
      i_phy_tx_picode11 => ctrl_o_phyctrl_tx_picode11,
      i_phy_tx_picode2 => ctrl_o_phyctrl_tx_picode2,
      i_phy_tx_picode3 => ctrl_o_phyctrl_tx_picode3,
      i_phy_tx_picode4 => ctrl_o_phyctrl_tx_picode4,
      i_phy_tx_picode5 => ctrl_o_phyctrl_tx_picode5,
      i_phy_tx_picode6 => ctrl_o_phyctrl_tx_picode6,
      i_phy_tx_picode7 => ctrl_o_phyctrl_tx_picode7,
      i_phy_tx_picode8 => ctrl_o_phyctrl_tx_picode8,
      i_phy_tx_picode9 => ctrl_o_phyctrl_tx_picode9,
      i_phy_tx_wr_data => pa_o_pa2phy_wrdata,
      i_phy_tx_wr_dqs_en4 => ctrl_o_phyctrl_wr_dqs_en4,
      i_phy_tx_wr_dqs_en4_del => ctrl_o_phyctrl_wr_dqs_en4_del,
      i_phy_tx_wr_dqs_en5 => ctrl_o_phyctrl_wr_dqs_en5,
      i_phy_tx_wr_dqs_en5_del => ctrl_o_phyctrl_wr_dqs_en5_del,
      i_phy_tx_wr_dqs_en6 => ctrl_o_phyctrl_wr_dqs_en6,
      i_phy_tx_wr_dqs_en6_del => ctrl_o_phyctrl_wr_dqs_en6_del,
      i_phy_tx_wr_dqs_en7 => ctrl_o_phyctrl_wr_dqs_en7,
      i_phy_tx_wr_dqs_en7_del => ctrl_o_phyctrl_wr_dqs_en7_del,
      i_phy_tx_wrdata_en0 => ctrl_o_phyctrl_wrdata_en0,
      i_phy_tx_wrdata_en0_del => ctrl_o_phyctrl_wrdata_en0_del,
      i_phy_tx_wrdata_en1 => ctrl_o_phyctrl_wrdata_en1,
      i_phy_tx_wrdata_en10 => ctrl_o_phyctrl_wrdata_en10,
      i_phy_tx_wrdata_en10_del => ctrl_o_phyctrl_wrdata_en10_del,
      i_phy_tx_wrdata_en11 => ctrl_o_phyctrl_wrdata_en11,
      i_phy_tx_wrdata_en11_del => ctrl_o_phyctrl_wrdata_en11_del,
      i_phy_tx_wrdata_en1_del => ctrl_o_phyctrl_wrdata_en1_del,
      i_phy_tx_wrdata_en2 => ctrl_o_phyctrl_wrdata_en2,
      i_phy_tx_wrdata_en2_del => ctrl_o_phyctrl_wrdata_en2_del,
      i_phy_tx_wrdata_en3 => ctrl_o_phyctrl_wrdata_en3,
      i_phy_tx_wrdata_en3_del => ctrl_o_phyctrl_wrdata_en3_del,
      i_phy_tx_wrdata_en8 => ctrl_o_phyctrl_wrdata_en8,
      i_phy_tx_wrdata_en8_del => ctrl_o_phyctrl_wrdata_en8_del,
      i_phy_tx_wrdata_en9 => ctrl_o_phyctrl_wrdata_en9,
      i_phy_tx_wrdata_en9_del => ctrl_o_phyctrl_wrdata_en9_del,
      i_rxfifo_rb_avm_wr_pipestage => ctrl_o_phyctrl_rxfifo_rb_avm_wr_pipestage,
      i_rxfifo_spare => ctrl_o_rxfifo_spare,
      o_from_phy_rx_x16dqsn_p4 => byte_o_from_phy_rx_x16dqsn_p4,
      o_from_phy_rx_x16dqsp_p4 => byte_o_from_phy_rx_x16dqsp_p4,
      o_phy_cr_iamca_00 => byte_o_phy_cr_iamca_00,
      o_phy_cr_iamca_01 => byte_o_phy_cr_iamca_01,
      o_phy_cr_iamca_02 => byte_o_phy_cr_iamca_02,
      o_phy_cr_iamca_03 => byte_o_phy_cr_iamca_03,
      o_phy_cr_iamca_04 => byte_o_phy_cr_iamca_04,
      o_phy_cr_iamca_05 => byte_o_phy_cr_iamca_05,
      o_phy_cr_iamca_06 => byte_o_phy_cr_iamca_06,
      o_phy_cr_iamca_07 => byte_o_phy_cr_iamca_07,
      o_phy_cr_iamca_08 => byte_o_phy_cr_iamca_08,
      o_phy_cr_iamca_09 => byte_o_phy_cr_iamca_09,
      o_phy_cr_iamca_10 => byte_o_phy_cr_iamca_10,
      o_phy_cr_iamca_11 => byte_o_phy_cr_iamca_11,
      o_phy_io_pad_doe_0 => byte_o_phy_io_pad_doe_0,
      o_phy_io_pad_doe_1 => byte_o_phy_io_pad_doe_1,
      o_phy_io_pad_doe_10 => byte_o_phy_io_pad_doe_10,
      o_phy_io_pad_doe_11 => byte_o_phy_io_pad_doe_11,
      o_phy_io_pad_doe_2 => byte_o_phy_io_pad_doe_2,
      o_phy_io_pad_doe_3 => byte_o_phy_io_pad_doe_3,
      o_phy_io_pad_doe_4 => byte_o_phy_io_pad_doe_4,
      o_phy_io_pad_doe_5 => byte_o_phy_io_pad_doe_5,
      o_phy_io_pad_doe_6 => byte_o_phy_io_pad_doe_6,
      o_phy_io_pad_doe_7 => byte_o_phy_io_pad_doe_7,
      o_phy_io_pad_doe_8 => byte_o_phy_io_pad_doe_8,
      o_phy_io_pad_doe_9 => byte_o_phy_io_pad_doe_9,
      o_phy_rx_dqs_amp_p5 => byte_o_phy_rx_dqs_amp_p5,
      o_phy_rx_dqs_amp_p7 => byte_o_phy_rx_dqs_amp_p7,
      o_phy_rx_dqs_n4 => byte_o_phy_rx_dqs_n4,
      o_phy_rx_dqs_n6 => byte_o_phy_rx_dqs_n6,
      o_phy_rx_dqs_p4 => byte_o_phy_rx_dqs_p4,
      o_phy_rx_dqs_p6 => byte_o_phy_rx_dqs_p6,
      o_rxdphylprxen_0 => byte_o_rxdphylprxen_0,
      o_rxdphylprxen_1 => byte_o_rxdphylprxen_1,
      o_rxdphylprxen_10 => byte_o_rxdphylprxen_10,
      o_rxdphylprxen_11 => byte_o_rxdphylprxen_11,
      o_rxdphylprxen_2 => byte_o_rxdphylprxen_2,
      o_rxdphylprxen_3 => byte_o_rxdphylprxen_3,
      o_rxdphylprxen_4 => byte_o_rxdphylprxen_4,
      o_rxdphylprxen_5 => byte_o_rxdphylprxen_5,
      o_rxdphylprxen_6 => byte_o_rxdphylprxen_6,
      o_rxdphylprxen_7 => byte_o_rxdphylprxen_7,
      o_rxdphylprxen_8 => byte_o_rxdphylprxen_8,
      o_rxdphylprxen_9 => byte_o_rxdphylprxen_9,
      o_rxlvdien_0 => byte_o_rxlvdien_0,
      o_rxlvdien_1 => byte_o_rxlvdien_1,
      o_rxlvdien_10 => byte_o_rxlvdien_10,
      o_rxlvdien_11 => byte_o_rxlvdien_11,
      o_rxlvdien_2 => byte_o_rxlvdien_2,
      o_rxlvdien_3 => byte_o_rxlvdien_3,
      o_rxlvdien_4 => byte_o_rxlvdien_4,
      o_rxlvdien_5 => byte_o_rxlvdien_5,
      o_rxlvdien_6 => byte_o_rxlvdien_6,
      o_rxlvdien_7 => byte_o_rxlvdien_7,
      o_rxlvdien_8 => byte_o_rxlvdien_8,
      o_rxlvdien_9 => byte_o_rxlvdien_9,
      rxnpathenable_0 => byte_rxnpathenable_0,
      rxnpathenable_1 => byte_rxnpathenable_1,
      rxnpathenable_10 => byte_rxnpathenable_10,
      rxnpathenable_11 => byte_rxnpathenable_11,
      rxnpathenable_2 => byte_rxnpathenable_2,
      rxnpathenable_3 => byte_rxnpathenable_3,
      rxnpathenable_4 => byte_rxnpathenable_4,
      rxnpathenable_5 => byte_rxnpathenable_5,
      rxnpathenable_6 => byte_rxnpathenable_6,
      rxnpathenable_7 => byte_rxnpathenable_7,
      rxnpathenable_8 => byte_rxnpathenable_8,
      rxnpathenable_9 => byte_rxnpathenable_9,
      rxppathenable_0 => byte_rxppathenable_0,
      rxppathenable_1 => byte_rxppathenable_1,
      rxppathenable_10 => byte_rxppathenable_10,
      rxppathenable_11 => byte_rxppathenable_11,
      rxppathenable_2 => byte_rxppathenable_2,
      rxppathenable_3 => byte_rxppathenable_3,
      rxppathenable_4 => byte_rxppathenable_4,
      rxppathenable_5 => byte_rxppathenable_5,
      rxppathenable_6 => byte_rxppathenable_6,
      rxppathenable_7 => byte_rxppathenable_7,
      rxppathenable_8 => byte_rxppathenable_8,
      rxppathenable_9 => byte_rxppathenable_9,
      o_rzq_en => byte_o_rzq_en,
      o_ddrcrrxeqrank01_rxdfetap0rank0 => byte_o_ddrcrrxeqrank01_rxdfetap0rank0,
      o_ddrcrrxeqrank01_rxdfetap0rank1 => byte_o_ddrcrrxeqrank01_rxdfetap0rank1,
      o_ddrcrrxeqrank01_rxdfetap1rank0 => byte_o_ddrcrrxeqrank01_rxdfetap1rank0,
      o_ddrcrrxeqrank01_rxdfetap1rank1 => byte_o_ddrcrrxeqrank01_rxdfetap1rank1,
      o_ddrcrrxeqrank01_rxdfetap2rank0 => byte_o_ddrcrrxeqrank01_rxdfetap2rank0,
      o_ddrcrrxeqrank01_rxdfetap2rank1 => byte_o_ddrcrrxeqrank01_rxdfetap2rank1,
      o_ddrcrrxeqrank01_rxdfetap3rank0 => byte_o_ddrcrrxeqrank01_rxdfetap3rank0,
      o_ddrcrrxeqrank01_rxdfetap3rank1 => byte_o_ddrcrrxeqrank01_rxdfetap3rank1,
      o_ddrcrrxeqrank23_rxdfetap0rank2 => byte_o_ddrcrrxeqrank23_rxdfetap0rank2,
      o_ddrcrrxeqrank23_rxdfetap0rank3 => byte_o_ddrcrrxeqrank23_rxdfetap0rank3,
      o_ddrcrrxeqrank23_rxdfetap1rank2 => byte_o_ddrcrrxeqrank23_rxdfetap1rank2,
      o_ddrcrrxeqrank23_rxdfetap1rank3 => byte_o_ddrcrrxeqrank23_rxdfetap1rank3,
      o_ddrcrrxeqrank23_rxdfetap2rank2 => byte_o_ddrcrrxeqrank23_rxdfetap2rank2,
      o_ddrcrrxeqrank23_rxdfetap2rank3 => byte_o_ddrcrrxeqrank23_rxdfetap2rank3,
      o_ddrcrrxeqrank23_rxdfetap3rank2 => byte_o_ddrcrrxeqrank23_rxdfetap3rank2,
      o_ddrcrrxeqrank23_rxdfetap3rank3 => byte_o_ddrcrrxeqrank23_rxdfetap3rank3,
      io_phy_pad_sig_bidir_out => byte_io_phy_pad_sig_bidir_out,
      o_mipi_rb_rxdly_direct_ctrl => byte_o_mipi_rb_rxdly_direct_ctrl,
      o_mipi_rx_diff_en => byte_o_mipi_rx_diff_en,
      o_mipi_rx_dphylprxen => byte_o_mipi_rx_dphylprxen,
      o_phy_avbb_avl_out_avm_readdata => byte_o_phy_avbb_avl_out_avm_readdata,
      o_phy_gpio_din => byte_o_phy_gpio_din,
      o_phy_tx_wr_data_pl => byte_o_phy_tx_wr_data_pl,
      o_tx_modectrl_4 => byte_o_tx_modectrl_4
      );

  ctrl_inst: tennm_byte_control
    generic map(
      pin0_rx_usage => pin_rx_usage(pair_c(0), "pin0"),
      pin0_tx_usage => pin_tx_usage(pair_c(0), "pin0"),
      pin10_rx_usage => pin_rx_usage(pair_c(5), "pin10"),
      pin10_tx_usage => pin_tx_usage(pair_c(5), "pin10"),
      pin11_rx_usage => pin_rx_usage(pair_c(5), "pin11"),
      pin11_tx_usage => pin_tx_usage(pair_c(5), "pin11"),
      pin1_rx_usage => pin_rx_usage(pair_c(0), "pin1"),
      pin1_tx_usage => pin_tx_usage(pair_c(0), "pin1"),
      pin2_rx_usage => pin_rx_usage(pair_c(1), "pin2"),
      pin2_tx_usage => pin_tx_usage(pair_c(1), "pin2"),
      pin3_rx_usage => pin_rx_usage(pair_c(1), "pin3"),
      pin3_tx_usage => pin_tx_usage(pair_c(1), "pin3"),
      pin4_rx_usage => pin_rx_usage(pair_c(2), "pin4"),
      pin4_tx_usage => pin_tx_usage(pair_c(2), "pin4"),
      pin5_rx_usage => pin_rx_usage(pair_c(2), "pin5"),
      pin5_tx_usage => pin_tx_usage(pair_c(2), "pin5"),
      pin6_rx_usage => pin_rx_usage(pair_c(3), "pin6"),
      pin6_tx_usage => pin_tx_usage(pair_c(3), "pin6"),
      pin7_rx_usage => pin_rx_usage(pair_c(3), "pin7"),
      pin7_tx_usage => pin_tx_usage(pair_c(3), "pin7"),
      pin8_rx_usage => pin_rx_usage(pair_c(4), "pin8"),
      pin8_tx_usage => pin_tx_usage(pair_c(4), "pin8"),
      pin9_rx_usage => pin_rx_usage(pair_c(4), "pin9"),
      pin9_tx_usage => pin_tx_usage(pair_c(4), "pin9"),
      rx_serializer_rate => rx_serializer_rate_c,
      rx_usage_mode => rx_usage_mode_c
      )
    port map(
      i_pa_2_phytop_rx_analog_en => pa_o_pa2phy_rxanalogen,
      i_pa_2_phytop_tx_analog_en => pa_o_pa2phy_txanalogen,
      i_phyctrl_cr_iamca_00 => byte_o_phy_cr_iamca_00,
      i_phyctrl_cr_iamca_01 => byte_o_phy_cr_iamca_01,
      i_phyctrl_cr_iamca_02 => byte_o_phy_cr_iamca_02,
      i_phyctrl_cr_iamca_03 => byte_o_phy_cr_iamca_03,
      i_phyctrl_cr_iamca_04 => byte_o_phy_cr_iamca_04,
      i_phyctrl_cr_iamca_05 => byte_o_phy_cr_iamca_05,
      i_phyctrl_cr_iamca_06 => byte_o_phy_cr_iamca_06,
      i_phyctrl_cr_iamca_07 => byte_o_phy_cr_iamca_07,
      i_phyctrl_cr_iamca_08 => byte_o_phy_cr_iamca_08,
      i_phyctrl_cr_iamca_09 => byte_o_phy_cr_iamca_09,
      i_phyctrl_cr_iamca_10 => byte_o_phy_cr_iamca_10,
      i_phyctrl_cr_iamca_11 => byte_o_phy_cr_iamca_11,
      i_phyctrl_io_pad_doe_0 => byte_o_phy_io_pad_doe_0,
      i_phyctrl_io_pad_doe_1 => byte_o_phy_io_pad_doe_1,
      i_phyctrl_io_pad_doe_10 => byte_o_phy_io_pad_doe_10,
      i_phyctrl_io_pad_doe_11 => byte_o_phy_io_pad_doe_11,
      i_phyctrl_io_pad_doe_2 => byte_o_phy_io_pad_doe_2,
      i_phyctrl_io_pad_doe_3 => byte_o_phy_io_pad_doe_3,
      i_phyctrl_io_pad_doe_4 => byte_o_phy_io_pad_doe_4,
      i_phyctrl_io_pad_doe_5 => byte_o_phy_io_pad_doe_5,
      i_phyctrl_io_pad_doe_6 => byte_o_phy_io_pad_doe_6,
      i_phyctrl_io_pad_doe_7 => byte_o_phy_io_pad_doe_7,
      i_phyctrl_io_pad_doe_8 => byte_o_phy_io_pad_doe_8,
      i_phyctrl_io_pad_doe_9 => byte_o_phy_io_pad_doe_9,
      i_phyctrl_phy_clk => clocks_i.phy,
      i_phyctrl_phyclk_sync => clocks_i.sync,
      i_phyctrl_pll_lock => clocks_i.lock,
      i_phyctrl_pllvcoclk => clocks_i.vco_periph,
      i_phyctrl_rx_dqs_amp_p5 => byte_o_phy_rx_dqs_amp_p5,
      i_phyctrl_rx_dqs_amp_p7 => byte_o_phy_rx_dqs_amp_p7,
      i_phyctrl_rx_dqs_n4 => byte_o_phy_rx_dqs_n4,
      i_phyctrl_rx_dqs_n6 => byte_o_phy_rx_dqs_n6,
      i_phyctrl_rx_dqs_p4 => byte_o_phy_rx_dqs_p4,
      i_phyctrl_rx_dqs_p6 => byte_o_phy_rx_dqs_p6,
      i_rx_x16dqsn_p4 => byte_o_from_phy_rx_x16dqsn_p4,
      i_rx_x16dqsp_p4 => byte_o_from_phy_rx_x16dqsp_p4,
      i_rxdphylprxen_0 => byte_o_rxdphylprxen_0,
      i_rxdphylprxen_1 => byte_o_rxdphylprxen_1,
      i_rxdphylprxen_10 => byte_o_rxdphylprxen_10,
      i_rxdphylprxen_11 => byte_o_rxdphylprxen_11,
      i_rxdphylprxen_2 => byte_o_rxdphylprxen_2,
      i_rxdphylprxen_3 => byte_o_rxdphylprxen_3,
      i_rxdphylprxen_4 => byte_o_rxdphylprxen_4,
      i_rxdphylprxen_5 => byte_o_rxdphylprxen_5,
      i_rxdphylprxen_6 => byte_o_rxdphylprxen_6,
      i_rxdphylprxen_7 => byte_o_rxdphylprxen_7,
      i_rxdphylprxen_8 => byte_o_rxdphylprxen_8,
      i_rxdphylprxen_9 => byte_o_rxdphylprxen_9,
      i_rxlvdien_0 => byte_o_rxlvdien_0,
      i_rxlvdien_1 => byte_o_rxlvdien_1,
      i_rxlvdien_10 => byte_o_rxlvdien_10,
      i_rxlvdien_11 => byte_o_rxlvdien_11,
      i_rxlvdien_2 => byte_o_rxlvdien_2,
      i_rxlvdien_3 => byte_o_rxlvdien_3,
      i_rxlvdien_4 => byte_o_rxlvdien_4,
      i_rxlvdien_5 => byte_o_rxlvdien_5,
      i_rxlvdien_6 => byte_o_rxlvdien_6,
      i_rxlvdien_7 => byte_o_rxlvdien_7,
      i_rxlvdien_8 => byte_o_rxlvdien_8,
      i_rxlvdien_9 => byte_o_rxlvdien_9,
      rxnpathenable_0 => byte_rxnpathenable_0,
      rxnpathenable_1 => byte_rxnpathenable_1,
      rxnpathenable_10 => byte_rxnpathenable_10,
      rxnpathenable_11 => byte_rxnpathenable_11,
      rxnpathenable_2 => byte_rxnpathenable_2,
      rxnpathenable_3 => byte_rxnpathenable_3,
      rxnpathenable_4 => byte_rxnpathenable_4,
      rxnpathenable_5 => byte_rxnpathenable_5,
      rxnpathenable_6 => byte_rxnpathenable_6,
      rxnpathenable_7 => byte_rxnpathenable_7,
      rxnpathenable_8 => byte_rxnpathenable_8,
      rxnpathenable_9 => byte_rxnpathenable_9,
      rxppathenable_0 => byte_rxppathenable_0,
      rxppathenable_1 => byte_rxppathenable_1,
      rxppathenable_10 => byte_rxppathenable_10,
      rxppathenable_11 => byte_rxppathenable_11,
      rxppathenable_2 => byte_rxppathenable_2,
      rxppathenable_3 => byte_rxppathenable_3,
      rxppathenable_4 => byte_rxppathenable_4,
      rxppathenable_5 => byte_rxppathenable_5,
      rxppathenable_6 => byte_rxppathenable_6,
      rxppathenable_7 => byte_rxppathenable_7,
      rxppathenable_8 => byte_rxppathenable_8,
      rxppathenable_9 => byte_rxppathenable_9,
      i_rzq_en => byte_o_rzq_en,
      i_ddrcrrxeqrank01_rxdfetap0rank0 => byte_o_ddrcrrxeqrank01_rxdfetap0rank0,
      i_ddrcrrxeqrank01_rxdfetap0rank1 => byte_o_ddrcrrxeqrank01_rxdfetap0rank1,
      i_ddrcrrxeqrank01_rxdfetap1rank0 => byte_o_ddrcrrxeqrank01_rxdfetap1rank0,
      i_ddrcrrxeqrank01_rxdfetap1rank1 => byte_o_ddrcrrxeqrank01_rxdfetap1rank1,
      i_ddrcrrxeqrank01_rxdfetap2rank0 => byte_o_ddrcrrxeqrank01_rxdfetap2rank0,
      i_ddrcrrxeqrank01_rxdfetap2rank1 => byte_o_ddrcrrxeqrank01_rxdfetap2rank1,
      i_ddrcrrxeqrank01_rxdfetap3rank0 => byte_o_ddrcrrxeqrank01_rxdfetap3rank0,
      i_ddrcrrxeqrank01_rxdfetap3rank1 => byte_o_ddrcrrxeqrank01_rxdfetap3rank1,
      i_ddrcrrxeqrank23_rxdfetap0rank2 => byte_o_ddrcrrxeqrank23_rxdfetap0rank2,
      i_ddrcrrxeqrank23_rxdfetap0rank3 => byte_o_ddrcrrxeqrank23_rxdfetap0rank3,
      i_ddrcrrxeqrank23_rxdfetap1rank2 => byte_o_ddrcrrxeqrank23_rxdfetap1rank2,
      i_ddrcrrxeqrank23_rxdfetap1rank3 => byte_o_ddrcrrxeqrank23_rxdfetap1rank3,
      i_ddrcrrxeqrank23_rxdfetap2rank2 => byte_o_ddrcrrxeqrank23_rxdfetap2rank2,
      i_ddrcrrxeqrank23_rxdfetap2rank3 => byte_o_ddrcrrxeqrank23_rxdfetap2rank3,
      i_ddrcrrxeqrank23_rxdfetap3rank2 => byte_o_ddrcrrxeqrank23_rxdfetap3rank2,
      i_ddrcrrxeqrank23_rxdfetap3rank3 => byte_o_ddrcrrxeqrank23_rxdfetap3rank3,
      i_mipi_rb_rxdly_direct_ctrl => byte_o_mipi_rb_rxdly_direct_ctrl,
      i_mipi_rx_diff_en => byte_o_mipi_rx_diff_en,
      i_mipi_rx_dphylprxen => byte_o_mipi_rx_dphylprxen,
      i_phyctrl_avbb_avl_in_avm_readdata => byte_o_phy_avbb_avl_out_avm_readdata,
      i_phyctrl_pa_sideband => pa_o_pa2phy_suppression,
      i_phyctrl_rd_rank => pa_o_pa2phy_rd_rank,
      i_phyctrl_rddata_en => pa_o_pa2phy_rddata_en,
      i_phyctrl_tx_wr_data_pl => byte_o_phy_tx_wr_data_pl,
      i_phyctrl_wr_dqs0_en => pa_o_pa2phy_wr_dqs0_en,
      i_phyctrl_wr_dqs1_en => pa_o_pa2phy_wr_dqs1_en,
      i_phyctrl_wr_rank => pa_o_pa2phy_wr_rank,
      i_phyctrl_wrdata_en => pa_o_pa2phy_wrdata_en,
      i_tx_modectrl_4 => byte_o_tx_modectrl_4,
      o_phyctrl_sdll0_rx_d0sdlparkvalue => ctrl_o_phyctrl_sdll0_rx_d0sdlparkvalue,
      o_phyctrl_sdll1_rx_d0sdlparkvalue => ctrl_o_phyctrl_sdll1_rx_d0sdlparkvalue,
      o_phyctrl_ddrcrdatacontrol0_enodtrotation => ctrl_o_phyctrl_ddrcrdatacontrol0_enodtrotation,
      o_phyctrl_ddrcrdatacontrol4_unmatchedrx => ctrl_o_phyctrl_ddrcrdatacontrol4_unmatchedrx,
      o_phyctrl_fifo_pack_select => ctrl_o_phyctrl_fifo_pack_select,
      o_phyctrl_gated_rx_phy_clk => ctrl_o_phyctrl_gated_rx_phy_clk,
      o_phyctrl_gated_tx_phy_clk => ctrl_o_phyctrl_gated_tx_phy_clk,
      o_phyctrl_o_occ_phy_clk => ctrl_o_phyctrl_o_occ_phy_clk,
      o_phyctrl_phyclk_notgated => ctrl_o_phyctrl_phyclk_notgated,
      o_phyctrl_sdll0_rx_d0rcvenpre => ctrl_o_phyctrl_sdll0_rx_d0rcvenpre,
      o_phyctrl_sdll0_rx_d0reset => ctrl_o_phyctrl_sdll0_rx_d0reset,
      o_phyctrl_sdll1_rx_d0rcvenpre => ctrl_o_phyctrl_sdll1_rx_d0rcvenpre,
      o_phyctrl_sdll1_rx_d0reset => ctrl_o_phyctrl_sdll1_rx_d0reset,
      o_phyctrl_trainreset => ctrl_o_phyctrl_trainreset,
      o_phyctrl_tx_clkrefdivby2 => ctrl_o_phyctrl_tx_clkrefdivby2,
      o_phyctrl_u_io12phyctrl_logic_o_phy_clk_gated => ctrl_o_phyctrl_u_io12phyctrl_logic_o_phy_clk_gated,
      o_rxfifo_skew => ctrl_o_rxfifo_skew,
      o_io12phyctrl_dqsmode => ctrl_o_io12phyctrl_dqsmode,
      o_n0_odt_seg_rotate_en => ctrl_o_n0_odt_seg_rotate_en,
      o_n1_odt_seg_rotate_en => ctrl_o_n1_odt_seg_rotate_en,
      o_odt_en => ctrl_o_odt_en,
      o_odt_parken => ctrl_o_odt_parken,
      o_odt_parken_dqsn => ctrl_o_odt_parken_dqsn,
      o_phyctrl_x1counterdccpin_00_dcccount => ctrl_o_phyctrl_x1counterdccpin_00_dcccount,
      o_phyctrl_x1counterdccpin_01_dcccount => ctrl_o_phyctrl_x1counterdccpin_01_dcccount,
      o_phyctrl_x1counterdccpin_02_dcccount => ctrl_o_phyctrl_x1counterdccpin_02_dcccount,
      o_phyctrl_x1counterdccpin_03_dcccount => ctrl_o_phyctrl_x1counterdccpin_03_dcccount,
      o_phyctrl_x1counterdccpin_04_dcccount => ctrl_o_phyctrl_x1counterdccpin_04_dcccount,
      o_phyctrl_x1counterdccpin_05_dcccount => ctrl_o_phyctrl_x1counterdccpin_05_dcccount,
      o_phyctrl_x1counterdccpin_06_dcccount => ctrl_o_phyctrl_x1counterdccpin_06_dcccount,
      o_phyctrl_x1counterdccpin_07_dcccount => ctrl_o_phyctrl_x1counterdccpin_07_dcccount,
      o_phyctrl_x1counterdccpin_08_dcccount => ctrl_o_phyctrl_x1counterdccpin_08_dcccount,
      o_phyctrl_x1counterdccpin_09_dcccount => ctrl_o_phyctrl_x1counterdccpin_09_dcccount,
      o_phyctrl_x1counterdccpin_10_dcccount => ctrl_o_phyctrl_x1counterdccpin_10_dcccount,
      o_phyctrl_x1counterdccpin_11_dcccount => ctrl_o_phyctrl_x1counterdccpin_11_dcccount,
      o_phyctrl_byte_rx_ctrl => ctrl_o_phyctrl_byte_rx_ctrl,
      o_phyctrl_byte_tx_ctrl => ctrl_o_phyctrl_byte_tx_ctrl,
      o_phyctrl_ddrcrcmdbustrain_ddrdqovrddata => ctrl_o_phyctrl_ddrcrcmdbustrain_ddrdqovrddata,
      o_phyctrl_ddrcrcmdbustrain_ddrdqovrdmodeen => ctrl_o_phyctrl_ddrcrcmdbustrain_ddrdqovrdmodeen,
      o_phyctrl_dfemuxout_0 => ctrl_o_phyctrl_dfemuxout_0,
      o_phyctrl_dfemuxout_1 => ctrl_o_phyctrl_dfemuxout_1,
      o_phyctrl_fifo_read_enable_lower => ctrl_o_phyctrl_fifo_read_enable_lower,
      o_phyctrl_fifo_read_enable_upper => ctrl_o_phyctrl_fifo_read_enable_upper,
      o_phyctrl_rcvenmuxout_0 => ctrl_o_phyctrl_rcvenmuxout_0,
      o_phyctrl_rcvenmuxout_1 => ctrl_o_phyctrl_rcvenmuxout_1,
      o_phyctrl_rddata_en_dly => ctrl_o_phyctrl_rddata_en_dly,
      o_phyctrl_rx_d0cben => ctrl_o_phyctrl_rx_d0cben,
      o_phyctrl_rx_d0drvsel => ctrl_o_phyctrl_rx_d0drvsel,
      o_phyctrl_rx_senseampen => ctrl_o_phyctrl_rx_senseampen,
      o_phyctrl_rxfifo_rb_avm_wr_pipestage => ctrl_o_phyctrl_rxfifo_rb_avm_wr_pipestage,
      o_phyctrl_sdll0_dqsn => ctrl_o_phyctrl_sdll0_dqsn,
      o_phyctrl_sdll0_dqsp => ctrl_o_phyctrl_sdll0_dqsp,
      o_phyctrl_sdll0_rx_d0pienable => ctrl_o_phyctrl_sdll0_rx_d0pienable,
      o_phyctrl_sdll1_dqsn => ctrl_o_phyctrl_sdll1_dqsn,
      o_phyctrl_sdll1_dqsp => ctrl_o_phyctrl_sdll1_dqsp,
      o_phyctrl_sdll1_rx_d0pienable => ctrl_o_phyctrl_sdll1_rx_d0pienable,
      o_phyctrl_tx_clkpi => ctrl_o_phyctrl_tx_clkpi,
      o_phyctrl_tx_picode0 => ctrl_o_phyctrl_tx_picode0,
      o_phyctrl_tx_picode1 => ctrl_o_phyctrl_tx_picode1,
      o_phyctrl_tx_picode10 => ctrl_o_phyctrl_tx_picode10,
      o_phyctrl_tx_picode11 => ctrl_o_phyctrl_tx_picode11,
      o_phyctrl_tx_picode2 => ctrl_o_phyctrl_tx_picode2,
      o_phyctrl_tx_picode3 => ctrl_o_phyctrl_tx_picode3,
      o_phyctrl_tx_picode4 => ctrl_o_phyctrl_tx_picode4,
      o_phyctrl_tx_picode5 => ctrl_o_phyctrl_tx_picode5,
      o_phyctrl_tx_picode6 => ctrl_o_phyctrl_tx_picode6,
      o_phyctrl_tx_picode7 => ctrl_o_phyctrl_tx_picode7,
      o_phyctrl_tx_picode8 => ctrl_o_phyctrl_tx_picode8,
      o_phyctrl_tx_picode9 => ctrl_o_phyctrl_tx_picode9,
      o_phyctrl_wr_dqs_en4 => ctrl_o_phyctrl_wr_dqs_en4,
      o_phyctrl_wr_dqs_en4_del => ctrl_o_phyctrl_wr_dqs_en4_del,
      o_phyctrl_wr_dqs_en5 => ctrl_o_phyctrl_wr_dqs_en5,
      o_phyctrl_wr_dqs_en5_del => ctrl_o_phyctrl_wr_dqs_en5_del,
      o_phyctrl_wr_dqs_en6 => ctrl_o_phyctrl_wr_dqs_en6,
      o_phyctrl_wr_dqs_en6_del => ctrl_o_phyctrl_wr_dqs_en6_del,
      o_phyctrl_wr_dqs_en7 => ctrl_o_phyctrl_wr_dqs_en7,
      o_phyctrl_wr_dqs_en7_del => ctrl_o_phyctrl_wr_dqs_en7_del,
      o_phyctrl_wrdata_en0 => ctrl_o_phyctrl_wrdata_en0,
      o_phyctrl_wrdata_en0_del => ctrl_o_phyctrl_wrdata_en0_del,
      o_phyctrl_wrdata_en1 => ctrl_o_phyctrl_wrdata_en1,
      o_phyctrl_wrdata_en10 => ctrl_o_phyctrl_wrdata_en10,
      o_phyctrl_wrdata_en10_del => ctrl_o_phyctrl_wrdata_en10_del,
      o_phyctrl_wrdata_en11 => ctrl_o_phyctrl_wrdata_en11,
      o_phyctrl_wrdata_en11_del => ctrl_o_phyctrl_wrdata_en11_del,
      o_phyctrl_wrdata_en1_del => ctrl_o_phyctrl_wrdata_en1_del,
      o_phyctrl_wrdata_en2 => ctrl_o_phyctrl_wrdata_en2,
      o_phyctrl_wrdata_en2_del => ctrl_o_phyctrl_wrdata_en2_del,
      o_phyctrl_wrdata_en3 => ctrl_o_phyctrl_wrdata_en3,
      o_phyctrl_wrdata_en3_del => ctrl_o_phyctrl_wrdata_en3_del,
      o_phyctrl_wrdata_en8 => ctrl_o_phyctrl_wrdata_en8,
      o_phyctrl_wrdata_en8_del => ctrl_o_phyctrl_wrdata_en8_del,
      o_phyctrl_wrdata_en9 => ctrl_o_phyctrl_wrdata_en9,
      o_phyctrl_wrdata_en9_del => ctrl_o_phyctrl_wrdata_en9_del,
      o_rxfifo_spare => ctrl_o_rxfifo_spare
      );

  pa_inst: tennm_phy_adaptor
    port map(
      i_phy_clk_hr => clocks_i.phy,
      i_phyclk_sync => clocks_i.sync,
      i_fa2pa_rd_rank(0) => c2p_o_c2p_phylite_ctrl(0),
      i_fa2pa_rd_rank(1) => c2p_o_c2p_phylite_ctrl(1),
      i_fa2pa_rd_rank(2) => c2p_o_c2p_phylite_ctrl(2),
      i_fa2pa_rd_rank(3) => c2p_o_c2p_phylite_ctrl(3),
      i_fa2pa_rddata_en(0) => c2p_o_c2p_phylite_ctrl(8),
      i_fa2pa_rddata_en(1) => c2p_o_c2p_phylite_ctrl(9),
      i_fa2pa_rddata_en(2) => c2p_o_c2p_phylite_ctrl(10),
      i_fa2pa_rddata_en(3) => c2p_o_c2p_phylite_ctrl(11),
      i_fa2pa_wr_dqs_en(0) => c2p_o_c2p_phylite_ctrl(12),
      i_fa2pa_wr_dqs_en(1) => c2p_o_c2p_phylite_ctrl(13),
      i_fa2pa_wr_dqs_en(2) => c2p_o_c2p_phylite_ctrl(14),
      i_fa2pa_wr_dqs_en(3) => c2p_o_c2p_phylite_ctrl(15),
      i_fa2pa_wr_rank(0) => c2p_o_c2p_phylite_ctrl(4),
      i_fa2pa_wr_rank(1) => c2p_o_c2p_phylite_ctrl(5),
      i_fa2pa_wr_rank(2) => c2p_o_c2p_phylite_ctrl(6),
      i_fa2pa_wr_rank(3) => c2p_o_c2p_phylite_ctrl(7),
      i_fa2pa_wrdata => c2p_o_c2p_phylite,
      i_fa2pa_wrdata_en(0) => c2p_o_c2p_phylite_ctrl(16),
      i_fa2pa_wrdata_en(1) => c2p_o_c2p_phylite_ctrl(17),
      i_fa2pa_wrdata_en(2) => c2p_o_c2p_phylite_ctrl(18),
      i_fa2pa_wrdata_en(3) => c2p_o_c2p_phylite_ctrl(19),
      o_pa2phy_dram_clock_disable => pa_o_pa2phy_dram_clock_disable,
      o_pa2phy_rxanalogen => pa_o_pa2phy_rxanalogen,
      o_pa2phy_txanalogen => pa_o_pa2phy_txanalogen,
      o_pa2phy_gpio_dout_sel => pa_o_pa2phy_gpio_dout_sel,
      o_pa2phy_rd_rank => pa_o_pa2phy_rd_rank,
      o_pa2phy_rddata_en => pa_o_pa2phy_rddata_en,
      o_pa2phy_suppression => pa_o_pa2phy_suppression,
      o_pa2phy_wr_dqs0_en => pa_o_pa2phy_wr_dqs0_en,
      o_pa2phy_wr_dqs1_en => pa_o_pa2phy_wr_dqs1_en,
      o_pa2phy_wr_rank => pa_o_pa2phy_wr_rank,
      o_pa2phy_wrdata => pa_o_pa2phy_wrdata,
      o_pa2phy_wrdata_en => pa_o_pa2phy_wrdata_en
      );

  c2p_inst: tennm_lane_c2p_fabric_adaptor
    port map(
      i_phy_clk_fr => clocks_i.phy,
      i_phy_clk_sync => clocks_i.sync,
      i_c2p => c2p_s,
      i_c2p_ctrl => "11111111000000000000",
      o_c2p_phylite => c2p_o_c2p_phylite,
      o_c2p_phylite_ctrl => c2p_o_c2p_phylite_ctrl
      );

  p2c_inst: tennm_lane_p2c_fabric_adaptor
    port map(
      i_phy_clk_fr => clocks_i.phy,
      i_phy_clk_sync => clocks_i.sync,
      i_phy => p2c_phy_s,
      o_p2c => p2c_o_p2c
      );

  pairs: for p in 0 to 5
  generate
    tx: if pair_c(p) = LVDS_SERDES_TX
    generate
      signal reg_s : std_logic_vector(7 downto 0);
      attribute preserve : boolean;
      attribute preserve of reg_s : signal is true;
      attribute dont_merge : boolean;
      attribute dont_merge of reg_s : signal is true;
      attribute altera_attribute : string;
      attribute altera_attribute of reg_s : signal is
        "-name FORCE_HYPER_REGISTER_FOR_CORE_PERIPHERY_TRANSFER ON; "
        & "-name HYPER_REGISTER_DELAY_CHAIN 350; "
        & "-name CAN_RELAX_PERIPHERY_CORE_HYPER_REGISTER ON";
    begin
      regs: process(core_clock_i)
      begin
        if rising_edge(core_clock_i) then
          for i in reg_s'range loop
            reg_s(i) <= tx_data_i(p)(tx_bit(i));
          end loop;
        end if;
      end process;

      c2p_s(16*p+15 downto 16*p) <= x"00" & reg_s;

      obuf_p: tennm_ph2_io_obuf
        port map(
          i => byte_io_phy_pad_sig_bidir_out(2*p),
          o => pad_o(p).p
          );

      obuf_n: tennm_ph2_io_obuf
        port map(
          i => byte_io_phy_pad_sig_bidir_out(2*p+1),
          o => pad_o(p).n
          );
    end generate;

    not_tx: if pair_c(p) /= LVDS_SERDES_TX
    generate
      c2p_s(16*p+15 downto 16*p) <= (others => '0');
      pad_o(p).p <= '0';
      pad_o(p).n <= '0';
    end generate;

    rx: if pair_c(p) = LVDS_SERDES_RX
    generate
      signal pad_s, lock_s, bitslip_max_s : std_logic;
      signal par_s : std_logic_vector(7 downto 0);
      signal reg_s : std_logic_vector(3 downto 0);
      signal bitslip_s, bitslip_reset_s, dpa_reset_s, fifo_reset_s : std_logic;
      attribute altera_attribute : string;
      attribute altera_attribute of reg_s : signal is
        "-name FORCE_HYPER_REGISTER_FOR_PERIPHERY_CORE_TRANSFER ON; "
        & "-name CAN_RELAX_PERIPHERY_CORE_HYPER_REGISTER ON";
    begin
      ibuf: tennm_ph2_io_ibuf
        port map(
          i => pad_i(p).p,
          ibar => pad_i(p).n,
          o => pad_s
          );

      pad_in_s(2*p+1 downto 2*p) <= '0' & pad_s;

      deser: tennm_lvds_rx
        port map(
          i_bslipcntl => bitslip_s,
          i_bsliprst => bitslip_reset_s,
          i_dpahold => '0',
          i_dparst => dpa_reset_s,
          i_dpaswitch => '0',
          i_fiforst => fifo_reset_s,
          i_lvdsin => byte_o_phy_gpio_din(2*p),
          i_phyclk => clocks_i.phy,
          i_phyclk_sync => clocks_i.sync,
          i_vco8phs_clk => std_logic_vector(clocks_i.vco),
          o_lock => lock_s,
          o_bslipmax => bitslip_max_s,
          o_par_out => par_s
          );

      p2c_phy_s(16*p+15 downto 16*p) <= x"000" & par_s(3 downto 0);

      regs: process(core_clock_i)
      begin
        if rising_edge(core_clock_i) then
          reg_s <= p2c_o_p2c(16*p+3 downto 16*p);
          bitslip_s <= rx_bitslip_i(p);
          bitslip_reset_s <= rx_bitslip_reset_i(p);
          dpa_reset_s <= rx_dpa_reset_i(p);
          fifo_reset_s <= rx_fifo_reset_i(p);
        end if;
      end process;

      word: for j in 0 to 3
      generate
        rx_data_o(p)(j) <= reg_s(3 - j);
      end generate;

      rx_dpa_locked_o(p) <= lock_s;
      rx_bitslip_max_o(p) <= bitslip_max_s;
    end generate;

    not_rx: if pair_c(p) /= LVDS_SERDES_RX
    generate
      pad_in_s(2*p+1 downto 2*p) <= (others => '0');
      p2c_phy_s(16*p+15 downto 16*p) <= (others => '0');
      rx_data_o(p) <= (others => '0');
      rx_dpa_locked_o(p) <= '0';
      rx_bitslip_max_o(p) <= '0';
    end generate;
  end generate;

end architecture;
