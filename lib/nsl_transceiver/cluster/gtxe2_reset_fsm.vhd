library ieee;
use ieee.std_logic_1164.all;

-- Reset sequencer for one direction of a GTXE2 channel, after UG476,
-- "Reset and initialization", sequential mode.
--
-- Holds the channel reset (GTTXRESET or GTRXRESET) while the PLL is
-- not locked or a reset is requested, releases it, gives the user
-- clock, which comes out of the channel, settle_delay_c cycles to run
-- before telling the channel it is stable (TXUSERRDY or RXUSERRDY),
-- then waits for the channel to report its reset done. The sequence
-- starts over when the channel does not within timeout_delay_c
-- cycles, when the PLL loses its lock, or on request.
--
-- All inputs must already be synchronous to clock_i.
entity gtxe2_reset_fsm is
  generic(
    settle_delay_c : natural;
    timeout_delay_c : natural
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;

    request_i : in std_ulogic;
    pll_locked_i : in std_ulogic;
    reset_done_i : in std_ulogic;

    gt_reset_o : out std_ulogic;
    user_ready_o : out std_ulogic;
    done_o : out std_ulogic
    );
end entity;

architecture beh of gtxe2_reset_fsm is

  type state_t is (
    ST_RESET,
    ST_SETTLE,
    ST_WAIT_DONE,
    ST_DONE
    );

  type regs_t is
  record
    state : state_t;
    timer : natural range 0 to timeout_delay_c;
  end record;

  signal r, rin : regs_t;

begin

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;

    if reset_n_i = '0' then
      r.state <= ST_RESET;
      r.timer <= 0;
    end if;
  end process;

  transition: process(r, request_i, pll_locked_i, reset_done_i) is
  begin
    rin <= r;

    case r.state is
      when ST_RESET =>
        rin.timer <= 0;
        if pll_locked_i = '1' and request_i = '0' then
          rin.state <= ST_SETTLE;
        end if;

      when ST_SETTLE =>
        rin.timer <= r.timer + 1;
        if r.timer = settle_delay_c then
          rin.timer <= 0;
          rin.state <= ST_WAIT_DONE;
        end if;

      when ST_WAIT_DONE =>
        if reset_done_i = '1' then
          rin.state <= ST_DONE;
        elsif r.timer = timeout_delay_c then
          rin.state <= ST_RESET;
        else
          rin.timer <= r.timer + 1;
        end if;

      when ST_DONE =>
        null;
    end case;

    if r.state /= ST_RESET
      and (request_i = '1' or pll_locked_i = '0') then
      rin.state <= ST_RESET;
    end if;
  end process;

  moore: process(r) is
  begin
    gt_reset_o <= '0';
    user_ready_o <= '0';
    done_o <= '0';

    case r.state is
      when ST_RESET =>
        gt_reset_o <= '1';
      when ST_SETTLE =>
        null;
      when ST_WAIT_DONE =>
        user_ready_o <= '1';
      when ST_DONE =>
        user_ready_o <= '1';
        done_o <= '1';
    end case;
  end process;

end architecture;
