library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_transceiver, nsl_logic;
use nsl_logic.bool.all;

entity block_66b_lane is
  port(
    tx_clock_i : in std_ulogic;
    tx_reset_n_i : in std_ulogic;
    rx_clock_i : in std_ulogic;
    rx_reset_n_i : in std_ulogic;

    line_tx_o : out nsl_transceiver.lane.tx_master_t;
    line_tx_i : in nsl_transceiver.lane.tx_slave_t;
    line_rx_i : in nsl_transceiver.lane.rx_master_t;
    line_rx_o : out nsl_transceiver.lane.rx_slave_t;

    block_tx_i : in nsl_transceiver.lane.tx_master_t;
    block_tx_o : out nsl_transceiver.lane.tx_slave_t;
    block_rx_o : out nsl_transceiver.lane.rx_master_t;
    block_rx_i : in nsl_transceiver.lane.rx_slave_t
    );
end entity;

-- Vectors are in line order, index 0 first.
--
-- Both directions pick a word at a moving position in the last bits
-- they got. A shifter in two registered stages does this, first by
-- multiples of 8 positions, then by the rest.
architecture beh of block_66b_lane is

  subtype word_t is std_ulogic_vector(0 to 63);
  subtype block_t is std_ulogic_vector(0 to 65);

  -- Header is 10
  constant filler_c : block_t := "10" & x"aaaaaaaaaaaaaaaa";

  type tx_regs_t is
  record
    -- Blocks taken since the line was last even with blocks. The line
    -- is 2 bits late for each.
    index : natural range 0 to 32;
    last : block_t;
    -- Shifter, positions are pairs of bits
    coarse : std_ulogic_vector(0 to 64+14-1);
    fine : natural range 0 to 7;
    word : word_t;
  end record;

  type rx_regs_t is
  record
    last : std_ulogic_vector(0 to 64);
    -- Where the next block starts, from the start of last. It is
    -- complete with the word that comes if not above 63.
    start : natural range 0 to 67;

    coarse : std_ulogic_vector(0 to 66+7-1);
    fine : natural range 0 to 7;
    coarse_valid : std_ulogic;

    blk : block_t;
    valid : std_ulogic;

    slip : std_ulogic;
    -- Blocks to ignore while a slip takes effect
    settle : natural range 0 to 3;
    locked : std_ulogic;
    count : natural range 0 to 63;
    wrong_count : natural range 0 to 15;
  end record;

  signal tr, trin : tx_regs_t;
  signal rr, rrin : rx_regs_t;

