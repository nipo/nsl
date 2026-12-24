library ieee;
use ieee.std_logic_1164.all;

entity decoupler_sequencer is
  generic(
    cycle_count_c : positive := 4;
    in_count_c : natural := 0;
    out_count_c : natural := 0;
    ack_count_c : natural := 0
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;

    decouple_i : in std_ulogic;
    decoupled_o : out std_ulogic;
    region_reset_n_o : out std_ulogic;

    shutdown_o : out std_ulogic;
    ack_i : in std_ulogic_vector(ack_count_c-1 downto 0) := (others => '1');

    decouple_in_o : out std_ulogic;
    closed_in_i : in std_ulogic_vector(in_count_c-1 downto 0) := (others => '1');

    decouple_out_o : out std_ulogic;
    closed_out_i : in std_ulogic_vector(out_count_c-1 downto 0) := (others => '1')
    );
end entity;

architecture beh of decoupler_sequencer is

  type state_t is (
    -- Coupled, region running
    ST_COUPLED,
    -- Region asked to finish its work, interfaces open
    ST_SHUTDOWN,
    -- Interfaces into the region closing at their boundaries
    ST_CLOSE_IN,
    -- Interfaces out of the region closing at their boundaries, once
    -- the region could finish what came in
    ST_CLOSE_OUT,
    -- Decoupled, region in reset
    ST_RESET,
    -- Decoupled, region out of reset
    ST_RELEASE,
    -- Decouplers opening: decoupled_o falls once they are open
    ST_OPEN
    );

  -- Every output has its own register: region may use its reset
  -- asynchronously, so it must be free of glitches.
  type regs_t is
  record
    state : state_t;
    left : integer range 0 to cycle_count_c-1;
    decoupled : std_ulogic;
    region_reset_n : std_ulogic;
    shutdown : std_ulogic;
    decouple_in : std_ulogic;
    decouple_out : std_ulogic;
  end record;

  signal r, rin : regs_t;

  function all_set(v : std_ulogic_vector) return boolean
  is
  begin
    for i in v'range loop
      if v(i) /= '1' then
        return false;
      end if;
    end loop;
    return true;
  end function;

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
      r.shutdown <= '1';
      r.decouple_in <= '1';
      r.decouple_out <= '1';
    end if;
  end process;

  transition: process(r, decouple_i, ack_i, closed_in_i, closed_out_i) is
    procedure isolate is
    begin
      rin.state <= ST_RESET;
      rin.left <= cycle_count_c-1;
      rin.decoupled <= '1';
      rin.region_reset_n <= '0';
      rin.shutdown <= '1';
      rin.decouple_in <= '1';
      rin.decouple_out <= '1';
    end procedure;

    -- Request withdrawn before the region was decoupled: the region was
    -- not reset, interfaces open again
    procedure cancel is
    begin
      rin.state <= ST_COUPLED;
      rin.shutdown <= '0';
      rin.decouple_in <= '0';
      rin.decouple_out <= '0';
    end procedure;
  begin
    rin <= r;

    if r.left /= 0 then
      rin.left <= r.left - 1;
    end if;

    case r.state is
      when ST_COUPLED =>
        if decouple_i = '1' then
          rin.shutdown <= '1';
          if ack_count_c /= 0 then
            rin.state <= ST_SHUTDOWN;
          else
            rin.state <= ST_CLOSE_IN;
            rin.decouple_in <= '1';
          end if;
        end if;

      when ST_SHUTDOWN =>
        if decouple_i = '0' then
          cancel;
        elsif all_set(ack_i) then
          rin.state <= ST_CLOSE_IN;
          rin.decouple_in <= '1';
        end if;

      when ST_CLOSE_IN =>
        if decouple_i = '0' then
          cancel;
        elsif all_set(closed_in_i) then
          rin.state <= ST_CLOSE_OUT;
          rin.decouple_out <= '1';
        end if;

      when ST_CLOSE_OUT =>
        if decouple_i = '0' then
          cancel;
        elsif all_set(closed_out_i) then
          isolate;
        end if;

      when ST_RESET =>
        if r.left = 0 and decouple_i = '0' then
          rin.state <= ST_RELEASE;
          rin.left <= cycle_count_c-1;
          rin.region_reset_n <= '1';
        end if;

      when ST_RELEASE =>
        if decouple_i = '1' then
          isolate;
        elsif r.left = 0 then
          rin.state <= ST_OPEN;
          rin.shutdown <= '0';
          rin.decouple_in <= '0';
          rin.decouple_out <= '0';
        end if;

      when ST_OPEN =>
        -- Decouplers saw their request fall on this edge: open now
        rin.state <= ST_COUPLED;
        rin.decoupled <= '0';
    end case;
  end process;

  moore: process(r) is
  begin
    decoupled_o <= r.decoupled;
    region_reset_n_o <= r.region_reset_n;
    shutdown_o <= r.shutdown;
    decouple_in_o <= r.decouple_in;
    decouple_out_o <= r.decouple_out;
  end process;

end architecture;
