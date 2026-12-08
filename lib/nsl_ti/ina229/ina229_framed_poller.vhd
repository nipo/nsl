library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_bnoc, nsl_spi, work;
use nsl_spi.transactor.all;
use work.ina229.all;

entity ina229_framed_poller is
  generic(
    registers_c : register_mask_t := vbus_current_c;
    slave_no_c : natural range 0 to 6;
    divisor_c : natural range 1 to 128;
    frame_gap_c : natural := 0
    );
  port(
    reset_n_i : in std_ulogic;
    clock_i   : in std_ulogic;

    enable_i : in std_ulogic := '1';

    cmd_o : out nsl_bnoc.framed.framed_req;
    cmd_i : in  nsl_bnoc.framed.framed_ack;
    rsp_i : in  nsl_bnoc.framed.framed_req;
    rsp_o : out nsl_bnoc.framed.framed_ack;

    result_o : out result_vector
    );
end entity;

architecture beh of ina229_framed_poller is

  constant div_c : unsigned(6 downto 0) := to_unsigned(divisor_c - 1, 7);
  constant cs_c : std_ulogic_vector(2 downto 0) := std_ulogic_vector(to_unsigned(slave_no_c, 3));

  -- Response bytes before the register value: echoes of DIVH, DIVL,
  -- SELECT and SHIFT_IO, then the byte read with the register command.
  constant rsp_skip_c : natural := 5;

  function first_register return register_t
  is
  begin
    for r in register_t
    loop
      if registers_c(r) then
        return r;
      end if;
    end loop;
    return register_t'low;
  end function;

  function next_register(cur : register_t) return register_t
  is
    variable r : register_t := cur;
  begin
    for i in 0 to register_t'pos(register_t'high)
    loop
      if r = register_t'high then
        r := register_t'low;
      else
        r := register_t'succ(r);
      end if;
      if registers_c(r) then
        return r;
      end if;
    end loop;
    return cur;
  end function;

  type cmd_state_t is (
    ST_CMD_RESET,
    ST_CMD_GAP,
    ST_CMD_IDLE,
    ST_CMD_DIVH,
    ST_CMD_DIVL,
    ST_CMD_SELECT,
    ST_CMD_SHIFT,
    ST_CMD_ADDR,
    ST_CMD_DATA,
    ST_CMD_UNSELECT,
    ST_CMD_WAIT
    );

  type rsp_state_t is (
    ST_RSP_IDLE,
    ST_RSP_SKIP,
    ST_RSP_DATA,
    ST_RSP_UNSELECT,
    ST_RSP_FLUSH,
    ST_RSP_STORE
    );

  type regs_t is record
    cmd_state : cmd_state_t;
    rsp_state : rsp_state_t;
    reg : register_t;
    -- Bytes left in the current command or response step
    cmd_left, rsp_left : natural range 0 to rsp_skip_c;
    gap : natural range 0 to frame_gap_c;
    word : value_t;
    result : result_vector;
  end record;

  signal r, rin : regs_t;

