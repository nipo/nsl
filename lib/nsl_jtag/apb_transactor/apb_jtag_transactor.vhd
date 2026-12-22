library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_jtag;
use nsl_jtag.ate.all;
use nsl_jtag.apb_transactor.all;

entity apb_jtag_transactor is
  generic(
    config_c : nsl_amba.apb.config_t;
    prescaler_width_c : natural range 1 to 32 := 18
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;

    apb_i : in nsl_amba.apb.master_t;
    apb_o : out nsl_amba.apb.slave_t;

    jtag_o : out nsl_jtag.jtag.jtag_ate_o;
    jtag_i : in nsl_jtag.jtag.jtag_ate_i
    );
end entity;

architecture beh of apb_jtag_transactor is

  type state_t is (
    ST_RESET,
    ST_IDLE,
    ST_CMD,
    -- The ATE takes its next command once the current one is over.
    ST_WAIT,
    ST_SHIFT_RSP
    );

  type regs_t is
  record
    state : state_t;
    op : ate_op;
    size_m1 : natural range 0 to 31;
    data : std_ulogic_vector(31 downto 0);
    divisor, tick_left : unsigned(prescaler_width_c-1 downto 0);
  end record;

  signal r, rin : regs_t;

  signal reg_no_s : integer range 0 to 63;
  signal w_value_s, r_value_s : unsigned(31 downto 0);
  signal w_strobe_s, idle_s : std_ulogic;

  signal tick_s : std_ulogic;
  signal cmd_valid_s, cmd_ready_s, rsp_valid_s, rsp_ready_s : std_ulogic;
  signal rsp_data_s : std_ulogic_vector(31 downto 0);

begin

  assert config_c.data_bus_width_l2 = 2 and config_c.address_width >= 8
    and config_c.has_ready
    report "APB needs 32-bit data, 8-bit address at least, and ready"
    severity failure;

  regmap: nsl_amba.apb.apb_regmap
    generic map(
      config_c => config_c,
      reg_count_l2_c => 6
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_i,

      apb_i => apb_i,
      apb_o => apb_o,

      reg_no_o => reg_no_s,
      w_value_o => w_value_s,
      w_strobe_o => w_strobe_s,
      w_ready_i => idle_s,
      r_value_i => r_value_s,
      r_strobe_o => open,
      r_valid_i => idle_s
      );

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;

    if reset_n_i = '0' then
      r.state <= ST_RESET;
      r.divisor <= (others => '1');
      r.tick_left <= (others => '0');
    end if;
  end process;

  transition: process(r, reg_no_s, w_value_s, w_strobe_s,
                      cmd_ready_s, rsp_valid_s, rsp_data_s) is
  begin
    rin <= r;

    if r.tick_left = 0 then
      rin.tick_left <= r.divisor;
    else
      rin.tick_left <= r.tick_left - 1;
    end if;

    case r.state is
      when ST_RESET =>
        rin.state <= ST_IDLE;

      when ST_IDLE =>
        if w_strobe_s = '1' then
          rin.size_m1 <= to_integer(w_value_s(4 downto 0));

          case reg_no_s is
            when JTAG_APB_REG_DIVISOR =>
              rin.divisor <= w_value_s(r.divisor'range);
              -- Do not wait for the end of a period of the previous rate.
              rin.tick_left <= w_value_s(r.divisor'range);

            when JTAG_APB_REG_RESET =>
              rin.op <= ATE_OP_RESET;
              rin.state <= ST_CMD;

            when JTAG_APB_REG_RTI =>
              rin.op <= ATE_OP_RTI;
              rin.state <= ST_CMD;

            when JTAG_APB_REG_SWD_TO_JTAG =>
              rin.op <= ATE_OP_SWD_TO_JTAG;
              rin.state <= ST_CMD;

            when JTAG_APB_REG_DR_CAPTURE =>
              rin.op <= ATE_OP_DR_CAPTURE;
              rin.state <= ST_CMD;

            when JTAG_APB_REG_IR_CAPTURE =>
              rin.op <= ATE_OP_IR_CAPTURE;
              rin.state <= ST_CMD;

            when JTAG_APB_REG_SHIFT1 to JTAG_APB_REG_SHIFT32 =>
              rin.op <= ATE_OP_SHIFT;
              rin.size_m1 <= reg_no_s - JTAG_APB_REG_SHIFT1;
              rin.data <= std_ulogic_vector(w_value_s);
              rin.state <= ST_CMD;

            when others =>
              null;
          end case;
        end if;

      when ST_CMD =>
        if cmd_ready_s = '1' then
          rin.state <= ST_WAIT;
          if r.op = ATE_OP_SHIFT then
            rin.state <= ST_SHIFT_RSP;
          end if;
        end if;

      when ST_WAIT =>
        if cmd_ready_s = '1' then
          rin.state <= ST_IDLE;
        end if;

      when ST_SHIFT_RSP =>
        if rsp_valid_s = '1' then
          rin.data <= rsp_data_s;
          rin.state <= ST_IDLE;
        end if;
    end case;
  end process;

  idle_s <= '1' when r.state = ST_IDLE else '0';
  cmd_valid_s <= '1' when r.state = ST_CMD else '0';
  rsp_ready_s <= '1' when r.state = ST_SHIFT_RSP else '0';

  read: process(r, reg_no_s) is
  begin
    r_value_s <= unsigned(r.data);
    if reg_no_s = JTAG_APB_REG_DIVISOR then
      r_value_s <= resize(r.divisor, 32);
    end if;
  end process;

  tick_s <= '1' when r.tick_left = 0 else '0';

  ate: nsl_jtag.ate.jtag_ate
    generic map(
      data_max_size => 32,
      allow_pipelining => false
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_i,

      tick_i => tick_s,

      cmd_ready_o => cmd_ready_s,
      cmd_valid_i => cmd_valid_s,
      cmd_op_i => r.op,
      cmd_data_i => r.data,
      cmd_size_m1_i => r.size_m1,

      rsp_ready_i => rsp_ready_s,
      rsp_valid_o => rsp_valid_s,
      rsp_data_o => rsp_data_s,

      jtag_o => jtag_o,
      jtag_i => jtag_i
      );

end architecture;
