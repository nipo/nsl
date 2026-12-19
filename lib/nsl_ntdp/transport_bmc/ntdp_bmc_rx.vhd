library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

library nsl_data, nsl_ntdp, nsl_clocking;
use nsl_data.bytestream.all;
use nsl_ntdp.ntdp.all;
use nsl_ntdp.transport_bmc.all;

entity ntdp_bmc_rx is
  generic(
    clock_i_hz_c : natural;
    bit_rate_c   : natural
    );
  port(
    clock_i   : in std_ulogic;
    reset_n_i : in std_ulogic;

    data_i : in std_ulogic;

    synced_o : out std_ulogic;

    byte_o  : out byte;
    first_o : out std_ulogic;
    valid_o : out std_ulogic;
    error_o : out std_ulogic;

    tick_o : out std_ulogic
    );
end entity;

architecture beh of ntdp_bmc_rx is

  constant ui_cycles_c : natural
    := integer(ceil(real(clock_i_hz_c) / real(2 * bit_rate_c)));

  -- UI sampling runs at the nominal rate, in 1/256 clock cycles,
  -- realigned on every line edge. The longest legal interval between
  -- two edges is 3 UI (in markers), so rate tolerance is not a
  -- concern, and edge timing jitter only moves the sampling point.
  constant phase_one_c : natural := 256;
  constant ui_phase_c : natural
    := integer(round(real(clock_i_hz_c) * real(phase_one_c) / real(2 * bit_rate_c)));

  -- Tick strobe is emitted this many cycles after the line edge
  -- starting the last UI of the TICK preamble (that UI always has a
  -- transition). Must be above the edge to sample delay (~ UI / 2).
  constant tick_delay_c : natural := ui_cycles_c;
  -- Line is deemed lost beyond this many cycles without an edge.
  constant since_edge_max_c : natural := 4 * ui_cycles_c;

  type state_t is (
    ST_HUNT,
    ST_PAD,
    ST_DATA,
    -- Frame complete, TICK expected.
    ST_TAIL
    );

  type regs_t is
  record
    last : std_ulogic;
    history : preamble_t;

    prev_raw : std_ulogic;
    since_edge : natural range 0 to since_edge_max_c;
    -- Time to the next UI sample.
    phase : natural range 0 to ui_phase_c;
    tick_pending : boolean;
    tick_left : natural range 0 to tick_delay_c;

    -- UI since last accepted tick, for the flywheel.
    flywheel : boolean;
    ui_count : natural range 0 to frame_ui_c;

    state : state_t;
    is_sof : boolean;
    -- UI counter within marker pad or TICK preamble (counts down),
    -- or data cell parity.
    pad_left : natural range 0 to 7;
    cell_half : boolean;
    bit_index : natural range 0 to 7;
    byte_index : natural range 0 to frame_size_c-1;
    shreg : byte;

    valid, first, error, tick : std_ulogic;
  end record;

  signal r, rin : regs_t;

  signal s_data_v : std_ulogic_vector(0 downto 0);
  signal s_data : std_ulogic;
  signal s_edge, s_ui_valid, s_sample : std_ulogic;

