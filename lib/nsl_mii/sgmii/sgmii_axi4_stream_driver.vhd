library ieee;
use ieee.std_logic_1164.all;

library work, nsl_amba;
use work.link.all;
use work.flit.all;
use work.sgmii.all;

-- Same PCS and auto-negotiation as sgmii_driver, with the frame
-- adapters of nsl_mii.flit that speak AXI4-Stream instead of
-- nsl_bnoc.committed.
--
-- The PCS transmitter takes no flit while the link is down, so a
-- frame offered then would hold the stream until the link comes up.
-- Ethernet does not wait for a link: the flit stream is consumed and
-- discarded instead. The decision sticks to a frame, so a frame
-- either goes out from its preamble on or is discarded to its end.
entity sgmii_axi4_stream_driver is
  generic (
    sgmii_mode_c : boolean := false;
    link_timer_c : natural := 0
    );
  port (
    reset_n_i : in std_ulogic;
    clock_i : in std_ulogic;

    sgmii_o : out sgmii_m2p_t;
    sgmii_i : in  sgmii_p2m_t;

    link_speed_i : in  link_speed_t := LINK_SPEED_1000;
    link_up_o : out std_ulogic;

    tx_sfd_o : out std_ulogic;
    rx_sfd_o : out std_ulogic;

    rx_o : out nsl_amba.axi4_stream.master_t;
    rx_i : in  nsl_amba.axi4_stream.slave_t;

    tx_i : in  nsl_amba.axi4_stream.master_t;
    tx_o : out nsl_amba.axi4_stream.slave_t
    );
end entity sgmii_axi4_stream_driver;

architecture beh of sgmii_axi4_stream_driver is

  type regs_t is
  record
    -- The flit frame being consumed is discarded.
    dropping : boolean;
    align_rst : std_ulogic;
  end record;

  signal r, rin : regs_t;

  signal rx_config_valid_s : std_ulogic;
  signal rx_config_s : config_reg_t;
  signal rx_idle_match_s : std_ulogic;
  signal tx_send_config_s : std_ulogic;
  signal tx_config_s : config_reg_t;
  signal link_up_s : std_ulogic;
  signal symbol_expected_s : std_ulogic;
  signal autoneg_restart_s : std_ulogic;

  signal rx_flit_s : mii_flit_t;
  signal rx_flit_valid_s : std_ulogic;

  -- Adapter side and PCS side of the transmit flit stream
  signal tx_flit_s, pcs_flit_s : mii_flit_t;
  signal tx_flit_ready_s, pcs_flit_ready_s : std_ulogic;
  signal tx_sfd_s, rx_sfd_s : std_ulogic;

begin

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;

    if reset_n_i = '0' then
      r.dropping <= false;
      r.align_rst <= '1';
    end if;
  end process;

  transition: process(r, sgmii_i, symbol_expected_s, tx_flit_s,
                      pcs_flit_ready_s, link_up_s) is
    variable consumed_v : boolean;
  begin
    rin <= r;

    -- An end that believes it is aligned and does not like what it
    -- receives asks for another search.
    if sgmii_i.align_ready = '1'
      and (symbol_expected_s = '0'
           or sgmii_i.code_err = '1'
           or sgmii_i.disparity_err = '1') then
      rin.align_rst <= '1';
    else
      rin.align_rst <= '0';
    end if;

    -- Same acceptance as tx_mealy. A flit with neither valid nor
    -- error ends a frame.
    consumed_v := r.dropping or link_up_s = '0' or pcs_flit_ready_s = '1';
    if consumed_v then
      if tx_flit_s.valid = '0' and tx_flit_s.error = '0' then
        rin.dropping <= false;
      elsif link_up_s = '0' then
        rin.dropping <= true;
      end if;
    end if;
  end process;

  tx_mealy: process(r, tx_flit_s, pcs_flit_ready_s, link_up_s) is
  begin
    if r.dropping or link_up_s = '0' then
      pcs_flit_s.data <= (others => '-');
      pcs_flit_s.valid <= '0';
      pcs_flit_s.error <= '0';
      tx_flit_ready_s <= '1';
    else
      pcs_flit_s <= tx_flit_s;
      tx_flit_ready_s <= pcs_flit_ready_s;
    end if;
  end process;

  link_up_o <= link_up_s;
  autoneg_restart_s <= not sgmii_i.align_ready;
  sgmii_o.align_rst <= r.align_rst;
  sgmii_o.valid_symbol <= symbol_expected_s
                          and not sgmii_i.code_err
                          and not sgmii_i.disparity_err;

  pcs_rx: work.sgmii.sgmii_pcs_rx
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_i,
      clk_cor_i => sgmii_i.clk_cor,
      symbol_i => sgmii_i.symbol,
      symbol_expected_o => symbol_expected_s,
      flit_o => rx_flit_s,
      config_valid_o => rx_config_valid_s,
      config_o => rx_config_s,
      valid_o => rx_flit_valid_s,
      idle_match_o => rx_idle_match_s
      );

  rx_to_axi: work.flit.mii_flit_to_axi4_stream
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_i,
      flit_i => rx_flit_s,
      valid_i => rx_flit_valid_s,
      out_o => rx_o,
      out_i => rx_i,
      sfd_o => rx_sfd_s
      );

  pcs_tx: work.sgmii.sgmii_pcs_tx
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_i,
      flit_i => pcs_flit_s,
      flit_ready_o => pcs_flit_ready_s,
      symbol_o => sgmii_o.symbol,
      disparity_o => sgmii_o.tx_disparity,
      send_config_i => tx_send_config_s,
      config_i => tx_config_s,
      link_up_i => link_up_s
      );

  tx_from_axi: work.flit.mii_flit_from_axi4_stream
    generic map(
      pre_count_c => 7,
      -- IEEE 802.3 clause 35: the gap includes End of Packet and
      -- Carrier Extend.
      ipg_c => 80
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_i,
      in_i => tx_i,
      in_o => tx_o,
      underrun_o => open,
      packet_o => open,
      flit_o => tx_flit_s,
      ready_i => tx_flit_ready_s,
      sfd_o => tx_sfd_s
      );

  -- SFD strobes, registered. Discarded frames do not strobe.
  sfd: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      tx_sfd_o <= tx_sfd_s and pcs_flit_s.valid;
      rx_sfd_o <= rx_sfd_s;
    end if;

    if reset_n_i = '0' then
      tx_sfd_o <= '0';
      rx_sfd_o <= '0';
    end if;
  end process;

  autoneg: work.sgmii.sgmii_autoneg
    generic map(
      link_timer_cycles_c => link_timer_cycles(sgmii_mode_c, link_timer_c)
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_i,
      config_i => config_reg(sgmii_mode_c),
      restart_i => autoneg_restart_s,
      rx_config_valid_i => rx_config_valid_s,
      rx_config_i => rx_config_s,
      rx_idle_i => rx_idle_match_s,
      send_config_o => tx_send_config_s,
      tx_config_o => tx_config_s,
      link_up_o => link_up_s,
      partner_config_o => open
      );

end architecture;
