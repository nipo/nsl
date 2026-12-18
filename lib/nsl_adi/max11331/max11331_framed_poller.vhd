library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_bnoc, nsl_spi, work;
use nsl_spi.transactor.all;
use work.max11331.all;

entity max11331_framed_poller is
  generic(
    slave_no_c : natural range 0 to 6;
    release_slave_no_c : natural range 0 to 6;
    divisor_c : natural range 1 to 128
    );
  port(
    reset_n_i : in std_ulogic;
    clock_i   : in std_ulogic;

    enable_i : in std_ulogic := '1';
    channels_i : in std_ulogic_vector(0 to channel_count_c-1);
    period_i : in unsigned;

    cmd_o : out nsl_bnoc.framed.framed_req;
    cmd_i : in  nsl_bnoc.framed.framed_ack;
    rsp_i : in  nsl_bnoc.framed.framed_req;
    rsp_o : out nsl_bnoc.framed.framed_ack;

    sampled_o : out std_ulogic;
    sample_o : out sample_t
    );
end entity;

architecture beh of max11331_framed_poller is

  constant div_c : unsigned(6 downto 0) := to_unsigned(divisor_c - 1, 7);

  -- Command frame: DIVH, DIVL, SELECT (mode 3), SHIFT_IO of 2 bytes,
  -- the request, SELECT of the release chip select, WIDTH of one bit,
  -- SHIFT_OUT of one word, its data, UNSELECT.
  constant cmd_last_c : natural := 10;
  -- Response frame: echoes of DIVH, DIVL, SELECT, SHIFT_IO, the two
  -- result bytes, echoes of SELECT, WIDTH, SHIFT_OUT and UNSELECT.
  constant rsp_select_c : natural := 2;
  constant rsp_high_c : natural := 4;
  constant rsp_low_c : natural := 5;
  constant rsp_last_c : natural := 9;

  -- ADC mode control: manual scan, channel select, channel id.
  constant scan_manual_c : std_ulogic_vector(15 downto 0) := x"0800";
  constant chan_id_c : std_ulogic_vector(15 downto 0) := x"0004";

  type cmd_state_t is (
    ST_CMD_RESET,
    ST_CMD_IDLE,
    ST_CMD_SEND,
    ST_CMD_WAIT
    );

  type rsp_state_t is (
    ST_RSP_IDLE,
    ST_RSP_GET
    );

  type regs_t is record
    cmd_state : cmd_state_t;
    rsp_state : rsp_state_t;
    cmd_index : natural range 0 to cmd_last_c;
    rsp_index : natural range 0 to rsp_last_c;
    channel : natural range 0 to channel_count_c-1;
    timer : unsigned(period_i'length-1 downto 0);
    -- The result of the current frame is one of a poller request
    primed : boolean;
    word : std_ulogic_vector(15 downto 0);
    sampled : std_ulogic;
    sample : sample_t;
  end record;

  signal r, rin : regs_t;

  function next_channel(cur : natural; mask : std_ulogic_vector)
    return natural
  is
    variable c : natural range 0 to channel_count_c-1 := cur;
  begin
    for i in 0 to channel_count_c-1
    loop
      if c = channel_count_c-1 then
        c := 0;
      else
        c := c + 1;
      end if;
      if mask(c) = '1' then
        return c;
      end if;
    end loop;
    return cur;
  end function;

  function request(channel : natural) return std_ulogic_vector
  is
  begin
    return scan_manual_c
      or std_ulogic_vector(shift_left(to_unsigned(channel, 16), 7))
      or chan_id_c;
  end function;

begin

  regs: process(clock_i, reset_n_i)
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;
    if reset_n_i = '0' then
      r.cmd_state <= ST_CMD_RESET;
      r.rsp_state <= ST_RSP_IDLE;
      r.sampled <= '0';
      r.sample <= sample_none_c;
    end if;
  end process;

  transition: process(r, cmd_i, rsp_i, enable_i, channels_i, period_i)
  begin
    rin <= r;

    rin.sampled <= '0';
    rin.sample.strobe <= '0';

    if r.timer /= 0 then
      rin.timer <= r.timer - 1;
    end if;

    case r.cmd_state is
      when ST_CMD_RESET =>
        rin.channel <= channel_count_c-1;
        rin.timer <= (others => '0');
        rin.primed <= false;
        rin.cmd_state <= ST_CMD_IDLE;

      when ST_CMD_IDLE =>
        if enable_i = '0' then
          rin.primed <= false;
        elsif r.timer = 0 and channels_i /= (channels_i'range => '0') then
          if period_i /= 0 then
            rin.timer <= period_i - 1;
          end if;
          rin.channel <= next_channel(r.channel, channels_i);
          rin.cmd_index <= 0;
          rin.cmd_state <= ST_CMD_SEND;
        end if;

      when ST_CMD_SEND =>
        if cmd_i.ready = '1' then
          if r.cmd_index = cmd_last_c then
            rin.cmd_state <= ST_CMD_WAIT;
          else
            rin.cmd_index <= r.cmd_index + 1;
          end if;
        end if;

      when ST_CMD_WAIT =>
        if r.rsp_state = ST_RSP_IDLE then
          rin.primed <= true;
          rin.cmd_state <= ST_CMD_IDLE;
        end if;
    end case;

    case r.rsp_state is
      when ST_RSP_IDLE =>
        if r.cmd_state = ST_CMD_SEND and r.cmd_index = 0 then
          rin.rsp_index <= 0;
          rin.rsp_state <= ST_RSP_GET;
        end if;

      when ST_RSP_GET =>
        if rsp_i.valid = '1' then
          if r.rsp_index /= rsp_last_c then
            rin.rsp_index <= r.rsp_index + 1;
          end if;

          if r.rsp_index = rsp_select_c and r.primed then
            rin.sampled <= '1';
          end if;

          if r.rsp_index = rsp_high_c then
            rin.word(15 downto 8) <= rsp_i.data;
          end if;

          if r.rsp_index = rsp_low_c then
            rin.word(7 downto 0) <= rsp_i.data;
          end if;

          if rsp_i.last = '1' then
            rin.rsp_state <= ST_RSP_IDLE;
            if r.rsp_index = rsp_last_c and r.primed then
              rin.sample.channel <= unsigned(r.word(15 downto 12));
              rin.sample.value <= unsigned(r.word(11 downto 0));
              rin.sample.strobe <= '1';
            end if;
          end if;
        end if;
    end case;
  end process;

  moore: process(r)
    variable req : std_ulogic_vector(15 downto 0);
  begin
    cmd_o.valid <= '0';
    cmd_o.data <= (others => '-');
    cmd_o.last <= '0';
    rsp_o.ready <= '0';

    req := request(r.channel);

    if r.cmd_state = ST_CMD_SEND then
      cmd_o.valid <= '1';
      case r.cmd_index is
        when 0 =>
          cmd_o.data <= SPI_CMD_DIVH(7 downto 4) & std_ulogic_vector(div_c(6 downto 3));
        when 1 =>
          cmd_o.data <= SPI_CMD_DIVL(7 downto 3) & std_ulogic_vector(div_c(2 downto 0));
        when 2 =>
          cmd_o.data <= SPI_CMD_SELECT(7 downto 5) & "11"
                        & std_ulogic_vector(to_unsigned(slave_no_c, 3));
        when 3 =>
          cmd_o.data <= SPI_CMD_SHIFT_IO(7 downto 6) & "000001";
        when 4 =>
          cmd_o.data <= req(15 downto 8);
        when 5 =>
          cmd_o.data <= req(7 downto 0);
        when 6 =>
          cmd_o.data <= SPI_CMD_SELECT(7 downto 5) & "11"
                        & std_ulogic_vector(to_unsigned(release_slave_no_c, 3));
        when 7 =>
          cmd_o.data <= SPI_CMD_WIDTH(7 downto 3) & "000";
        when 8 =>
          cmd_o.data <= SPI_CMD_SHIFT_OUT(7 downto 6) & "000000";
        when 9 =>
          cmd_o.data <= x"ff";
        when others =>
          cmd_o.data <= x"07";
          cmd_o.last <= '1';
      end case;
    end if;

    if r.rsp_state = ST_RSP_GET then
      rsp_o.ready <= '1';
    end if;
  end process;

  sampled_o <= r.sampled;
  sample_o <= r.sample;

end architecture;
