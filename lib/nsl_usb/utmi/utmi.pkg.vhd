library ieee;
use ieee.std_logic_1164.all;

library nsl_usb, nsl_data;
use nsl_data.bytestream.all;

package utmi is

  type utmi_op_mode_t is (
    UTMI_OP_MODE_NORMAL,
    UTMI_OP_MODE_NON_DRIVING,
    UTMI_OP_MODE_STUFF_DIS,
    UTMI_OP_MODE_RESERVED
    );

  -- Termination selection
  type utmi_mode_t is (
    UTMI_MODE_HS,
    UTMI_MODE_FS
    );

  -- Transceiver selection, LS_FS being low-speed packets on a
  -- full-speed link
  type utmi_xcvr_select_t is (
    UTMI_XCVR_HS,
    UTMI_XCVR_FS,
    UTMI_XCVR_LS,
    UTMI_XCVR_LS_FS
    );

  function to_logic(op_mode: utmi_op_mode_t) return std_ulogic_vector;
  function to_logic(mode: utmi_mode_t) return std_ulogic;
  function to_logic(xcvr: utmi_xcvr_select_t) return std_ulogic_vector;
  function to_op_mode(data: std_ulogic_vector(1 downto 0)) return utmi_op_mode_t;
  function to_mode(data: std_ulogic) return utmi_mode_t;
  function to_xcvr_select(data: std_ulogic_vector(1 downto 0)) return utmi_xcvr_select_t;

  -- OTG controls (UTMI+ level 2 and above, ULPI OTG Control register).
  type utmi_otg_sie2phy is
  record
    dp_pulldown : std_ulogic;
    dm_pulldown : std_ulogic;
    dischrg_vbus : std_ulogic;
    chrg_vbus : std_ulogic;
    drv_vbus : std_ulogic;
    -- Enables an external VBUS supply
    drv_vbus_external : std_ulogic;
  end record;

  -- All OTG controls off
  constant utmi_otg_none_c : utmi_otg_sie2phy := (others => '0');

  type utmi_system_sie2phy is
  record
    xcvr_select : utmi_xcvr_select_t;
    term_select : utmi_mode_t;
    suspend : boolean; -- active high
    op_mode : utmi_op_mode_t;
    reset : std_ulogic; -- active high
    otg : utmi_otg_sie2phy;
  end record;

  -- VBUS comparators: vbus_valid above VBUS valid (A-device) threshold,
  -- session_valid above session valid threshold, session_end below
  -- session end threshold. A PHY without VBUS sensing reports a valid
  -- VBUS.
  type utmi_vbus_phy2sie is
  record
    vbus_valid : std_ulogic;
    session_valid : std_ulogic;
    session_end : std_ulogic;
  end record;

  constant utmi_vbus_valid_c : utmi_vbus_phy2sie := (vbus_valid => '1',
                                                     session_valid => '1',
                                                     session_end => '0');

  -- VBUS comparators from the VbusState field of an ULPI RX CMD
  function to_vbus(state: std_ulogic_vector(1 downto 0)) return utmi_vbus_phy2sie;

  type utmi_system_phy2sie is
  record
    clock : std_ulogic;
    line_state : nsl_usb.usb.usb_symbol_t;
    vbus : utmi_vbus_phy2sie;
    -- ID pin, '1' when floating (B-device)
    id : std_ulogic;
    -- Host disconnect detected, for a host in HS mode
    host_disconnect : std_ulogic;
  end record;

  type utmi_data8_sie2phy is
  record
    data : byte;
    tx_valid : std_ulogic;
  end record;

  type utmi_data8_phy2sie is
  record
    tx_ready : std_ulogic;

    data : byte;
    rx_valid : std_ulogic;
    rx_active : std_ulogic;
    rx_error : std_ulogic;
  end record;

  type utmi8_phy2sie is
  record
    data: utmi_data8_phy2sie;
    system: utmi_system_phy2sie;
  end record;

  type utmi8_sie2phy is
  record
    data: utmi_data8_sie2phy;
    system: utmi_system_sie2phy;
  end record;

  type utmi8_bus is
  record
    phy2sie: utmi8_phy2sie;
    sie2phy: utmi8_sie2phy;
  end record;

end package utmi;

package body utmi is

  function to_logic(op_mode: utmi_op_mode_t) return std_ulogic_vector
  is
  begin
    case op_mode is
      when UTMI_OP_MODE_NORMAL => return "00";
      when UTMI_OP_MODE_NON_DRIVING => return "01";
      when UTMI_OP_MODE_STUFF_DIS => return "10";
      when UTMI_OP_MODE_RESERVED => return "11";
    end case;
  end function;

  function to_logic(mode: utmi_mode_t) return std_ulogic
  is
  begin
    if mode = UTMI_MODE_HS then
      return '0';
    else
      return '1';
    end if;
  end function;

  function to_logic(xcvr: utmi_xcvr_select_t) return std_ulogic_vector
  is
  begin
    case xcvr is
      when UTMI_XCVR_HS => return "00";
      when UTMI_XCVR_FS => return "01";
      when UTMI_XCVR_LS => return "10";
      when UTMI_XCVR_LS_FS => return "11";
    end case;
  end function;

  function to_xcvr_select(data: std_ulogic_vector(1 downto 0)) return utmi_xcvr_select_t
  is
  begin
    case data is
      when "00" => return UTMI_XCVR_HS;
      when "01" => return UTMI_XCVR_FS;
      when "10" => return UTMI_XCVR_LS;
      when others => return UTMI_XCVR_LS_FS;
    end case;
  end function;

  function to_vbus(state: std_ulogic_vector(1 downto 0)) return utmi_vbus_phy2sie
  is
    variable ret : utmi_vbus_phy2sie;
  begin
    ret.vbus_valid := '0';
    ret.session_valid := '0';
    ret.session_end := '0';
    case state is
      when "00" => ret.session_end := '1';
      when "10" => ret.session_valid := '1';
      when "11" => ret.session_valid := '1';
                   ret.vbus_valid := '1';
      when others => null;
    end case;
    return ret;
  end function;

  function to_op_mode(data: std_ulogic_vector(1 downto 0)) return utmi_op_mode_t
  is
  begin
    case data is
      when "00" => return UTMI_OP_MODE_NORMAL;
      when "01" => return UTMI_OP_MODE_NON_DRIVING;
      when "10" => return UTMI_OP_MODE_STUFF_DIS;
      when others => return UTMI_OP_MODE_RESERVED;
    end case;
  end function;

  function to_mode(data: std_ulogic) return utmi_mode_t
  is
  begin
    if data = '1' then
      return UTMI_MODE_FS;
    else
      return UTMI_MODE_HS;
    end if;
  end function;

end package body;
