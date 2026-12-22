library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_coresight;
use nsl_coresight.transactor.all;
use nsl_coresight.apb_transactor.all;

entity apb_dp_transactor is
  generic(
    config_c : nsl_amba.apb.config_t;
    prescaler_width_c : natural range 1 to 32 := 18
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;

    apb_i : in nsl_amba.apb.master_t;
    apb_o : out nsl_amba.apb.slave_t;

    swd_o : out nsl_coresight.swd.swd_master_o;
    swd_i : in nsl_coresight.swd.swd_master_i
    );
end entity;

architecture beh of apb_dp_transactor is

  type state_t is (
    ST_RESET,
    ST_IDLE,
    ST_CMD,
    ST_RSP,
    ST_READ_DONE
    );

  type regs_t is
  record
    state : state_t;
    cmd : dp_cmd_data;
    -- Operation is a DP or AP access, setting the status
    is_access : boolean;
    is_read : boolean;
    data : std_ulogic_vector(31 downto 0);
    status : std_ulogic_vector(3 downto 0);
    divisor, tick_left : unsigned(prescaler_width_c-1 downto 0);
  end record;

  signal r, rin : regs_t;

  signal reg_no_s : integer range 0 to 63;
  signal w_value_s, r_value_s : unsigned(31 downto 0);
  signal w_strobe_s, w_ready_s, r_strobe_s, r_valid_s : std_ulogic;

  signal tick_s : std_ulogic;
  signal cmd_valid_s, cmd_ready_s, rsp_valid_s, rsp_ready_s : std_ulogic;
  signal rsp_s : dp_rsp_data;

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
      w_ready_i => w_ready_s,
      r_value_i => r_value_s,
      r_strobe_o => r_strobe_s,
      r_valid_i => r_valid_s
      );

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;

    if reset_n_i = '0' then
      r.state <= ST_RESET;
      r.status <= (others => '0');
      r.divisor <= (others => '1');
      r.tick_left <= (others => '0');
    end if;
  end process;

  transition: process(r, reg_no_s, w_value_s, w_strobe_s, r_strobe_s,
                      cmd_ready_s, rsp_valid_s, rsp_s) is
    variable reg_no : unsigned(5 downto 0);
  begin
    rin <= r;

    if r.tick_left = 0 then
      rin.tick_left <= r.divisor;
    else
      rin.tick_left <= r.tick_left - 1;
    end if;
    reg_no := to_unsigned(reg_no_s, 6);

    case r.state is
      when ST_RESET =>
        rin.state <= ST_IDLE;

      when ST_IDLE =>
        rin.is_access <= false;
        rin.is_read <= false;

        if w_strobe_s = '1' then
          rin.cmd.data <= std_ulogic_vector(w_value_s);

          case reg_no_s is
            when SWD_APB_REG_DP0 to SWD_APB_REG_AP0 + 3 =>
              rin.is_access <= true;
              rin.cmd.op <= "10" & reg_no(2) & "000" & std_ulogic_vector(reg_no(1 downto 0));
              rin.state <= ST_CMD;

            when SWD_APB_REG_DIVISOR =>
              rin.divisor <= w_value_s(r.divisor'range);
              -- Do not wait for the end of a period of the previous rate.
              rin.tick_left <= w_value_s(r.divisor'range);

            when SWD_APB_REG_TURNAROUND =>
              rin.cmd.op <= "110100" & std_ulogic_vector(w_value_s(1 downto 0));
              rin.state <= ST_CMD;

            when SWD_APB_REG_RUN_LOW =>
              rin.cmd.op <= "00" & std_ulogic_vector(w_value_s(5 downto 0));
              rin.state <= ST_CMD;

            when SWD_APB_REG_RUN_HIGH =>
              rin.cmd.op <= "01" & std_ulogic_vector(w_value_s(5 downto 0));
              rin.state <= ST_CMD;

            when SWD_APB_REG_BITS1 to SWD_APB_REG_BITS32 =>
              rin.cmd.op <= "111" & std_ulogic_vector(reg_no(4 downto 0));
              rin.state <= ST_CMD;

            when others =>
              null;
          end case;

        elsif r_strobe_s = '1' and reg_no_s < SWD_APB_REG_AP0 + 4 then
          rin.is_access <= true;
          rin.is_read <= true;
          rin.cmd.op <= "10" & reg_no(2) & "100" & std_ulogic_vector(reg_no(1 downto 0));
          rin.state <= ST_CMD;
        end if;

      when ST_CMD =>
        if cmd_ready_s = '1' then
          rin.state <= ST_RSP;
        end if;

      when ST_RSP =>
        if rsp_valid_s = '1' then
          rin.state <= ST_IDLE;
          if r.is_access then
            -- par_ok is actually set on a parity error
            rin.status <= rsp_s.par_ok & rsp_s.ack;
          end if;
          if r.is_read then
            rin.data <= rsp_s.data;
            rin.state <= ST_READ_DONE;
          end if;
        end if;

      when ST_READ_DONE =>
        -- The read is still waiting on the bus, it takes the data now.
        rin.state <= ST_IDLE;
    end case;
  end process;

  w_ready_s <= '1' when r.state = ST_IDLE else '0';
  cmd_valid_s <= '1' when r.state = ST_CMD else '0';
  rsp_ready_s <= '1' when r.state = ST_RSP else '0';

  read: process(r, reg_no_s) is
  begin
    r_value_s <= unsigned(r.data);
    r_valid_s <= '0';

    if r.state = ST_READ_DONE then
      r_valid_s <= '1';
    elsif r.state = ST_IDLE and reg_no_s >= SWD_APB_REG_AP0 + 4 then
      r_valid_s <= '1';
      r_value_s <= (others => '0');
      if reg_no_s = SWD_APB_REG_STATUS then
        r_value_s(3 downto 0) <= unsigned(r.status);
      elsif reg_no_s = SWD_APB_REG_DIVISOR then
        r_value_s <= resize(r.divisor, 32);
      end if;
    end if;
  end process;

  tick_s <= '1' when r.tick_left = 0 else '0';

  dp: nsl_coresight.transactor.dp_transactor
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_i,

      tick_i => tick_s,

      cmd_valid_i => cmd_valid_s,
      cmd_ready_o => cmd_ready_s,
      cmd_data_i => r.cmd,

      rsp_valid_o => rsp_valid_s,
      rsp_ready_i => rsp_ready_s,
      rsp_data_o => rsp_s,

      swd_o => swd_o,
      swd_i => swd_i
      );

end architecture;
