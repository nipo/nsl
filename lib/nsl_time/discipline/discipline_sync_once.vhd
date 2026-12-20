library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_clocking, work;
use work.timestamp.all;

entity discipline_sync_once is
  generic(
    settle_count_c : natural := 2;
    tolerance_ns_c : natural := 100
    );
  port(
    reset_n_i : in std_ulogic;

    clock_i : in std_ulogic;

    restart_i : in std_ulogic := '0';
    ready_i : in std_ulogic := '1';

    offset_i : in timestamp_nanosecond_offset_t;
    offset_valid_i : in std_ulogic;

    step_i : in timestamp_t;
    step_sync_i : in timestamp_t;
    step_valid_i : in std_ulogic;

    step_o : out timestamp_t;
    step_sync_o : out timestamp_t;
    step_valid_o : out std_ulogic;

    synced_o : out std_ulogic;
    incoherent_o : out std_ulogic;
    offset_o : out timestamp_nanosecond_offset_t;

    rtc_clock_i : in std_ulogic;
    adj_o : out timestamp_nanosecond_offset_t;
    adj_set_o : out std_ulogic
    );
end entity;

architecture beh of discipline_sync_once is

  constant offset_width_c : natural := timestamp_nanosecond_offset_t'length;
  constant tolerance_c : timestamp_nanosecond_offset_t
    := to_signed(tolerance_ns_c, offset_width_c);

  type state_t is (
    ST_RESET,
    -- Steps go through, qualified offsets are counted
    ST_SETTLE,
    -- The correction is handed to the crossing
    ST_CORRECT,
    -- Offsets are only compared to the tolerance
    ST_SYNCED
    );

  type regs_t is
  record
    state : state_t;
    settled : integer range 0 to settle_count_c;
    correction : timestamp_nanosecond_offset_t;
    step : timestamp_t;
    step_sync : timestamp_t;
    step_valid : boolean;
    incoherent : boolean;
    offset : timestamp_nanosecond_offset_t;
  end record;

  signal r, rin : regs_t;

  signal adj_data_s, adj_crossed_s : std_ulogic_vector(offset_width_c-1 downto 0);
  signal adj_valid_s, adj_ready_s, adj_crossed_valid_s : std_ulogic;

begin

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;

    if reset_n_i = '0' then
      r.state <= ST_RESET;
      r.step_valid <= false;
      r.incoherent <= false;
      r.offset <= (others => '0');
    end if;
  end process;

  transition: process(r, restart_i, ready_i, offset_i, offset_valid_i,
                      step_i, step_sync_i, step_valid_i, adj_ready_s) is
  begin
    rin <= r;

    rin.step_valid <= false;

    case r.state is
      when ST_RESET =>
        rin.settled <= 0;
        rin.state <= ST_SETTLE;

      when ST_SETTLE =>
        if step_valid_i = '1' then
          -- Measurements taken around a step mix both sides of it:
          -- settling starts over.
          rin.step <= step_i;
          rin.step_sync <= step_sync_i;
          rin.step_valid <= true;
          rin.settled <= 0;
        elsif offset_valid_i = '1' and ready_i = '1' then
          if r.settled /= settle_count_c then
            rin.settled <= r.settled + 1;
          else
            rin.correction <= -offset_i;
            rin.state <= ST_CORRECT;
          end if;
        end if;

      when ST_CORRECT =>
        if adj_ready_s = '1' then
          rin.state <= ST_SYNCED;
        end if;

      when ST_SYNCED =>
        if step_valid_i = '1' then
          rin.incoherent <= true;
        elsif offset_valid_i = '1' and ready_i = '1' then
          rin.offset <= offset_i;
          if offset_i > tolerance_c or offset_i < -tolerance_c then
            rin.incoherent <= true;
          end if;
        end if;
    end case;

    if restart_i = '1' then
      rin.incoherent <= false;
      rin.offset <= (others => '0');
      rin.state <= ST_RESET;
    end if;
  end process;

  moore: process(r) is
  begin
    step_o <= r.step;
    step_sync_o <= r.step_sync;
    if r.step_valid then
      step_valid_o <= '1';
    else
      step_valid_o <= '0';
    end if;

    if r.state = ST_SYNCED then
      synced_o <= '1';
    else
      synced_o <= '0';
    end if;

    if r.incoherent then
      incoherent_o <= '1';
    else
      incoherent_o <= '0';
    end if;

    offset_o <= r.offset;

    adj_data_s <= std_ulogic_vector(r.correction);
    if r.state = ST_CORRECT then
      adj_valid_s <= '1';
    else
      adj_valid_s <= '0';
    end if;
  end process;

  -- The slice is empty when the correction is offered: there is only
  -- one per synchronization, and the clock side takes it at once.
  crossing: nsl_clocking.interdomain.interdomain_fifo_slice
    generic map(
      data_width_c => offset_width_c
      )
    port map(
      reset_n_i => reset_n_i,
      clock_i(0) => clock_i,
      clock_i(1) => rtc_clock_i,

      in_data_i => adj_data_s,
      in_valid_i => adj_valid_s,
      in_ready_o => adj_ready_s,

      out_data_o => adj_crossed_s,
      out_ready_i => '1',
      out_valid_o => adj_crossed_valid_s
      );

  adj_o <= signed(adj_crossed_s);
  adj_set_o <= adj_crossed_valid_s;

end architecture;
