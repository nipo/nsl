library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_math, nsl_ntdp, nsl_time;
use nsl_math.fixed.all;
use nsl_time.timestamp.all;

-- NTDP demo sender: a free-running time base, distributed by NTDP.
--
-- The time base starts at second 0 on reset and advances by the
-- nominal clock_i period every cycle.
entity ntdp_demo_sender is
  generic(
    clock_i_hz_c : natural;
    bit_rate_c   : natural
    );
  port(
    clock_i   : in std_ulogic;
    reset_n_i : in std_ulogic;

    -- Time to start from at reset, for simulation.
    initial_i : in timestamp_t := timestamp_zero_c;

    timestamp_o : out timestamp_t;
    -- Pulses once per second boundary of timestamp_o.
    pps_o       : out std_ulogic;
    -- Pulses when the tick edge is on ntdp_o.
    tick_o      : out std_ulogic;
    ntdp_o      : out std_ulogic
    );
end entity;

architecture beh of ntdp_demo_sender is

  constant inc_c : ufixed(4 downto -26)
    := to_ufixed(1.0e9 / real(clock_i_hz_c), 4, -26);

  signal s_time : timestamp_t;
  signal s_set : std_ulogic;

begin

  -- Load initial_i once out of reset.
  init : process(clock_i, reset_n_i) is
    variable done : boolean;
  begin
    if rising_edge(clock_i) then
      s_set <= '0';
      if not done then
        s_set <= '1';
        done := true;
      end if;
    end if;
    if reset_n_i = '0' then
      done := false;
      s_set <= '0';
    end if;
  end process;

  time_base : nsl_time.clock.clock_adjustable
    port map(
      clock_i              => clock_i,
      reset_n_i            => reset_n_i,
      sub_nanosecond_inc_i => inc_c,
      timestamp_i          => initial_i,
      timestamp_set_i      => s_set,
      timestamp_o          => s_time
      );

  timestamp_o <= s_time;

  tx : nsl_ntdp.transceiver.ntdp_tx
    generic map(
      clock_i_hz_c => clock_i_hz_c,
      bit_rate_c   => bit_rate_c
      )
    port map(
      clock_i     => clock_i,
      reset_n_i   => reset_n_i,
      timestamp_i => s_time,
      tick_o      => tick_o,
      data_o      => ntdp_o
      );

  pps : nsl_time.pps.pps_ticker
    port map(
      clock_i     => clock_i,
      reset_n_i   => reset_n_i,
      reference_i => s_time,
      tick_o      => pps_o
      );

end architecture;
