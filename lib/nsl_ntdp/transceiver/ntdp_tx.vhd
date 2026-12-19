library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

library nsl_data, nsl_ntdp, nsl_time;
use nsl_data.bytestream.all;
use nsl_ntdp.ntdp.all;
use nsl_ntdp.framer.all;
use nsl_ntdp.transport_bmc.all;
use nsl_time.timestamp.all;

entity ntdp_tx is
  generic(
    clock_i_hz_c : natural;
    bit_rate_c   : natural
    );
  port(
    clock_i   : in std_ulogic;
    reset_n_i : in std_ulogic;

    timestamp_i  : in timestamp_t;
    time_valid_i : in std_ulogic := '1';

    sideband_i        : in frame_sideband_t := (others => (others => '0'));
    sideband_length_i : in frame_sideband_length_t := 0;
    sideband_ready_o  : out std_ulogic;

    tick_o : out std_ulogic;
    data_o : out std_ulogic
    );
end entity;

architecture beh of ntdp_tx is

  constant ui_cycles_c : positive := clock_i_hz_c / (2 * bit_rate_c);

  -- SOF edge to tick edge, in ns.
  constant offset_ns_c : natural := integer(round(
    real(sof_to_tick_ui_c) * real(ui_cycles_c) * 1.0e9 / real(clock_i_hz_c)));

  type regs_t is
  record
    ui_counter : natural range 0 to ui_cycles_c-1;
    ui_tick : std_ulogic;

    -- Stage 0: sampled at SOF.
    stage0 : boolean;
    second : timestamp_second_t;
    ns_sum : unsigned(31 downto 0);
    -- Stage 1: frame ready for the framer.
    frame_valid : std_ulogic;
    frame : frame_t;
    sequence : frame_sequence_t;
    sideband_ready : std_ulogic;
  end record;

  signal r, rin : regs_t;

  signal s_framer_ready, s_byte_valid, s_byte_ready : std_ulogic;
  signal s_byte : byte;
  signal s_sof : std_ulogic;

begin

  assert clock_i_hz_c mod (2 * bit_rate_c) = 0
    report "ntdp_tx: clock_i_hz_c must be a multiple of 2 * bit_rate_c"
    severity failure;

  assert offset_ns_c < 1_000_000_000
    report "ntdp_tx: bit rate too low"
    severity failure;

  regs : process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;

    if reset_n_i = '0' then
      r.ui_counter <= 0;
      r.ui_tick <= '0';
      r.stage0 <= false;
      r.frame_valid <= '0';
      r.sequence <= (others => '0');
      r.sideband_ready <= '0';
    end if;
  end process;

  transition : process(r, s_sof, s_framer_ready, timestamp_i, time_valid_i,
                       sideband_i, sideband_length_i) is
  begin
    rin <= r;

    if r.ui_counter = 0 then
      rin.ui_counter <= ui_cycles_c - 1;
      rin.ui_tick <= '1';
    else
      rin.ui_counter <= r.ui_counter - 1;
      rin.ui_tick <= '0';
    end if;

    rin.stage0 <= false;
    rin.sideband_ready <= '0';

    if s_sof = '1' then
      rin.stage0 <= true;
      rin.sideband_ready <= '1';
      rin.second <= timestamp_i.second;
      rin.ns_sum <= resize(timestamp_i.nanosecond, 32) + offset_ns_c;
      rin.frame.time_valid <= time_valid_i;
      rin.frame.sequence <= r.sequence;
      rin.frame.sideband_length <= sideband_length_i;
      rin.frame.sideband <= sideband_i;
      rin.sequence <= r.sequence + 1;
    end if;

    if r.stage0 then
      if r.ns_sum >= 1_000_000_000 then
        rin.frame.nanosecond <= resize(r.ns_sum - 1_000_000_000, timestamp_nanosecond_t'length);
        rin.frame.second <= resize(r.second + 1, frame_second_t'length);
      else
        rin.frame.nanosecond <= resize(r.ns_sum, timestamp_nanosecond_t'length);
        rin.frame.second <= resize(r.second, frame_second_t'length);
      end if;
      rin.frame_valid <= '1';
    elsif s_framer_ready = '1' then
      rin.frame_valid <= '0';
    end if;
  end process;

  sideband_ready_o <= r.sideband_ready;

  framer : nsl_ntdp.framer.ntdp_framer
    port map(
      clock_i   => clock_i,
      reset_n_i => reset_n_i,
      frame_i   => r.frame,
      valid_i   => r.frame_valid,
      ready_o   => s_framer_ready,
      byte_o    => s_byte,
      last_o    => open,
      valid_o   => s_byte_valid,
      ready_i   => s_byte_ready
      );

  line : nsl_ntdp.transport_bmc.ntdp_bmc_tx
    port map(
      clock_i     => clock_i,
      reset_n_i   => reset_n_i,
      ui_tick_i   => r.ui_tick,
      byte_i      => s_byte,
      valid_i     => s_byte_valid,
      ready_o     => s_byte_ready,
      sof_o       => s_sof,
      tick_o      => tick_o,
      underflow_o => open,
      data_o      => data_o
      );

end architecture;