begin

  regs: process(clock_i, reset_n_i)
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;
    if reset_n_i = '0' then
      r.cmd_state <= ST_CMD_RESET;
      r.rsp_state <= ST_RSP_IDLE;
      r.result <= (others => result_none_c);
    end if;
  end process;

  transition: process(r, cmd_i, rsp_i, enable_i)
  begin
    rin <= r;

    for reg in register_t
    loop
      rin.result(reg).strobe <= '0';
    end loop;

    case r.cmd_state is
      when ST_CMD_RESET =>
        rin.reg <= first_register;
        rin.cmd_state <= ST_CMD_IDLE;

      when ST_CMD_GAP =>
        if r.gap /= 0 then
          rin.gap <= r.gap - 1;
        else
          rin.cmd_state <= ST_CMD_IDLE;
        end if;

      when ST_CMD_IDLE =>
        if enable_i = '1' then
          rin.cmd_state <= ST_CMD_DIVH;
        end if;

      when ST_CMD_DIVH =>
        if cmd_i.ready = '1' then
          rin.cmd_state <= ST_CMD_DIVL;
        end if;

      when ST_CMD_DIVL =>
        if cmd_i.ready = '1' then
          rin.cmd_state <= ST_CMD_SELECT;
        end if;

      when ST_CMD_SELECT =>
        if cmd_i.ready = '1' then
          rin.cmd_state <= ST_CMD_SHIFT;
        end if;

      when ST_CMD_SHIFT =>
        if cmd_i.ready = '1' then
          rin.cmd_state <= ST_CMD_ADDR;
        end if;

      when ST_CMD_ADDR =>
        if cmd_i.ready = '1' then
          rin.cmd_left <= register_bytes(r.reg) - 1;
          rin.cmd_state <= ST_CMD_DATA;
        end if;

      when ST_CMD_DATA =>
        if cmd_i.ready = '1' then
          if r.cmd_left = 0 then
            rin.cmd_state <= ST_CMD_UNSELECT;
          else
            rin.cmd_left <= r.cmd_left - 1;
          end if;
        end if;

      when ST_CMD_UNSELECT =>
        if cmd_i.ready = '1' then
          rin.cmd_state <= ST_CMD_WAIT;
        end if;

      when ST_CMD_WAIT =>
        if r.rsp_state = ST_RSP_IDLE then
          rin.reg <= next_register(r.reg);
          rin.gap <= frame_gap_c;
          rin.cmd_state <= ST_CMD_GAP;
        end if;
    end case;

    case r.rsp_state is
      when ST_RSP_IDLE =>
        if r.cmd_state = ST_CMD_DIVH then
          rin.rsp_left <= rsp_skip_c - 1;
          rin.rsp_state <= ST_RSP_SKIP;
        end if;

      when ST_RSP_SKIP =>
        if rsp_i.valid = '1' then
          if rsp_i.last = '1' then
            rin.rsp_state <= ST_RSP_IDLE;
          elsif r.rsp_left = 0 then
            rin.rsp_left <= register_bytes(r.reg) - 1;
            rin.word <= (others => '0');
            rin.rsp_state <= ST_RSP_DATA;
          else
            rin.rsp_left <= r.rsp_left - 1;
          end if;
        end if;

      when ST_RSP_DATA =>
        if rsp_i.valid = '1' then
          rin.word <= r.word(15 downto 0) & rsp_i.data;
          if rsp_i.last = '1' then
            rin.rsp_state <= ST_RSP_IDLE;
          elsif r.rsp_left = 0 then
            rin.rsp_state <= ST_RSP_UNSELECT;
          else
            rin.rsp_left <= r.rsp_left - 1;
          end if;
        end if;

      when ST_RSP_UNSELECT =>
        if rsp_i.valid = '1' then
          if rsp_i.last = '1' then
            rin.rsp_state <= ST_RSP_STORE;
          else
            rin.rsp_state <= ST_RSP_FLUSH;
          end if;
        end if;

      when ST_RSP_FLUSH =>
        if rsp_i.valid = '1' and rsp_i.last = '1' then
          rin.rsp_state <= ST_RSP_IDLE;
        end if;

      when ST_RSP_STORE =>
        rin.result(r.reg).value <= r.word;
        rin.result(r.reg).valid <= '1';
        rin.result(r.reg).strobe <= '1';
        rin.rsp_state <= ST_RSP_IDLE;
    end case;
  end process;

  moore: process(r)
  begin
    cmd_o.valid <= '0';
    cmd_o.data <= (others => '-');
    cmd_o.last <= '0';

    case r.cmd_state is
      when ST_CMD_DIVH =>
        cmd_o.valid <= '1';
        cmd_o.data <= SPI_CMD_DIVH(7 downto 4) & std_ulogic_vector(div_c(6 downto 3));

      when ST_CMD_DIVL =>
        cmd_o.valid <= '1';
        cmd_o.data <= SPI_CMD_DIVL(7 downto 3) & std_ulogic_vector(div_c(2 downto 0));

      when ST_CMD_SELECT =>
        cmd_o.valid <= '1';
        cmd_o.data <= SPI_CMD_SELECT(7 downto 5) & "01" & cs_c;

      when ST_CMD_SHIFT =>
        cmd_o.valid <= '1';
        cmd_o.data <= SPI_CMD_SHIFT_IO(7 downto 6)
                      & std_ulogic_vector(to_unsigned(register_bytes(r.reg), 6));

      when ST_CMD_ADDR =>
        cmd_o.valid <= '1';
        -- Address, 0, read
        cmd_o.data <= std_ulogic_vector(to_unsigned(register_address(r.reg), 6)) & "01";

      when ST_CMD_DATA =>
        cmd_o.valid <= '1';
        cmd_o.data <= x"00";

      when ST_CMD_UNSELECT =>
        cmd_o.valid <= '1';
        cmd_o.data <= SPI_CMD_UNSELECT;
        cmd_o.last <= '1';

      when others =>
        null;
    end case;

    case r.rsp_state is
      when ST_RSP_SKIP | ST_RSP_DATA | ST_RSP_UNSELECT | ST_RSP_FLUSH =>
        rsp_o.ready <= '1';
      when others =>
        rsp_o.ready <= '0';
    end case;
  end process;

  result_o <= r.result;

end architecture;
