library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_wishbone;
use nsl_wishbone.wishbone.all;

entity wishbone_apb_bridge is
  generic(
    wb_config_c : nsl_wishbone.wishbone.wb_config_t;
    apb_config_c : nsl_amba.apb.config_t
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;

    wb_i : in nsl_wishbone.wishbone.wb_req_t;
    wb_o : out nsl_wishbone.wishbone.wb_ack_t;

    apb_o : out nsl_amba.apb.master_t;
    apb_i : in nsl_amba.apb.slave_t
    );
end entity;

architecture beh of wishbone_apb_bridge is

  constant sel_all_c : std_ulogic_vector(wb_sel_width(wb_config_c)-1 downto 0) := (others => '1');

  type state_t is (
    ST_RESET,
    ST_IDLE,
    ST_SETUP,
    ST_ACCESS,
    ST_RESPOND
    );

  type regs_t is
  record
    state : state_t;
    write : boolean;
    error : boolean;
    aborted : boolean;
    address : unsigned(apb_config_c.address_width-1 downto 0);
    data : std_ulogic_vector(wb_data_width(wb_config_c)-1 downto 0);
    sel : std_ulogic_vector(wb_sel_width(wb_config_c)-1 downto 0);
  end record;

  signal r, rin : regs_t;

begin

  assert wb_config_c.bus_type = WB_CLASSIC_STANDARD
    or wb_config_c.bus_type = WB_CLASSIC_PIPELINED
    report "Only classic Wishbone buses are supported"
    severity failure;

  assert wb_config_c.port_size_l2 = apb_config_c.data_bus_width_l2 + 3
    report "Wishbone and APB data widths must match"
    severity failure;

  assert wb_config_c.port_granularity_l2 = 3
    report "Wishbone granularity must be one byte"
    severity failure;

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;

    if reset_n_i = '0' then
      r.state <= ST_RESET;
    end if;
  end process;

  transition: process(r, wb_i, apb_i) is
  begin
    rin <= r;

    if not wbc_is_cycle(wb_config_c, wb_i) then
      rin.aborted <= true;
    end if;

    case r.state is
      when ST_RESET =>
        rin.state <= ST_IDLE;

      when ST_IDLE =>
        rin.aborted <= false;
        if wbc_is_active(wb_config_c, wb_i) then
          rin.write <= wbc_is_write(wb_config_c, wb_i);
          rin.error <= false;
          rin.address <= resize(wbc_address(wb_config_c, wb_i), rin.address'length);
          rin.data <= wbc_data(wb_config_c, wb_i);
          rin.sel <= wbc_sel(wb_config_c, wb_i);
          rin.state <= ST_SETUP;

          if wbc_is_write(wb_config_c, wb_i)
            and not apb_config_c.has_strb
            and wbc_sel(wb_config_c, wb_i) /= sel_all_c then
            rin.error <= true;
            rin.state <= ST_RESPOND;
          end if;
        end if;

      when ST_SETUP =>
        rin.state <= ST_ACCESS;

      when ST_ACCESS =>
        if nsl_amba.apb.is_ready(apb_config_c, apb_i) then
          rin.error <= nsl_amba.apb.is_error(apb_config_c, apb_i);
          rin.data <= std_ulogic_vector(nsl_amba.apb.value(apb_config_c, apb_i));
          rin.state <= ST_RESPOND;
        end if;

      when ST_RESPOND =>
        rin.state <= ST_IDLE;
    end case;
  end process;

  apb: process(r) is
    variable phase : nsl_amba.apb.phase_t;
  begin
    apb_o <= nsl_amba.apb.transfer_idle(apb_config_c);

    phase := nsl_amba.apb.PHASE_ACCESS;
    if r.state = ST_SETUP then
      phase := nsl_amba.apb.PHASE_SETUP;
    end if;

    if r.state = ST_SETUP or r.state = ST_ACCESS then
      if r.write then
        apb_o <= nsl_amba.apb.write_transfer(apb_config_c,
                                             addr => r.address,
                                             value => unsigned(r.data),
                                             strb => r.sel,
                                             phase => phase);
      else
        apb_o <= nsl_amba.apb.read_transfer(apb_config_c,
                                            addr => r.address,
                                            phase => phase);
      end if;
    end if;
  end process;

  respond: process(r) is
    variable term : wb_term_t;
  begin
    term := WB_TERM_NONE;
    if r.state = ST_RESPOND and not r.aborted then
      term := WB_TERM_ACK;
      if r.error then
        term := WB_TERM_ERROR;
      end if;
    end if;

    wb_o <= wbc_ack(wb_config_c,
                    stall => wb_config_c.bus_type = WB_CLASSIC_PIPELINED
                    and r.state /= ST_IDLE,
                    term => term,
                    data => r.data);
  end process;

end architecture;
