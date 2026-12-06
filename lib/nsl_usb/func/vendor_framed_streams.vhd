library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_usb, nsl_logic, nsl_data, nsl_bnoc, nsl_amba;
use nsl_usb.usb.all;
use nsl_usb.sie.all;
use nsl_usb.device.all;
use nsl_usb.descriptor.all;
use nsl_data.bytestream.all;
use nsl_logic.bool.all;

entity vendor_framed_streams is
  generic (
    vendor_id_c            : unsigned(15 downto 0);
    product_id_c           : unsigned(15 downto 0);
    device_version_c       : unsigned(15 downto 0);
    manufacturer_c         : string                := "";
    product_c              : string                := "";
    serial_c               : string                := "";
    hs_supported_c         : boolean               := false;
    self_powered_c         : boolean               := false;
    phy_clock_rate_c : integer := 60000000;
    in_count_c : endpoint_idx_t;
    out_count_c : endpoint_idx_t;
    framed_fs_mps_l2_c : integer range 3 to 6 := 6;
    framed_double_buffer_c : boolean := true
    );
  port (
    reset_n_i     : in  std_ulogic;
    app_reset_n_o : out std_ulogic;
    hs_o        : out std_ulogic;
    suspend_o   : out std_ulogic;
    online_o    : out std_ulogic;

    out_o : out nsl_amba.axi4_stream.master_vector(1 to out_count_c);
    out_i : in  nsl_amba.axi4_stream.slave_vector(1 to out_count_c);
    in_i  : in  nsl_amba.axi4_stream.master_vector(1 to in_count_c);
    in_o  : out nsl_amba.axi4_stream.slave_vector(1 to in_count_c);

    phy_data_o   : out nsl_usb.utmi.utmi_data8_sie2phy;
    phy_data_i   : in  nsl_usb.utmi.utmi_data8_phy2sie;
    phy_system_o : out nsl_usb.utmi.utmi_system_sie2phy;
    phy_system_i : in  nsl_usb.utmi.utmi_system_phy2sie
    );
end entity vendor_framed_streams;

architecture beh of vendor_framed_streams is

  signal out_cmd_s : transaction_cmd_vector(1 to out_count_c);
  signal out_rsp_s : transaction_rsp_vector(1 to out_count_c);
  signal in_cmd_s : transaction_cmd_vector(1 to in_count_c);
  signal in_rsp_s : transaction_rsp_vector(1 to in_count_c);
  signal app_reset_n : std_ulogic;

  function if_string(c: string; no: natural)
    return natural is
  begin
    if c'length /= 0 then
      return no;
    else
      return 0;
    end if;
  end function;

  function endpoints(direction : direction_t; count : natural; mps : integer)
    return byte_string
  is
  begin
    if count = 0 then
      return null_byte_string;
    end if;
    return endpoints(direction, count - 1, mps)
      & nsl_usb.descriptor.endpoint(
        direction => direction,
        number => count,
        ttype => EP_TTYPE_BULK,
        mps => mps);
  end function;

  function config_descriptor(mps : integer)
    return byte_string
  is
  begin
    return nsl_usb.descriptor.config(
      config_no => 1,
      self_powered => self_powered_c,
      max_power => 150,
      interface0 => nsl_usb.descriptor.interface(
        interface_number => 0,
        alt_setting => 0,
        class => 16#ff#, subclass => 16#ff#, protocol => 16#ff#,
        endpoints => endpoints(DEVICE_TO_HOST, in_count_c, mps)
                     & endpoints(HOST_TO_DEVICE, out_count_c, mps)));
  end function;

begin

  bus_interface: nsl_usb.device.bus_interface_utmi8
    generic map (
      hs_supported_c => hs_supported_c,
      phy_clock_rate_c => phy_clock_rate_c,

      device_descriptor_c => nsl_usb.descriptor.device(
        hs_support => hs_supported_c,
        mps => 64,
        vendor_id => vendor_id_c,
        product_id => product_id_c,
        device_version => device_version_c,
        manufacturer_str_index => if_string(manufacturer_c, 1),
        product_str_index => if_string(product_c, 2),
        serial_str_index => if_string(serial_c, 3)),

      device_qualifier_c => nsl_usb.descriptor.device_qualifier(
        usb_version => 16#0200#,
        mps0 => 64),

      fs_config_1_c => config_descriptor(mps => 2 ** framed_fs_mps_l2_c),
      hs_config_1_c => config_descriptor(mps => 2 ** 9),

      string_1_c => manufacturer_c,
      string_2_c => product_c,
      string_3_c => serial_c,

      in_ep_count_c => in_count_c,
      out_ep_count_c => out_count_c
      )
    port map(
      reset_n_i => reset_n_i,
      app_reset_n_o => app_reset_n,

      hs_o => hs_o,
      suspend_o => suspend_o,
      online_o => online_o,

      phy_system_o => phy_system_o,
      phy_system_i => phy_system_i,
      phy_data_o => phy_data_o,
      phy_data_i => phy_data_i,

      transaction_out_o => out_cmd_s,
      transaction_out_i => out_rsp_s,
      transaction_in_o => in_cmd_s,
      transaction_in_i => in_rsp_s
      );

  ins: for i in 1 to in_count_c
  generate
    signal framed_s : nsl_bnoc.framed.framed_bus_t;
  begin
    endpoint: nsl_usb.device.device_ep_framed_in
      generic map(
        hs_supported_c => hs_supported_c,
        fs_mps_l2_c => framed_fs_mps_l2_c,
        double_buffer_c => framed_double_buffer_c
        )
      port map(
        clock_i => phy_system_i.clock,
        reset_n_i => app_reset_n,

        transaction_i => in_cmd_s(i),
        transaction_o => in_rsp_s(i),

        framed_i => framed_s.req,
        framed_o => framed_s.ack
        );

    adapter: nsl_bnoc.axi_adapter.axi4_stream_to_framed
      port map(
        clock_i => phy_system_i.clock,
        reset_n_i => app_reset_n,

        axi_i => in_i(i),
        axi_o => in_o(i),

        framed_o => framed_s.req,
        framed_i => framed_s.ack
        );
  end generate;

  outs: for i in 1 to out_count_c
  generate
    signal framed_s : nsl_bnoc.framed.framed_bus_t;
  begin
    endpoint: nsl_usb.device.device_ep_framed_out
      generic map(
        hs_supported_c => hs_supported_c,
        fs_mps_l2_c => framed_fs_mps_l2_c,
        double_buffer_c => framed_double_buffer_c
        )
      port map(
        clock_i => phy_system_i.clock,
        reset_n_i => app_reset_n,

        transaction_i => out_cmd_s(i),
        transaction_o => out_rsp_s(i),

        framed_o => framed_s.req,
        framed_i => framed_s.ack
        );

    adapter: nsl_bnoc.axi_adapter.framed_to_axi4_stream
      port map(
        clock_i => phy_system_i.clock,
        reset_n_i => app_reset_n,

        framed_i => framed_s.req,
        framed_o => framed_s.ack,

        axi_o => out_o(i),
        axi_i => out_i(i)
        );
  end generate;

  app_reset_n_o <= app_reset_n;

end architecture;
