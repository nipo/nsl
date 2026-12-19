library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_clocking, nsl_time;
use nsl_time.timestamp.all;

-- Timestamps the rising edge of a foreign pulse (asynchronous to
-- clock_i) against the local time base: offset_o is the local time at
-- the edge, minus input_delay_ns_c, as a signed distance from the
-- nearest second boundary.
--
-- The input sampler and edge detection take three clock_i cycles,
-- not taken off unless input_delay_ns_c says so.
entity selftest_pps_probe is
  generic(
    input_delay_ns_c : natural := 0
    );
  port(
    clock_i   : in std_ulogic;
    reset_n_i : in std_ulogic;

    pulse_i     : in std_ulogic;
    timestamp_i : in timestamp_t;

    offset_o : out timestamp_nanosecond_offset_t;
    valid_o  : out std_ulogic
    );
end entity;

architecture beh of selftest_pps_probe is

  subtype ns_t is signed(31 downto 0);

  type regs_t is
  record
    last : std_ulogic;
    sampled : ns_t;
    sampled_valid : std_ulogic;
    offset : timestamp_nanosecond_offset_t;
    valid : std_ulogic;
  end record;

  signal r, rin : regs_t;
  signal s_pulse : std_ulogic_vector(0 downto 0);

begin

  sampler : nsl_clocking.async.async_sampler
    generic map(
      cycle_count_c => 2,
      data_width_c => 1
      )
    port map(
      clock_i => clock_i,
      data_i(0) => pulse_i,
      data_o => s_pulse
      );

  regs : process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;
    if reset_n_i = '0' then
      r.last <= '1';
      r.sampled_valid <= '0';
      r.valid <= '0';
    end if;
  end process;

  transition : process(r, s_pulse, timestamp_i) is
  begin
    rin <= r;
    rin.last <= s_pulse(0);
    rin.sampled_valid <= '0';
    rin.valid <= '0';

    if r.last = '0' and s_pulse(0) = '1' then
      rin.sampled <= signed(resize(timestamp_i.nanosecond, ns_t'length))
                     - to_signed(input_delay_ns_c, ns_t'length);
      rin.sampled_valid <= '1';
    end if;

    if r.sampled_valid = '1' then
      if r.sampled >= 500_000_000 then
        rin.offset <= resize(r.sampled - 1_000_000_000, rin.offset'length);
      elsif r.sampled < -500_000_000 then
        rin.offset <= resize(r.sampled + 1_000_000_000, rin.offset'length);
      else
        rin.offset <= resize(r.sampled, rin.offset'length);
      end if;
      rin.valid <= '1';
    end if;
  end process;

  offset_o <= r.offset;
  valid_o <= r.valid;

end architecture;
