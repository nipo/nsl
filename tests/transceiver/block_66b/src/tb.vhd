library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_transceiver, nsl_simulation;
use nsl_transceiver.lane.all;

-- One coder per possible position of blocks in line words, each looped
-- back through a line that delays bits. Blocks carry a counter, both
-- header values are used, and line words come with gaps. Receivers must
-- lock, then give all blocks, in order.
entity tb is
end entity;

architecture sim of tb is

  constant offset_count_c : natural := 66;
  constant check_count_c : natural := 300;
  constant timeout_c : natural := 20000;

  signal clock : std_ulogic;
  signal reset_n : std_ulogic;
  signal done : std_ulogic_vector(0 to offset_count_c-1);

begin

  driver: nsl_simulation.driver.simulation_driver
    generic map(
      clock_count => 1,
      reset_count => 1,
      done_count => offset_count_c
      )
    port map(
      clock_period(0) => 8 ns,
      reset_duration(0) => 40 ns,
      clock_o(0) => clock,
      reset_n_o(0) => reset_n,
      done_i => done
      );

  offsets: for o in 0 to offset_count_c-1 generate
    signal line_tx_m : tx_master_t;
    signal line_tx_s, block_tx_s : tx_slave_t := null_tx_slave_c;
    signal block_tx_m : tx_master_t := null_tx_master_c;
    signal line_rx_m : rx_master_t := null_rx_master_c;
    signal line_rx_s, block_rx_s : rx_slave_t := null_rx_slave_c;
    signal block_rx_m : rx_master_t;
  begin
    dut: nsl_transceiver.block_66b.block_66b_lane
      port map(
        tx_clock_i => clock,
        tx_reset_n_i => reset_n,
        line_tx_o => line_tx_m,
        line_tx_i => line_tx_s,
        block_tx_i => block_tx_m,
        block_tx_o => block_tx_s,

        rx_clock_i => clock,
        rx_reset_n_i => reset_n,
        line_rx_i => line_rx_m,
        line_rx_o => line_rx_s,
        block_rx_o => block_rx_m,
        block_rx_i => block_rx_s
        );

    worker: process is
      variable sent, expected, checked, cycle : natural := 0;
      variable started : boolean := false;
      variable history : std_ulogic_vector(0 to 191) := (others => '0');
      variable payload : unsigned(63 downto 0);

      function payload_of(index : natural) return unsigned is
        variable ret : unsigned(63 downto 0);
        variable h : unsigned(31 downto 0);
      begin
        -- Low bits are a permutation of the index, others are a hash of
        -- it. In clear, slow bits of a counter pass for a header.
        h := resize(to_unsigned(index, 32) * x"9e3779b1", 32);
        h := h xor shift_right(h, 15);
        h := resize(h * x"85ebca77", 32);
        h := h xor shift_right(h, 13);
        ret(63 downto 32) := h;
        h := resize(h * x"c2b2ae3d", 32);
        ret(31 downto 16) := h(31 downto 16);
        ret(15 downto 0) := resize(to_unsigned(index, 16) * x"9e37", 16);
        return ret;
      end function;

      function index_of(payload : unsigned) return natural is
      begin
        return to_integer(resize(payload(15 downto 0) * x"7787", 16));
      end function;
    begin
      done(o) <= '0';
      block_tx_m.valid <= '1';
      line_rx_m.pma_lock <= '1';
      line_rx_m.valid <= '0';
      line_tx_s.ready <= '0';

      while checked < check_count_c loop
        -- Drive
        wait until falling_edge(clock);
        payload := payload_of(sent);
        for i in 0 to 7 loop
          block_tx_m.data(i) <= std_ulogic_vector(payload(i*8+7 downto i*8));
        end loop;
        block_tx_m.aux(0) <= (others => '0');
        if sent mod 3 = 0 then
          block_tx_m.aux(0)(0) <= '1';
        else
          block_tx_m.aux(0)(1) <= '1';
        end if;
        if (cycle / 7) mod 5 = 4 then
          line_tx_s.ready <= '0';
          line_rx_m.valid <= '0';
        else
          line_tx_s.ready <= '1';
          line_rx_m.valid <= '1';
          for i in 0 to 7 loop
            for b in 0 to 7 loop
              line_rx_m.data(i)(b) <= history(128 - o + i * 8 + b);
            end loop;
          end loop;
        end if;

        wait for 1 ns;
        -- Word that goes with the edge to come
        if line_tx_s.ready = '1' then
          assert line_tx_m.valid = '1'
            report "Line starves" severity failure;
          history(0 to 127) := history(64 to 191);
          for i in 0 to 7 loop
            for b in 0 to 7 loop
              history(128 + i * 8 + b) := line_tx_m.data(i)(b);
            end loop;
          end loop;
        end if;
        if block_tx_s.ready = '1' then
          sent := sent + 1;
        end if;

        if reset_n = '1' and block_rx_m.valid = '1' and block_rx_m.pcs_aligned = '1' then
          for i in 0 to 7 loop
            payload(i*8+7 downto i*8) := unsigned(block_rx_m.data(i));
          end loop;
          if not started then
            started := true;
            expected := index_of(payload);
          end if;
          assert payload = payload_of(expected)
            report "Bad block at offset " & integer'image(o)
            & ", expected index " & integer'image(expected)
            & ", got index " & integer'image(index_of(payload))
            & ", checked " & integer'image(checked)
            & ", cycle " & integer'image(cycle)
            severity failure;
          assert (block_rx_m.aux(0)(0) = '1') = (expected mod 3 = 0)
            and (block_rx_m.aux(0)(1) = '1') = (expected mod 3 /= 0)
            report "Bad header at offset " & integer'image(o)
            severity failure;
          expected := expected + 1;
          checked := checked + 1;
        else
          assert not started or block_rx_m.pcs_aligned = '1'
            report "Lock lost at offset " & integer'image(o) severity failure;
        end if;

        cycle := cycle + 1;
        assert cycle < timeout_c
          report "No lock at offset " & integer'image(o) severity failure;
      end loop;

      done(o) <= '1';
      wait;
    end process;
  end generate;

end architecture;
