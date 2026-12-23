library ieee;
use ieee.std_logic_1164.all;

entity decoupler_sequencer is
  generic(
    cycle_count_c : positive := 4
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;

    decouple_i : in std_ulogic;
    decoupled_o : out std_ulogic;
    region_reset_n_o : out std_ulogic
    );
end entity;

architecture beh of decoupler_sequencer is

  type state_t is (
    -- Decoupled, region in reset
    ST_RESET,
    -- Decoupled, region out of reset
    ST_RELEASE,
    ST_COUPLED
    );

  -- decoupled and region_reset_n are functions of state. They have
  -- their own registers because region may use its reset
  -- asynchronously, so it must be free of glitches.
  type regs_t is
  record
    state : state_t;
    left : integer range 0 to cycle_count_c-1;
    decoupled : std_ulogic;
    region_reset_n : std_ulogic;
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
      r.left <= cycle_count_c-1;
      r.decoupled <= '1';
      r.region_reset_n <= '0';
    end if;
  end process;

  transition: process(r, decouple_i) is
  begin
    rin <= r;

    if r.left /= 0 then
      rin.left <= r.left - 1;
    end if;

    case r.state is
      when ST_RESET =>
        if r.left = 0 and decouple_i = '0' then
          rin.state <= ST_RELEASE;
          rin.left <= cycle_count_c-1;
          rin.region_reset_n <= '1';
        end if;

      when ST_RELEASE =>
        if decouple_i = '1' then
          rin.state <= ST_RESET;
          rin.left <= cycle_count_c-1;
          rin.region_reset_n <= '0';
        elsif r.left = 0 then
          rin.state <= ST_COUPLED;
          rin.decoupled <= '0';
        end if;

      when ST_COUPLED =>
        if decouple_i = '1' then
          rin.state <= ST_RESET;
          rin.left <= cycle_count_c-1;
          rin.decoupled <= '1';
          rin.region_reset_n <= '0';
        end if;
    end case;
  end process;

  moore: process(r) is
  begin
    decoupled_o <= r.decoupled;
    region_reset_n_o <= r.region_reset_n;
  end process;

end architecture;
