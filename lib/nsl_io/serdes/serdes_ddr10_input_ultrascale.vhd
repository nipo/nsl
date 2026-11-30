library ieee;
use ieee.std_logic_1164.all;

library nsl_logic, nsl_memory, nsl_clocking;

-- UltraScale / UltraScale+ 1:10 DDR deserializer.
--
-- ISERDESE3 only deserializes by 4 or 8 and has no bitslip (UG571,
-- "ISERDESE3"), so:
--
-- - ISERDESE3 runs 1:8, CLK = bit_clock_i, CLKDIV = gearbox_clock_i
--   (bit_clock_i / 4), first bit received on Q0,
-- - nsl_logic.gearbox.gearbox_widen makes 10-bit words out of the
--   8-bit ones, four cycles out of five of gearbox_clock_i,
-- - a dual-clock fifo hands them to word_clock_i. Both clocks carry
--   exactly the same word rate, so once the fifo has a few words in,
--   one is read every word_clock_i cycle. Should it run dry anyway, it
--   fills again before reading resumes,
-- - word alignment is done there: a 10-bit window is taken from the
--   last two words at an offset bitslip_i moves by one bit. mark_o
--   says the offset is zero.
--
-- reset_n_i is synchronized to both clock domains here, it may be
-- asserted asynchronously. It must be held until the clocks are
-- stable (UG571, "Component Mode Reset Sequence").
entity serdes_ddr10_input is
  generic(
    left_to_right_c : boolean := false
    );
  port(
    bit_clock_i : in std_ulogic;
    word_clock_i : in std_ulogic;
    gearbox_clock_i : in std_ulogic := '0';
    reset_n_i : in std_ulogic;

    serial_i : in std_ulogic;
    parallel_o : out std_ulogic_vector(0 to 9);

    bitslip_i : in std_ulogic;
    mark_o : out std_ulogic
    );
end entity;

architecture ultrascale of serdes_ddr10_input is

  attribute BOX_TYPE : string;

  component ISERDESE3
    generic (
      DATA_WIDTH : integer := 8;
      FIFO_ENABLE : string := "FALSE";
      FIFO_SYNC_MODE : string := "FALSE";
      IDDR_MODE : string := "FALSE";
      IS_CLK_B_INVERTED : bit := '0';
      IS_CLK_INVERTED : bit := '0';
      IS_RST_INVERTED : bit := '0';
      SIM_DEVICE : string := "ULTRASCALE"
      );
    port (
      FIFO_EMPTY : out std_ulogic;
      INTERNAL_DIVCLK : out std_ulogic;
      Q : out std_logic_vector(7 downto 0);
      CLK : in std_ulogic;
      CLKDIV : in std_ulogic;
      CLK_B : in std_ulogic;
      D : in std_ulogic;
      FIFO_RD_CLK : in std_ulogic;
      FIFO_RD_EN : in std_ulogic;
      RST : in std_ulogic
      );
  end component;
  attribute BOX_TYPE of
    ISERDESE3 : component is "PRIMITIVE";

  -- The fifo must cover the round trip of its pointers across the
  -- clock crossing at one word per cycle: 8 words starve the reader
  -- about one cycle in three, 16 do not. Reading starts half full,
  -- leaving room for the gearbox burstiness (one idle cycle in five)
  -- both ways.
  constant fifo_depth_c : positive := 16;
  constant fifo_prefill_c : positive := 8;
  constant fifo_config_c : nsl_memory.fifo.fifo_config_t
    := nsl_memory.fifo.fifo_config(data_width => 10,
                                   word_count => fifo_depth_c,
                                   clock_count => 2,
                                   counters => true);

  -- 0: word clock, 1: gearbox clock
  signal reset_n_s : std_ulogic_vector(0 to 1);
  signal serdes_reset_s : std_ulogic;

  signal q_s : std_logic_vector(7 downto 0);
  signal byte_s : std_ulogic_vector(0 to 7);
  signal word_s : std_ulogic_vector(0 to 9);
  signal word_valid_s : std_ulogic;

  signal fifo_data_s : std_ulogic_vector(9 downto 0);
  signal fifo_valid_s, fifo_ready_s : std_ulogic;
  signal fifo_available_s : integer range 0 to fifo_depth_c + 1;

  type regs_t is
  record
    reading : boolean;
    -- Last two words, in arrival order: previous then current.
    window : std_ulogic_vector(0 to 19);
    offset : integer range 0 to 9;
    aligned : std_ulogic_vector(0 to 9);
  end record;

  signal r, rin : regs_t;