begin

  tx_regs: process(tx_clock_i, tx_reset_n_i) is
  begin
    if rising_edge(tx_clock_i) then
      tr <= trin;
    end if;
    if tx_reset_n_i = '0' then
      tr.index <= 0;
      tr.last <= filler_c;
      tr.coarse <= filler_c & filler_c(0 to 11);
      tr.fine <= 0;
      tr.word <= filler_c(0 to 63);
    end if;
  end process;

  tx_transition: process(tr, line_tx_i, block_tx_i) is
    variable blk : block_t;
    variable both : std_ulogic_vector(0 to 2+4*16+78-1);
    variable position : natural range 0 to 32;
  begin
    trin <= tr;

    blk := filler_c;
    if block_tx_i.valid = '1' then
      blk(0) := block_tx_i.aux(0)(0);
      blk(1) := block_tx_i.aux(0)(1);
      for i in 0 to 7 loop
        for b in 0 to 7 loop
          blk(2+i*8+b) := block_tx_i.data(i)(b);
        end loop;
      end loop;
    end if;

    if line_tx_i.ready = '1' then
      if tr.index = 32 then
        -- All of the word is in the last block
        trin.index <= 0;
      else
        trin.index <= tr.index + 1;
        trin.last <= blk;
      end if;

      -- Words start at bit 66 - 2 * index, 2 at least
      both := (others => '-');
      both(0 to 131) := tr.last & blk;
      position := 32 - tr.index;
      for i in 0 to 4 loop
        if position / 8 = i then
          trin.coarse <= both(2+i*16 to 2+i*16+77);
        end if;
      end loop;
      trin.fine <= position mod 8;

      for i in 0 to 7 loop
        if tr.fine = i then
          trin.word <= tr.coarse(i*2 to i*2+63);
        end if;
      end loop;
    end if;
  end process;

  tx_line: process(tr, block_tx_i) is
  begin
    line_tx_o <= block_tx_i;
    line_tx_o.valid <= '1';
    line_tx_o.aux <= (others => (others => '0'));
    for i in 0 to 7 loop
      for b in 0 to 7 loop
        line_tx_o.data(i)(b) <= tr.word(i*8+b);
      end loop;
    end loop;
  end process;

  tx_block: process(tr, line_tx_i) is
  begin
    block_tx_o <= line_tx_i;
    block_tx_o.ready <= line_tx_i.ready and to_logic(tr.index /= 32);
  end process;

  rx_regs: process(rx_clock_i, rx_reset_n_i) is
  begin
    if rising_edge(rx_clock_i) then
      rr <= rrin;
    end if;
    if rx_reset_n_i = '0' then
      rr.start <= 0;
      rr.coarse_valid <= '0';
      rr.valid <= '0';
      rr.locked <= '0';
      rr.slip <= '0';
      rr.settle <= 0;
      rr.count <= 0;
      rr.wrong_count <= 0;
    end if;
  end process;

  rx_transition: process(rr, line_rx_i) is
    variable word : word_t;
    variable both : std_ulogic_vector(0 to 128);
    variable step : natural range 0 to 1;
    variable header_wrong : boolean;
  begin
    rrin <= rr;
    rrin.valid <= '0';
    rrin.coarse_valid <= '0';

    for i in 0 to 7 loop
      for b in 0 to 7 loop
        word(i*8+b) := line_rx_i.data(i)(b);
      end loop;
    end loop;

    if line_rx_i.valid = '1' then
      both := rr.last & word;
      rrin.last <= both(64 to 128);

      step := 0;
      if rr.slip = '1' then
        step := 1;
        rrin.slip <= '0';
      end if;

      -- Start of the block after, once this word is part of last
      if rr.start <= 63 then
        rrin.coarse_valid <= '1';
        rrin.start <= rr.start + 2 + step;
      else
        rrin.start <= rr.start - 64 + step;
      end if;

      for i in 0 to 7 loop
        if (rr.start / 8) mod 8 = i then
          for b in rr.coarse'range loop
            rrin.coarse(b) <= '-';
            if i * 8 + b <= both'right then
              rrin.coarse(b) <= both(i*8+b);
            end if;
          end loop;
        end if;
      end loop;
      rrin.fine <= rr.start mod 8;
    end if;

    rrin.valid <= rr.coarse_valid;
    for i in 0 to 7 loop
      if rr.fine = i then
        rrin.blk <= rr.coarse(i to i+65);
      end if;
    end loop;

    header_wrong := rr.blk(0) = rr.blk(1);

    if rr.valid = '1' then
      if rr.settle /= 0 then
        if rr.slip = '0' then
          rrin.settle <= rr.settle - 1;
        end if;
      elsif rr.locked = '0' then
        if header_wrong then
          rrin.count <= 0;
          rrin.slip <= '1';
          rrin.settle <= 3;
        elsif rr.count = 63 then
          rrin.count <= 0;
          rrin.wrong_count <= 0;
          rrin.locked <= '1';
        else
          rrin.count <= rr.count + 1;
        end if;
      else
        if rr.count = 63 then
          rrin.count <= 0;
          rrin.wrong_count <= 0;
        else
          rrin.count <= rr.count + 1;
        end if;
        if header_wrong then
          if rr.wrong_count = 15 then
            rrin.locked <= '0';
            rrin.count <= 0;
          elsif rr.count /= 63 then
            rrin.wrong_count <= rr.wrong_count + 1;
          end if;
        end if;
      end if;
    end if;

    if line_rx_i.pma_lock = '0' then
      rrin.locked <= '0';
      rrin.count <= 0;
    end if;
  end process;

  rx_block: process(rr, line_rx_i) is
  begin
    block_rx_o <= line_rx_i;
    block_rx_o.valid <= rr.valid;
    block_rx_o.pcs_aligned <= rr.locked;
    block_rx_o.aux <= (others => (others => '0'));
    block_rx_o.aux(0)(0) <= rr.blk(0);
    block_rx_o.aux(0)(1) <= rr.blk(1);
    for i in 0 to 7 loop
      for b in 0 to 7 loop
        block_rx_o.data(i)(b) <= rr.blk(2+i*8+b);
      end loop;
    end loop;
  end process;

  line_rx_o <= block_rx_i;

end architecture;
