library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_bnoc, nsl_spi, nsl_data, work;
use nsl_data.bytestream.all;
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

    value_o : out value_vector;
    valid_o : out register_bits;
    strobe_o : out register_bits
    );
end entity;

architecture beh of ina229_framed_poller is

  -- Divisor, select (mode 1), full-duplex shift command
  constant prefix_c : byte_string := nsl_spi.transactor.spi_div(divisor_c)
                                     & nsl_spi.transactor.spi_select(slave_no_c, mode => 1);
  constant unselect_c : byte := "00000111";
  -- Prefix, shift command, register command, up to 3 data bytes,
  -- unselect
  constant frame_max_c : natural := prefix_c'length + 1 + 1 + 3 + 1;
  -- The response echoes command bytes and replaces the shifted bytes
  -- by the ones read. First read byte comes with the register command.
  constant data_offset_c : natural := prefix_c'length + 2;

  subtype frame_t is byte_string(0 to frame_max_c-1);

  function frame(reg : register_t) return frame_t
  is
    variable ret : frame_t := (others => x"00");
    constant n : natural := register_bytes(reg);
    constant mosi : byte_string(0 to n) := (others => x"00");
    constant shift : byte_string := nsl_spi.transactor.spi_shift(mosi, true);
  begin
    ret(0 to prefix_c'length-1) := prefix_c;
    ret(prefix_c'length) := shift(shift'left);
    -- Address, 0, read
    ret(prefix_c'length + 1) := std_ulogic_vector(to_unsigned(register_address(reg), 6)) & "01";
    ret(data_offset_c + n) := unselect_c;
    return ret;
  end function;

  function frame_size(reg : register_t) return natural
  is
  begin
    return data_offset_c + register_bytes(reg) + 1;
  end function;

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

  type state_t is (
    ST_RESET,
    ST_GAP,
    ST_IDLE,
    ST_SEND,
    ST_RECV,
    ST_STORE
    );

  type regs_t is record
    state : state_t;
    reg : register_t;
    frame : frame_t;
    size : natural range 0 to frame_max_c;
    cmd_index, rsp_index : natural range 0 to frame_max_c;
    word : value_t;
    gap : natural range 0 to frame_gap_c;
    value : value_vector;
    valid, strobe : register_bits;
  end record;

  signal r, rin : regs_t;

begin

  regs: process(clock_i, reset_n_i)
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;
    if reset_n_i = '0' then
      r.state <= ST_RESET;
      r.value <= (others => (others => '0'));
      r.valid <= (others => '0');
      r.strobe <= (others => '0');
    end if;
  end process;

  transition: process(r, cmd_i, rsp_i, enable_i)
  begin
    rin <= r;
    rin.strobe <= (others => '0');

    -- Responses are taken as they come, the transactor may send them
    -- while commands are still going.
    if (r.state = ST_SEND or r.state = ST_RECV) and rsp_i.valid = '1' then
      if r.rsp_index >= data_offset_c
        and r.rsp_index < r.size - 1 then
        rin.word <= r.word(15 downto 0) & std_ulogic_vector(rsp_i.data);
      end if;
      if r.rsp_index /= frame_max_c then
        rin.rsp_index <= r.rsp_index + 1;
      end if;
      if rsp_i.last = '1' then
        rin.state <= ST_STORE;
      end if;
    end if;

    case r.state is
      when ST_RESET =>
        rin.reg <= first_register;
        rin.gap <= 0;
        rin.state <= ST_IDLE;

      when ST_GAP =>
        if r.gap /= 0 then
          rin.gap <= r.gap - 1;
        else
          rin.state <= ST_IDLE;
        end if;

      when ST_IDLE =>
        if enable_i = '1' then
          rin.frame <= frame(r.reg);
          rin.size <= frame_size(r.reg);
          rin.word <= (others => '0');
          rin.cmd_index <= 0;
          rin.rsp_index <= 0;
          rin.state <= ST_SEND;
        end if;

      when ST_SEND =>
        if cmd_i.ready = '1' then
          if r.cmd_index = r.size - 1 then
            if not (rsp_i.valid = '1' and rsp_i.last = '1') then
              rin.state <= ST_RECV;
            end if;
          end if;
          rin.cmd_index <= r.cmd_index + 1;
        end if;

      when ST_RECV =>
        null;

      when ST_STORE =>
        if register_bytes(r.reg) = 2 then
          rin.value(r.reg) <= x"00" & r.word(15 downto 0);
        else
          rin.value(r.reg) <= r.word;
        end if;
        rin.valid(r.reg) <= '1';
        rin.strobe(r.reg) <= '1';
        rin.reg <= next_register(r.reg);
        rin.gap <= frame_gap_c;
        rin.state <= ST_GAP;
    end case;
  end process;

  moore: process(r)
  begin
    cmd_o.valid <= '0';
    cmd_o.data <= (others => '-');
    cmd_o.last <= '-';
    rsp_o.ready <= '0';

    case r.state is
      when ST_SEND =>
        cmd_o.valid <= '1';
        cmd_o.data <= r.frame(r.cmd_index);
        if r.cmd_index = r.size - 1 then
          cmd_o.last <= '1';
        else
          cmd_o.last <= '0';
        end if;
        rsp_o.ready <= '1';

      when ST_RECV =>
        rsp_o.ready <= '1';

      when others =>
        null;
    end case;
  end process;

  value_o <= r.value;
  valid_o <= r.valid;
  strobe_o <= r.strobe;

end architecture;