begin

  resets: nsl_clocking.async.async_multi_reset
    generic map(
      domain_count_c => 2
      )
    port map(
      clock_i(0) => word_clock_i,
      clock_i(1) => gearbox_clock_i,
      master_i => reset_n_i,
      slave_o => reset_n_s
      );

  serdes_reset_s <= not reset_n_s(1);

  deserializer: iserdese3
    generic map(
      data_width => 8,
      fifo_enable => "FALSE",
      fifo_sync_mode => "FALSE",
      is_clk_b_inverted => '1',
      sim_device => "ULTRASCALE_PLUS"
      )
    port map(
      fifo_empty => open,
      internal_divclk => open,
      q => q_s,
      clk => bit_clock_i,
      clkdiv => gearbox_clock_i,
      clk_b => bit_clock_i,
      d => serial_i,
      fifo_rd_clk => '0',
      fifo_rd_en => '0',
      rst => serdes_reset_s
      );

  -- Q0 is the first bit received
  bytes: for i in 0 to 7
  generate
    byte_s(i) <= q_s(i);
  end generate;

  widen: nsl_logic.gearbox.gearbox_widen
    generic map(
      input_width_c => 8,
      output_width_c => 10
      )
    port map(
      clock_i => gearbox_clock_i,
      reset_n_i => reset_n_s(1),
      in_i => byte_s,
      out_o => word_s,
      out_valid_o => word_valid_s
      );

  -- The fifo carries words as descending vectors, bit 9 first.
  fifo: nsl_memory.fifo.fifo_auto
    generic map(
      config_c => fifo_config_c
      )
    port map(
      reset_n_i => reset_n_i,
      clock_i(0) => gearbox_clock_i,
      clock_i(1) => word_clock_i,

      out_data_o => fifo_data_s,
      out_ready_i => fifo_ready_s,
      out_valid_o => fifo_valid_s,
      out_available_o => fifo_available_s,

      in_data_i => word_s,
      in_valid_i => word_valid_s,
      in_ready_o => open
      );

  fifo_ready_s <= '1' when r.reading else '0';

  regs: process(word_clock_i, reset_n_s(0)) is
  begin
    if rising_edge(word_clock_i) then
      r <= rin;
    end if;

    if reset_n_s(0) = '0' then
      r.reading <= false;
      r.offset <= 0;
    end if;
  end process;

  transition: process(r, fifo_data_s, fifo_valid_s, fifo_available_s, bitslip_i) is
  begin
    rin <= r;

    if not r.reading then
      if fifo_available_s >= fifo_prefill_c then
        rin.reading <= true;
      end if;
    elsif fifo_valid_s = '1' then
      rin.window <= r.window(10 to 19) & fifo_data_s;
    else
      rin.reading <= false;
    end if;

    for i in 0 to 9
    loop
      rin.aligned(i) <= r.window(r.offset + i);
    end loop;

    if bitslip_i = '1' then
      rin.offset <= (r.offset + 1) mod 10;
    end if;
  end process;

  mark_o <= '1' when r.offset = 0 else '0';

  output: process(r.aligned) is
  begin
    if left_to_right_c then
      parallel_o <= r.aligned;
    else
      for i in 0 to 9
      loop
        parallel_o(9 - i) <= r.aligned(i);
      end loop;
    end if;
  end process;

end architecture;
