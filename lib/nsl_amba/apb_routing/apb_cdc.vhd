library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_clocking;
use nsl_amba.apb.all;

-- Each side tells the other about its progress by toggling a bit. The
-- payload is registered on the sending side before its toggle, and
-- stays stable until the other side answers.
entity apb_cdc is
  generic(
    config_c : config_t
    );
  port(
    clock_i : in std_ulogic_vector(0 to 1);
    reset_n_i : in std_ulogic;

    in_i : in master_t;
    in_o : out slave_t;

    out_o : out master_t;
    out_i : in slave_t
    );
end entity;

architecture beh of apb_cdc is

  constant data_width_c : natural := 8 * 2 ** config_c.data_bus_width_l2;
  constant strb_width_c : natural := 2 ** config_c.data_bus_width_l2;
  constant command_width_c : natural := 1 + strb_width_c + config_c.address_width + data_width_c;
  constant response_width_c : natural := 1 + data_width_c;

  subtype command_t is std_ulogic_vector(command_width_c-1 downto 0);
  subtype response_t is std_ulogic_vector(response_width_c-1 downto 0);

  type in_state_t is (
    IN_RESET,
    IN_IDLE,
    IN_WAIT,
    IN_RESPOND
    );

  type in_regs_t is
  record
    state : in_state_t;
    request : std_ulogic;
  end record;

  type out_state_t is (
    OUT_RESET,
    OUT_IDLE,
    OUT_SETUP,
    OUT_ACCESS,
    OUT_DONE
    );

  type out_regs_t is
  record
    state : out_state_t;
    done : std_ulogic;
    response : response_t;
  end record;

  signal ri, riin : in_regs_t;
  signal ro, roin : out_regs_t;

  signal reset_n_s : std_ulogic_vector(0 to 1);
  signal command_in_s, command_out_s : command_t;
  signal response_in_s : response_t;
  signal request_out_s, done_in_s : std_ulogic_vector(0 downto 0);

begin

  assert config_c.has_ready
    report "APB clock domain crossing needs wait states"
    severity failure;

  resets: nsl_clocking.async.async_multi_reset
    generic map(
      domain_count_c => 2
      )
    port map(
      clock_i => clock_i,
      master_i => reset_n_i,
      slave_o => reset_n_s
      );

  -- Master side. The master holds the command until the response.

  in_regs: process(clock_i(0), reset_n_s(0)) is
  begin
    if rising_edge(clock_i(0)) then
      ri <= riin;
    end if;

    if reset_n_s(0) = '0' then
      ri.state <= IN_RESET;
      ri.request <= '0';
    end if;
  end process;

  in_transition: process(ri, in_i, done_in_s) is
  begin
    riin <= ri;

    case ri.state is
      when IN_RESET =>
        riin.state <= IN_IDLE;

      when IN_IDLE =>
        -- Not only the setup cycle: the master may have started while
        -- this side was in reset.
        if is_selected(config_c, in_i) then
          riin.request <= not ri.request;
          riin.state <= IN_WAIT;
        end if;

      when IN_WAIT =>
        if done_in_s(0) = ri.request then
          riin.state <= IN_RESPOND;
        end if;

      when IN_RESPOND =>
        riin.state <= IN_IDLE;
    end case;
  end process;

  command_map: process(in_i) is
    variable write : std_ulogic;
  begin
    write := '0';
    if is_write(config_c, in_i) then
      write := '1';
    end if;
    command_in_s <= write
                    & strb(config_c, in_i)
                    & std_ulogic_vector(address(config_c, in_i))
                    & std_ulogic_vector(value(config_c, in_i));
  end process;

  in_response: process(ri, response_in_s) is
  begin
    in_o <= read_response(config_c,
                          value => unsigned(response_in_s(data_width_c-1 downto 0)),
                          error => response_in_s(data_width_c) = '1',
                          ready => ri.state = IN_RESPOND);
  end process;

  command_cross: nsl_clocking.interdomain.interdomain_static_reg
    generic map(
      data_width_c => command_width_c
      )
    port map(
      input_clock_i => clock_i(0),
      data_i => command_in_s,
      data_o => command_out_s
      );

  request_cross: nsl_clocking.async.async_sampler
    generic map(
      data_width_c => 1
      )
    port map(
      clock_i => clock_i(1),
      data_i(0) => ri.request,
      data_o => request_out_s
      );

  -- Slave side.

  out_regs: process(clock_i(1), reset_n_s(1)) is
  begin
    if rising_edge(clock_i(1)) then
      ro <= roin;
    end if;

    if reset_n_s(1) = '0' then
      ro.state <= OUT_RESET;
      ro.done <= '0';
    end if;
  end process;

  out_transition: process(ro, request_out_s, out_i) is
  begin
    roin <= ro;

    case ro.state is
      when OUT_RESET =>
        roin.state <= OUT_IDLE;

      when OUT_IDLE =>
        if request_out_s(0) /= ro.done then
          roin.state <= OUT_SETUP;
        end if;

      when OUT_SETUP =>
        roin.state <= OUT_ACCESS;

      when OUT_ACCESS =>
        if is_ready(config_c, out_i) then
          roin.response(data_width_c-1 downto 0)
            <= std_ulogic_vector(value(config_c, out_i));
          roin.response(data_width_c) <= '0';
          if is_error(config_c, out_i) then
            roin.response(data_width_c) <= '1';
          end if;
          roin.state <= OUT_DONE;
        end if;

      when OUT_DONE =>
        -- The response enters the crossing register on this cycle.
        roin.done <= not ro.done;
        roin.state <= OUT_IDLE;
    end case;
  end process;

  out_command: process(ro, command_out_s) is
    variable phase : phase_t;
    alias data : std_ulogic_vector(data_width_c-1 downto 0)
      is command_out_s(data_width_c-1 downto 0);
    alias addr : std_ulogic_vector(config_c.address_width-1 downto 0)
      is command_out_s(data_width_c+config_c.address_width-1 downto data_width_c);
    alias mask : std_ulogic_vector(strb_width_c-1 downto 0)
      is command_out_s(data_width_c+config_c.address_width+strb_width_c-1
                       downto data_width_c+config_c.address_width);
  begin
    out_o <= transfer_idle(config_c);

    phase := PHASE_ACCESS;
    if ro.state = OUT_SETUP then
      phase := PHASE_SETUP;
    end if;

    if ro.state = OUT_SETUP or ro.state = OUT_ACCESS then
      if command_out_s(command_width_c-1) = '1' then
        out_o <= write_transfer(config_c,
                                addr => unsigned(addr),
                                value => unsigned(data),
                                strb => mask,
                                phase => phase);
      else
        out_o <= read_transfer(config_c,
                               addr => unsigned(addr),
                               phase => phase);
      end if;
    end if;
  end process;

  response_cross: nsl_clocking.interdomain.interdomain_static_reg
    generic map(
      data_width_c => response_width_c
      )
    port map(
      input_clock_i => clock_i(1),
      data_i => ro.response,
      data_o => response_in_s
      );

  done_cross: nsl_clocking.async.async_sampler
    generic map(
      data_width_c => 1
      )
    port map(
      clock_i => clock_i(0),
      data_i(0) => ro.done,
      data_o => done_in_s
      );

end architecture;
