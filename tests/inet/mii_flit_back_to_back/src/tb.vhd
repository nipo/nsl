library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_simulation, nsl_bnoc, nsl_mii, nsl_data;
use nsl_data.bytestream.all;
use nsl_simulation.logging.all;

-- mii_flit_from_committed fed with frames always available: every
-- frame leaves as its preamble, SFD and data, and frames follow each
-- other with exactly the inter-frame gap, no idle flit added.
entity tb is
end tb;

architecture arch of tb is

  constant ipg_c : natural := 80;
  constant pre_count_c : natural := 7;
  constant frame_count_c : natural := 20;

  signal clock_s, reset_n_s : std_ulogic;
  signal done_s : std_ulogic_vector(0 to 0);
  signal committed_s : nsl_bnoc.committed.committed_bus;
  signal flit_s : nsl_mii.flit.mii_flit_t;

  function frame_length(f : natural) return natural is
  begin
    return 60 + (f * 37) mod 200;
  end function;

  function frame_byte(f, i : natural) return byte is
  begin
    return to_byte((f * 7 + i) mod 256);
  end function;

begin

  source: process
  begin
    committed_s.req.valid <= '0';
    committed_s.req.last <= '0';
    wait until reset_n_s = '1';
    for f in 0 to frame_count_c - 1
    loop
      for i in 0 to frame_length(f)
      loop
        wait until falling_edge(clock_s);
        committed_s.req.valid <= '1';
        if i = frame_length(f) then
          committed_s.req.last <= '1';
          committed_s.req.data <= x"01";
        else
          committed_s.req.last <= '0';
          committed_s.req.data <= frame_byte(f, i);
        end if;
        wait until rising_edge(clock_s) and committed_s.ack.ready = '1';
      end loop;
    end loop;
    wait until falling_edge(clock_s);
    committed_s.req.valid <= '0';
    wait;
  end process;

  dut: nsl_mii.flit.mii_flit_from_committed
    generic map(
      ipg_c => ipg_c,
      pre_count_c => pre_count_c
      )
    port map(
      clock_i => clock_s,
      reset_n_i => reset_n_s,
      committed_i => committed_s.req,
      committed_o => committed_s.ack,
      underrun_o => open,
      packet_o => open,
      flit_o => flit_s,
      ready_i => '1'
      );

  checker: process
    procedure next_flit is
    begin
      wait until rising_edge(clock_s);
    end procedure;
    variable gap : natural;
  begin
    done_s <= "0";
    wait until reset_n_s = '1';
    loop
      next_flit;
      exit when flit_s.valid = '1';
    end loop;

    for f in 0 to frame_count_c - 1
    loop
      for i in 0 to pre_count_c - 1
      loop
        assert flit_s.valid = '1' and flit_s.data = x"55"
          report "Frame " & integer'image(f) & ": bad preamble" severity failure;
        next_flit;
      end loop;
      assert flit_s.valid = '1' and flit_s.data = x"d5"
        report "Frame " & integer'image(f) & ": bad SFD" severity failure;
      next_flit;
      for i in 0 to frame_length(f) - 1
      loop
        assert flit_s.valid = '1' and flit_s.data = frame_byte(f, i)
          report "Frame " & integer'image(f) & ": bad byte " & integer'image(i) severity failure;
        next_flit;
      end loop;
      exit when f = frame_count_c - 1;
      gap := 0;
      while flit_s.valid = '0' loop
        gap := gap + 1;
        next_flit;
      end loop;
      assert gap = ipg_c / 8
        report "Frame " & integer'image(f) & ": gap of " & integer'image(gap)
        & " flits, " & integer'image(ipg_c / 8) & " expected" severity failure;
    end loop;

    log_info("mii_flit_from_committed: " & integer'image(frame_count_c)
             & " frames back to back, gap of " & integer'image(ipg_c / 8) & " flits");
    done_s <= "1";
    wait;
  end process;

  simdrv: nsl_simulation.driver.simulation_driver
    generic map(clock_count => 1, reset_count => 1, done_count => 1)
    port map(clock_period(0) => 8 ns, reset_duration(0) => 32 ns,
             reset_n_o(0) => reset_n_s, clock_o(0) => clock_s, done_i => done_s);

end architecture;
