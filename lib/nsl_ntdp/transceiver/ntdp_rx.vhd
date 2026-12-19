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

entity ntdp_rx is
  generic(
    clock_i_hz_c : natural;
    bit_rate_c   : natural
    );
  port(
    clock_i   : in std_ulogic;
    reset_n_i : in std_ulogic;

    data_i : in std_ulogic;

    tick_o        : out std_ulogic;
    frame_valid_o : out std_ulogic;
    frame_o       : out frame_t;
    timestamp_o   : out timestamp_t;
    synced_o      : out std_ulogic;

    frame_error_o : out std_ulogic
    );
end entity;

architecture beh of ntdp_rx is

  -- Without a tick for two transport frames, the link is lost.
  constant timeout_cycles_c : natural := 2 * frame_ui_c
    * integer(ceil(real(clock_i_hz_c) / real(2 * bit_rate_c)));

  type regs_t is
  record
    armed : boolean;
    armed_frame : frame_t;

    tick : std_ulogic;
    frame_valid : std_ulogic;
    frame : frame_t;
    synced : std_ulogic;
    abs_change : std_ulogic;
    frame_error : std_ulogic;
    silence : natural range 0 to timeout_cycles_c;
  end record;

  signal r, rin : regs_t;

  signal s_byte : byte;
  signal s_first, s_byte_valid, s_line_error, s_tick : std_ulogic;
  signal s_frame : frame_t;
  signal s_frame_valid, s_frame_error : std_ulogic;

begin

  line : nsl_ntdp.transport_bmc.ntdp_bmc_rx
    generic map(
      clock_i_hz_c => clock_i_hz_c,
      bit_rate_c   => bit_rate_c
      )
    port map(
      clock_i   => clock_i,
      reset_n_i => reset_n_i,
      data_i    => data_i,
      synced_o  => open,
      byte_o    => s_byte,
      first_o   => s_first,
      valid_o   => s_byte_valid,
      error_o   => s_line_error,
      tick_o    => s_tick
      );

  unframer : nsl_ntdp.framer.ntdp_unframer
    port map(
      clock_i   => clock_i,
      reset_n_i => reset_n_i,
      byte_i    => s_byte,
      first_i   => s_first,
      valid_i   => s_byte_valid,
      frame_o   => s_frame,
      valid_o   => s_frame_valid,
      error_o   => s_frame_error
      );

  regs : process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;

    if reset_n_i = '0' then
      r.armed <= false;
      r.tick <= '0';
      r.frame_valid <= '0';
      r.frame <= frame_zero_c;
      r.synced <= '0';
      r.abs_change <= '1';
      r.frame_error <= '0';
      r.silence <= 0;
    end if;
  end process;

  transition : process(r, s_first, s_byte_valid, s_frame, s_frame_valid,
                       s_frame_error, s_line_error, s_tick) is
  begin
    rin <= r;

    rin.tick <= '0';
    rin.frame_error <= s_frame_error or s_line_error;

    -- A new frame starts: whatever was armed is stale.
    if s_byte_valid = '1' and s_first = '1' then
      rin.armed <= false;
    end if;

    if s_frame_valid = '1' then
      rin.armed <= true;
      rin.armed_frame <= s_frame;
    end if;

    if r.silence /= timeout_cycles_c then
      rin.silence <= r.silence + 1;
    else
      rin.synced <= '0';
    end if;

    if s_tick = '1' then
      rin.silence <= 0;
      rin.armed <= false;
      rin.tick <= '1';
      rin.abs_change <= not r.synced;
      if r.armed then
        rin.frame_valid <= '1';
        rin.frame <= r.armed_frame;
        rin.synced <= r.armed_frame.time_valid;
      else
        rin.frame_valid <= '0';
        rin.synced <= '0';
      end if;
    end if;
  end process;

  tick_o <= r.tick;
  frame_valid_o <= r.frame_valid;
  frame_o <= r.frame;
  synced_o <= r.synced;
  frame_error_o <= r.frame_error;

  timestamp_o.second <= r.frame.second(timestamp_second_t'length-1 downto 0);
  timestamp_o.nanosecond <= r.frame.nanosecond;
  timestamp_o.abs_change <= r.abs_change;

end architecture;
