library ieee;
use ieee.std_logic_1164.all;

-- Reset sequencer for a PLL of a GTHE4 quad, after UG576, "PLL power
-- down", "CPLL reset" and "QPLL0/1 reset". pll_reset_o goes to
-- QPLL0RESET for the quad PLL, to CPLLPD for a channel PLL, the only
-- reset UG576 recommends for that one.
--
-- The reference clock buffer, IBUFDS_GTE4, only gives its clock
-- 250 us after the transceiver power is good, and a PLL released
-- without a reference may stay unlocked once it comes: hold_delay_c
-- has to cover that time, and everything else a PLL reset asks for
-- (2 us for CPLLPD) with it.
--
-- The PLL starts over when it does not lock within timeout_delay_c
-- cycles, when it loses its lock, when the power fails, or on
-- request, so a reference clock that shows up late or stops for a
-- while needs no action from outside.
--
-- All inputs must already be synchronous to clock_i.
entity gthe4_pll_reset_fsm is
  generic(
    -- Power good to release of the PLL, in clock_i cycles
    hold_delay_c : natural;
    -- Release of the PLL to its lock, in clock_i cycles
    timeout_delay_c : natural
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;

    request_i : in std_ulogic := '0';
    power_good_i : in std_ulogic;
    locked_i : in std_ulogic;

    pll_reset_o : out std_ulogic;
    done_o : out std_ulogic
    );
end entity;

architecture beh of gthe4_pll_reset_fsm is

  type state_t is (
    ST_RESET,
    ST_HOLD,
    ST_WAIT_LOCK,
    ST_DONE
    );

  type regs_t is
  record
    state : state_t;
    hold : natural range 0 to hold_delay_c;
    timeout : natural range 0 to timeout_delay_c;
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
    end if;
  end process;

  transition: process(r, request_i, power_good_i, locked_i) is
  begin
    rin <= r;

    case r.state is
      when ST_RESET =>
        rin.hold <= hold_delay_c;
        rin.state <= ST_HOLD;

      when ST_HOLD =>
        rin.timeout <= timeout_delay_c;
        if r.hold = 0 then
          rin.state <= ST_WAIT_LOCK;
        else
          rin.hold <= r.hold - 1;
        end if;

      when ST_WAIT_LOCK =>
        if locked_i = '1' then
          rin.state <= ST_DONE;
        elsif r.timeout = 0 then
          rin.state <= ST_RESET;
        else
          rin.timeout <= r.timeout - 1;
        end if;

      when ST_DONE =>
        if locked_i = '0' then
          rin.state <= ST_RESET;
        end if;
    end case;

    if request_i = '1' or power_good_i = '0' then
      rin.state <= ST_RESET;
    end if;
  end process;

  moore: process(r) is
  begin
    pll_reset_o <= '0';
    done_o <= '0';

    case r.state is
      when ST_RESET | ST_HOLD =>
        pll_reset_o <= '1';
      when ST_WAIT_LOCK =>
        null;
      when ST_DONE =>
        done_o <= '1';
    end case;
  end process;

end architecture;