begin

  assert ui_cycles_c >= 6
    report "ntdp_bmc_rx: clock_i_hz_c must be at least 12 * bit_rate_c"
    severity failure;

  sampler : nsl_clocking.async.async_sampler
    generic map(
      cycle_count_c => 2,
      data_width_c => 1
      )
    port map(
      clock_i => clock_i,
      data_i(0) => data_i,
      data_o => s_data_v
      );
  s_data <= s_data_v(0);

  s_edge <= r.prev_raw xor s_data;
  s_sample <= '1' when r.phase < phase_one_c else '0';
  s_ui_valid <= '1' when r.since_edge /= since_edge_max_c else '0';

  regs : process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;

    if reset_n_i = '0' then
      r.state <= ST_HUNT;
      r.last <= '0';
      r.history <= (others => '0');
      r.valid <= '0';
      r.first <= '0';
      r.error <= '0';
      r.tick <= '0';
      r.tick_pending <= false;
      r.flywheel <= false;
      r.since_edge <= since_edge_max_c;
      r.phase <= ui_phase_c;
    end if;
  end process;

  transition : process(r, s_data, s_edge, s_sample, s_ui_valid) is
    variable t : std_ulogic;
    variable history : preamble_t;
  begin
    t := '-';
    history := (others => '-');
    rin <= r;

    rin.valid <= '0';
    rin.first <= '0';
    rin.error <= '0';
    rin.tick <= '0';

    rin.prev_raw <= s_data;
    if s_edge = '1' then
      rin.since_edge <= 0;
    elsif r.since_edge /= since_edge_max_c then
      rin.since_edge <= r.since_edge + 1;
    end if;

    -- Sample each UI half a UI after its starting edge, or one UI
    -- after the previous sample.
    if s_edge = '1' then
      rin.phase <= ui_phase_c / 2 - phase_one_c;
    elsif r.phase < phase_one_c then
      rin.phase <= r.phase + ui_phase_c - phase_one_c;
    else
      rin.phase <= r.phase - phase_one_c;
    end if;

    if r.tick_pending then
      if r.tick_left = 0 then
        rin.tick <= '1';
        rin.tick_pending <= false;
      else
        rin.tick_left <= r.tick_left - 1;
      end if;
    end if;

    if s_ui_valid = '0' then
      rin.state <= ST_HUNT;
      rin.history <= (others => '0');
      rin.flywheel <= false;
    elsif s_sample = '1' then
      -- Transition at the start of this UI.
      t := r.last xor s_data;
      rin.last <= s_data;

      history := r.history(1 to 7) & t;
      rin.history <= history;

      if r.ui_count /= frame_ui_c then
        rin.ui_count <= r.ui_count + 1;
      else
        rin.flywheel <= false;
      end if;

      if history = sof_preamble_c or history = tick_preamble_c then
        if r.state = ST_DATA then
          -- Marker in the middle of a frame.
          rin.error <= '1';
        end if;
        rin.state <= ST_PAD;
        rin.pad_left <= 7;
        rin.is_sof <= history = sof_preamble_c;

        -- Only accept a TICK where one is expected: in the slot right
        -- after a frame, or one transport frame after the previous
        -- tick. This rejects false matches during acquisition, and
        -- never lets a tick pair with an older frame.
        if history = tick_preamble_c
          and ((r.state = ST_TAIL and r.pad_left = 0)
               or (r.flywheel and r.ui_count = frame_ui_c - 1)) then
          rin.flywheel <= true;
          rin.ui_count <= 0;
          rin.tick_pending <= true;
          if r.since_edge < tick_delay_c then
            rin.tick_left <= tick_delay_c - r.since_edge;
          else
            rin.tick_left <= 0;
          end if;
        end if;
      else
        case r.state is
          when ST_HUNT =>
            null;

          when ST_TAIL =>
            -- The TICK preamble ends 8 UI after the frame.
            if r.pad_left /= 0 then
              rin.pad_left <= r.pad_left - 1;
            else
              rin.state <= ST_HUNT;
            end if;

          when ST_PAD =>
            -- Pad is 4 '0' bit cells: "10101010". pad_left 7 is the
            -- first pad UI (a cell start).
            if (r.pad_left mod 2 = 1 and t = '0')
              or (r.pad_left mod 2 = 0 and t = '1') then
              rin.state <= ST_HUNT;
            elsif r.pad_left /= 0 then
              rin.pad_left <= r.pad_left - 1;
            elsif r.is_sof then
              rin.state <= ST_DATA;
              rin.cell_half <= false;
              rin.bit_index <= 0;
              rin.byte_index <= 0;
            else
              rin.state <= ST_HUNT;
            end if;

          when ST_DATA =>
            if not r.cell_half then
              -- Every bit cell starts with a transition.
              rin.cell_half <= true;
              if t = '0' then
                rin.error <= '1';
                rin.state <= ST_HUNT;
              end if;
            else
              rin.cell_half <= false;
              rin.shreg <= t & r.shreg(7 downto 1);
              if r.bit_index /= 7 then
                rin.bit_index <= r.bit_index + 1;
              else
                rin.bit_index <= 0;
                rin.valid <= '1';
                if r.byte_index = 0 then
                  rin.first <= '1';
                end if;
                if r.byte_index = frame_size_c-1 then
                  rin.state <= ST_TAIL;
                  rin.pad_left <= 7;
                else
                  rin.byte_index <= r.byte_index + 1;
                end if;
              end if;
            end if;
        end case;
      end if;
    end if;
  end process;

  synced_o <= s_ui_valid;
  byte_o <= r.shreg;
  first_o <= r.first;
  valid_o <= r.valid;
  error_o <= r.error;
  tick_o <= r.tick;

end architecture;
