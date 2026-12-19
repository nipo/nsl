library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_data, nsl_ntdp;
use nsl_data.bytestream.all;
use nsl_ntdp.transport_bmc.all;

entity ntdp_bmc_tx is
  port(
    clock_i   : in std_ulogic;
    reset_n_i : in std_ulogic;

    ui_tick_i : in std_ulogic;

    byte_i  : in byte;
    valid_i : in std_ulogic;
    ready_o : out std_ulogic;

    sof_o       : out std_ulogic;
    tick_o      : out std_ulogic;
    underflow_o : out std_ulogic;

    data_o : out std_ulogic
    );
end entity;

architecture beh of ntdp_bmc_tx is

  type regs_t is
  record
    slot : natural range 0 to slot_count_c-1;
    ui : natural range 0 to slot_ui_c-1;
    -- Remaining UIs of the current slot, index 0 next.
    shreg : marker_t;
    value : std_ulogic;
    sof, tick, underflow : std_ulogic;
  end record;

  signal r, rin : regs_t;

begin

  regs : process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;

    if reset_n_i = '0' then
      r.slot <= 0;
      r.ui <= 0;
      r.value <= '0';
      r.sof <= '0';
      r.tick <= '0';
      r.underflow <= '0';
    end if;
  end process;

  transition : process(r, ui_tick_i, byte_i, valid_i) is
    variable pattern : marker_t;
  begin
    rin <= r;

    rin.sof <= '0';
    rin.tick <= '0';
    rin.underflow <= '0';

    if ui_tick_i = '1' then
      if r.ui = 0 then
        if r.slot = 0 then
          pattern := sof_marker_c;
          rin.sof <= '1';
        elsif r.slot = slot_count_c-1 then
          pattern := tick_marker_c;
          rin.tick <= '1';
        elsif valid_i = '1' then
          pattern := bmc_encode(byte_i);
          null;
        else
          pattern := bmc_encode(x"00");
          rin.underflow <= '1';
        end if;
      else
        pattern := r.shreg;
      end if;

      rin.value <= r.value xor pattern(0);
      rin.shreg <= pattern(1 to pattern'right) & '-';

      if r.ui = slot_ui_c-1 then
        rin.ui <= 0;
        if r.slot = slot_count_c-1 then
          rin.slot <= 0;
        else
          rin.slot <= r.slot + 1;
        end if;
      else
        rin.ui <= r.ui + 1;
      end if;
    end if;
  end process;

  data_o <= r.value;
  sof_o <= r.sof;
  tick_o <= r.tick;
  underflow_o <= r.underflow;
  -- Consume combinatorially at UI 0 of a data slot.
  ready_o <= ui_tick_i when r.ui = 0 and r.slot /= 0 and r.slot /= slot_count_c-1 else '0';

end architecture;
