library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_audio, nsl_simulation, nsl_fixed_point;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;
use nsl_audio.pcm_stream.all;

entity tb is
end entity;

architecture arch of tb is

  constant format_c : q_config_t := sq(0, -7, Q_ROUND_TRUNCATE, Q_OVERFLOW_SATURATE);

  constant cfg_c : q_stream_config_t := config(
    channels => 2,
    format => format_c,
    sideband_bits => 2,
    id => 2,
    dest => 2,
    ready => true);

  subtype frame_t is q_vector(0 to 1);

  signal clock_s, reset_n_s : std_ulogic;
  signal done_s : std_ulogic_vector(0 to 0);
  signal in_m_s, out_m_s : nsl_amba.axi4_stream.master_t;
  signal in_s_s, out_s_s : nsl_amba.axi4_stream.slave_t;

  -- A sample of this many least significant bits
  function sample_of(value : integer) return q_t
  is
  begin
    return from_suv(format_c, std_ulogic_vector(to_signed(value, 8)));
  end function;

  function frame_of(left, right : integer) return frame_t
  is
  begin
    return (sample_of(left), sample_of(right));
  end function;

  -- Channel 0 sideband is "01", channel 1 is "10"
  constant sideband_c : std_ulogic_vector(3 downto 0) := "1001";

  function number_of(value : frame_t; channel : natural) return integer
  is
  begin
    return to_integer(signed(to_suv(format_c, value(channel))));
  end function;

  procedure stream_put(
    signal m : out nsl_amba.axi4_stream.master_t;
    signal s : in nsl_amba.axi4_stream.slave_t;
    constant f : in frame_t;
    constant last : in boolean;
    constant block_start : in boolean;
    constant error : in boolean;
    constant id : in std_ulogic_vector;
    constant dest : in std_ulogic_vector) is
  begin
    wait until falling_edge(clock_s);
    m <= transfer(cfg_c, f,
                  id => id,
                  dest => dest,
                  user => framing(block_start, error),
                  lane_users => sideband_c,
                  last => last);

    loop
      wait until rising_edge(clock_s);
      exit when is_ready(cfg_c, s);
    end loop;

    wait until falling_edge(clock_s);
    m <= transfer_defaults(cfg_c);
  end procedure;

  procedure stream_get(
    signal m : in nsl_amba.axi4_stream.master_t;
    signal s : out nsl_amba.axi4_stream.slave_t;
    variable f : out frame_t;
    variable observed : out nsl_amba.axi4_stream.master_t) is
  begin
    wait until falling_edge(clock_s);
    s <= accept(cfg_c, true);

    loop
      wait until rising_edge(clock_s);
      exit when is_valid(cfg_c, m);
    end loop;

    f := samples(cfg_c, m);
    observed := m;

    wait until falling_edge(clock_s);
    s <= accept(cfg_c, false);
  end procedure;

begin

  driver : nsl_simulation.driver.simulation_driver
    generic map(
      clock_count => 1,
      reset_count => 1,
      done_count => done_s'length)
    port map(
      clock_period(0) => 10 ns,
      reset_duration(0) => 20 ns,
      reset_n_o(0) => reset_n_s,
      clock_o(0) => clock_s,
      done_i => done_s);

  octaver : nsl_audio.octaver.pcm_octaver
    generic map(
      in_config_c => cfg_c,
      out_config_c => cfg_c)
    port map(
      reset_n_i => reset_n_s,
      clock_i => clock_s,
      in_i => in_m_s,
      in_o => in_s_s,
      out_o => out_m_s,
      out_i => out_s_s);

  main : process is
    variable got : frame_t;
    variable observed : nsl_amba.axi4_stream.master_t;
    constant id_c : std_ulogic_vector(1 downto 0) := "10";
    constant dest_c : std_ulogic_vector(1 downto 0) := "01";
  begin
    in_m_s <= transfer_defaults(cfg_c);
    out_s_s <= accept(cfg_c, false);
    done_s <= "0";

    wait until reset_n_s = '1';

    -- The first rising crossing toggles the local oscillator immediately.
    stream_put(in_m_s, in_s_s, frame_of(-20, 20), false, true, false,
               id_c, dest_c);
    stream_get(out_m_s, out_s_s, got, observed);
    assert number_of(got, 0) = -20 and number_of(got, 1) = 20
      report "Initial octaver sample was changed"
      severity failure;

    stream_put(in_m_s, in_s_s, frame_of(20, -20), false, false, false,
               id_c, dest_c);
    stream_get(out_m_s, out_s_s, got, observed);
    assert number_of(got, 0) = -20 and number_of(got, 1) = -20
      report "Zero crossing did not change the local oscillator"
      severity failure;

    stream_put(in_m_s, in_s_s, frame_of(-20, 20), false, false, false,
               id_c, dest_c);
    stream_get(out_m_s, out_s_s, got, observed);
    assert number_of(got, 0) = 20 and number_of(got, 1) = -20
      report "Octaver mixer did not invert the next half-cycle"
      severity failure;

    stream_put(in_m_s, in_s_s, frame_of(20, -20), true, false, true,
               id_c, dest_c);
    stream_get(out_m_s, out_s_s, got, observed);
    assert number_of(got, 0) = 20 and number_of(got, 1) = 20
      report "Second zero crossing did not restore polarity"
      severity failure;

    assert is_last(cfg_c, observed)
      and not is_block(cfg_c, observed)
      and is_error(cfg_c, observed)
      and lane_user(cfg_c, observed, 0) = "01"
      and lane_user(cfg_c, observed, 1) = "10"
      and nsl_fixed_point.stream.id(cfg_c, observed) = id_c
      and nsl_fixed_point.stream.dest(cfg_c, observed) = dest_c
      report "Octaver did not preserve packet or AXI sidebands"
      severity failure;

    -- The state is continuous across packet boundaries: after the last
    -- crossing above, a negative sample is not inverted.
    stream_put(in_m_s, in_s_s, frame_of(-20, 20), true, false, false,
               id_c, dest_c);
    stream_get(out_m_s, out_s_s, got, observed);
    assert number_of(got, 0) = -20 and number_of(got, 1) = 20
      report "Octaver phase was reset at a packet boundary"
      severity failure;

    report "Terminating with error level: 0" severity note;
    done_s <= "1";
    wait;
  end process;

end architecture;
