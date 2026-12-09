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
  constant gain_format_c : q_config_t := uq(1, -8);

  constant cfg_c : q_stream_config_t := config(
    channels => 1,
    format => format_c,
    sideband_bits => 2,
    id => 2,
    dest => 2,
    ready => true);

  signal gain_a_s, gain_b_s : q_t;

  signal clock_s, reset_n_s : std_ulogic;
  signal done_s : std_ulogic_vector(0 to 0);
  signal in_a_m_s, in_b_m_s, out_m_s : nsl_amba.axi4_stream.master_t;
  signal in_a_s_s, in_b_s_s, out_s_s : nsl_amba.axi4_stream.slave_t;

  -- A sample of this many least significant bits
  function sample_of(value : integer) return q_t
  is
  begin
    return from_suv(format_c, std_ulogic_vector(to_signed(value, 8)));
  end function;

  function number_of(m : nsl_amba.axi4_stream.master_t) return integer
  is
  begin
    return to_integer(signed(to_suv(format_c, sample(cfg_c, m))));
  end function;

  procedure put_pair(
    signal m_a : out nsl_amba.axi4_stream.master_t;
    signal m_b : out nsl_amba.axi4_stream.master_t;
    signal s_a : in nsl_amba.axi4_stream.slave_t;
    signal s_b : in nsl_amba.axi4_stream.slave_t;
    constant v_a, v_b : in integer;
    constant sb_a, sb_b : in std_ulogic_vector(1 downto 0);
    constant last : in boolean;
    constant block_start : in boolean;
    constant error : in boolean;
    constant id : in std_ulogic_vector(1 downto 0);
    constant dest : in std_ulogic_vector(1 downto 0)) is
  begin
    wait until falling_edge(clock_s);
    m_a <= transfer(cfg_c, sample_of(v_a), id => id, dest => dest,
                    user => framing(block_start, error), lane_users => sb_a,
                    last => last);
    m_b <= transfer(cfg_c, sample_of(v_b), id => id, dest => dest,
                    user => framing(block_start, error), lane_users => sb_b,
                    last => last);

    loop
      wait until rising_edge(clock_s);
      exit when is_ready(cfg_c, s_a) and is_ready(cfg_c, s_b);
    end loop;

    wait until falling_edge(clock_s);
    m_a <= transfer_defaults(cfg_c);
    m_b <= transfer_defaults(cfg_c);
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

  mixer : nsl_audio.mixer.pcm_mixer
    generic map(
      in_a_config_c => cfg_c,
      in_b_config_c => cfg_c,
      out_config_c => cfg_c,
      gain_format_c => gain_format_c)
    port map(
      reset_n_i => reset_n_s,
      clock_i => clock_s,
      in_a_i => in_a_m_s,
      in_a_o => in_a_s_s,
      in_b_i => in_b_m_s,
      in_b_o => in_b_s_s,
      out_o => out_m_s,
      out_i => out_s_s,
      gain_a_i => gain_a_s,
      gain_b_i => gain_b_s);

  main : process is
    variable observed : nsl_amba.axi4_stream.master_t;
    constant id_c : std_ulogic_vector(1 downto 0) := "10";
    constant dest_c : std_ulogic_vector(1 downto 0) := "01";
  begin
    in_a_m_s <= transfer_defaults(cfg_c);
    in_b_m_s <= transfer_defaults(cfg_c);
    out_s_s <= accept(cfg_c, false);
    done_s <= "0";

    gain_a_s <= to_q(gain_format_c, 0.5);
    gain_b_s <= to_q(gain_format_c, 0.5);

    wait until reset_n_s = '1';
    put_pair(in_a_m_s, in_b_m_s, in_a_s_s, in_b_s_s,
             10, 20, "01", "10",
             true, true, true, id_c, dest_c);

    wait until falling_edge(clock_s);
    out_s_s <= accept(cfg_c, true);
    loop
      wait until rising_edge(clock_s);
      exit when is_valid(cfg_c, out_m_s);
    end loop;
    observed := out_m_s;
    assert number_of(observed) = 15
      report "Mixer did not combine the two inputs"
      severity failure;
    assert lane_user(cfg_c, observed, 0) = "01"
      and is_last(cfg_c, observed)
      and is_block(cfg_c, observed)
      and is_error(cfg_c, observed)
      and id(cfg_c, observed) = id_c
      and dest(cfg_c, observed) = dest_c
      report "Mixer did not preserve input A metadata"
      severity failure;
    wait until falling_edge(clock_s);
    out_s_s <= accept(cfg_c, false);

    -- The mix is exact before it is rounded once: 0.75 * 5 + 0.5 * -3
    -- is 2.25, which the outgoing format truncates.  Rounding each
    -- product first would give 1.
    gain_a_s <= to_q(gain_format_c, 0.75);
    put_pair(in_a_m_s, in_b_m_s, in_a_s_s, in_b_s_s,
             5, -3, "00", "11",
             false, false, false, id_c, dest_c);
    wait until falling_edge(clock_s);
    out_s_s <= accept(cfg_c, true);
    loop
      wait until rising_edge(clock_s);
      exit when is_valid(cfg_c, out_m_s);
    end loop;
    assert number_of(out_m_s) = 2
      report "Mixer gave " & integer'image(number_of(out_m_s)) & " rather than 2"
      severity failure;
    wait until falling_edge(clock_s);
    out_s_s <= accept(cfg_c, false);

    -- And it stops at the rail, as the outgoing format asks for
    gain_a_s <= to_q(gain_format_c, 1.5);
    gain_b_s <= to_q(gain_format_c, 1.5);
    put_pair(in_a_m_s, in_b_m_s, in_a_s_s, in_b_s_s,
             -100, -100, "00", "00",
             false, false, false, id_c, dest_c);
    wait until falling_edge(clock_s);
    out_s_s <= accept(cfg_c, true);
    loop
      wait until rising_edge(clock_s);
      exit when is_valid(cfg_c, out_m_s);
    end loop;
    assert number_of(out_m_s) = -128
      report "Mixer gave " & integer'image(number_of(out_m_s)) & " rather than -128"
      severity failure;

    report "Terminating with error level: 0" severity note;
    done_s <= "1";
    wait;
  end process;

end architecture;
