library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_simulation, nsl_bnoc, nsl_mii, nsl_data;
use nsl_data.bytestream.all;
use nsl_simulation.logging.all;

-- mii_flit_from_committed fed with frames of 1 and 2 bytes, after a
-- long frame and after each other, with the next frame always
-- available. A frame that short is taken whole during the gap of the
-- previous one. Every frame must still leave on its own: preamble,
-- SFD and data, then the inter-frame gap, never followed directly by
-- the next frame's data.
entity tb is
end tb;

architecture arch of tb is

  constant ipg_c : natural := 96;
  constant pre_count_c : natural := 7;

  type length_vector is array (natural range <>) of positive;
  constant lengths_c : length_vector := (64, 1, 2, 64, 2, 1, 20);

  constant watchdog_c : time := 100 us;

  signal clock_s, reset_n_s : std_ulogic;
  signal done_s : std_ulogic_vector(0 to 0);
  signal committed_s : nsl_bnoc.committed.committed_bus;
  signal flit_s : nsl_mii.flit.mii_flit_t;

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
    for f in lengths_c'range
    loop
      -- Data bytes, then the status beat committing the frame.
      for i in 0 to lengths_c(f)
      loop
        wait until falling_edge(clock_s);
        committed_s.req.valid <= '1';
        if i = lengths_c(f) then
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

    for f in lengths_c'range
    loop
      for i in 0 to pre_count_c - 1
      loop
        assert flit_s.valid = '1' and flit_s.error = '0' and flit_s.data = x"55"
          report "Frame " & integer'image(f) & ": bad preamble" severity failure;
        next_flit;
      end loop;
      assert flit_s.valid = '1' and flit_s.error = '0' and flit_s.data = x"d5"
        report "Frame " & integer'image(f) & ": bad SFD" severity failure;
      next_flit;
      for i in 0 to lengths_c(f) - 1
      loop
        assert flit_s.valid = '1' and flit_s.error = '0'
          and flit_s.data = frame_byte(f, i)
          report "Frame " & integer'image(f) & " (" & integer'image(lengths_c(f))
          & " bytes): bad byte " & integer'image(i) severity failure;
        next_flit;
      end loop;

      -- The frame must end here, with neither data nor error.
      assert flit_s.valid = '0' and flit_s.error = '0'
        report "Frame " & integer'image(f) & " (" & integer'image(lengths_c(f))
        & " bytes): not ended after its last byte" severity failure;

      if f /= lengths_c'right then
        gap := 0;
        while flit_s.valid = '0' loop
          assert flit_s.error = '0'
            report "Frame " & integer'image(f) & ": error flit in the gap"
            severity failure;
          gap := gap + 1;
          next_flit;
        end loop;
        assert gap = ipg_c / 8
          report "Frame " & integer'image(f) & ": gap of " & integer'image(gap)
          & " flits, " & integer'image(ipg_c / 8) & " expected" severity failure;
      end if;
    end loop;

    log_info("mii_flit_from_committed: " & integer'image(lengths_c'length)
             & " frames of 1 to 64 bytes, each on its own");
    done_s <= "1";
    wait;
  end process;

  watchdog: process
  begin
    wait for watchdog_c;
    assert false
      report "timeout, not every frame came out"
      severity failure;
    wait;
  end process;

  simdrv: nsl_simulation.driver.simulation_driver
    generic map(clock_count => 1, reset_count => 1, done_count => 1)
    port map(clock_period(0) => 8 ns, reset_duration(0) => 32 ns,
             reset_n_o(0) => reset_n_s, clock_o(0) => clock_s, done_i => done_s);

end architecture;
