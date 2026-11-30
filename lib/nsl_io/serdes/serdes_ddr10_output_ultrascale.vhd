library ieee;
use ieee.std_logic_1164.all;

library nsl_logic, nsl_memory, nsl_clocking;

-- UltraScale / UltraScale+ 10:1 DDR serializer.
--
-- OSERDESE3 only serializes 4 or 8 bits (UG571, "OSERDESE3"), so:
--
-- - words are taken every word_clock_i cycle into a dual-clock fifo,
-- - on gearbox_clock_i (bit_clock_i / 4), once the fifo has a few
--   words in, nsl_logic.gearbox.gearbox_narrow takes one four cycles
--   out of five and hands an 8-bit word every cycle. Both clocks
--   carry exactly the same word rate. Should the fifo run dry anyway,
--   zeros are sent while it fills again,
-- - OSERDESE3 runs 8:1, CLK = bit_clock_i, CLKDIV = gearbox_clock_i,
--   D0 sent first.
--
-- reset_n_i is synchronized to the gearbox clock domain here, it may
-- be asserted asynchronously. It must be held until the clocks are
-- stable (UG571, "Component Mode Reset Sequence").
entity serdes_ddr10_output is
  generic(
    left_to_right_c : boolean := false
    );
  port(
    bit_clock_i : in std_ulogic;
    word_clock_i : in std_ulogic;
    gearbox_clock_i : in std_ulogic := '0';
    reset_n_i : in std_ulogic;
    parallel_i : in std_ulogic_vector(0 to 9);
    serial_o : out std_ulogic
    );
end entity;

architecture ultrascale of serdes_ddr10_output is

  attribute BOX_TYPE : string;

  component OSERDESE3
    generic (
      DATA_WIDTH : integer := 8;
      INIT : bit := '0';
      IS_CLKDIV_INVERTED : bit := '0';
      IS_CLK_INVERTED : bit := '0';
      IS_RST_INVERTED : bit := '0';
      ODDR_MODE : string := "FALSE";
      OSERDES_D_BYPASS : string := "FALSE";
      OSERDES_T_BYPASS : string := "FALSE";
      SIM_DEVICE : string := "ULTRASCALE"
      );
    port (
      OQ : out std_ulogic;
      T_OUT : out std_ulogic;
      CLK : in std_ulogic;
      CLKDIV : in std_ulogic;
      D : in std_logic_vector(7 downto 0);
      RST : in std_ulogic;
      T : in std_ulogic
      );
  end component;
  attribute BOX_TYPE of
    OSERDESE3 : component is "PRIMITIVE";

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

  -- 0: gearbox clock
  signal reset_n_s : std_ulogic_vector(0 to 0);
  signal serdes_reset_s : std_ulogic;

  -- In wire order, index 0 first
  signal word_s : std_ulogic_vector(0 to 9);
  signal fifo_data_s : std_ulogic_vector(9 downto 0);
  signal fifo_valid_s, fifo_ready_s : std_ulogic;
  signal fifo_available_s : integer range 0 to fifo_depth_c + 1;

  signal narrow_in_s : std_ulogic_vector(0 to 9);
  signal narrow_valid_s, narrow_ready_s : std_ulogic;
  signal byte_s : std_ulogic_vector(0 to 7);
  signal byte_valid_s : std_ulogic;
  signal d_s : std_logic_vector(7 downto 0);

  signal reading_s : boolean;

begin

  resets: nsl_clocking.async.async_multi_reset
    generic map(
      domain_count_c => 1
      )
    port map(
      clock_i(0) => gearbox_clock_i,
      master_i => reset_n_i,
      slave_o => reset_n_s
      );

  serdes_reset_s <= not reset_n_s(0);

  input: process(parallel_i) is
  begin
    if left_to_right_c then
      word_s <= parallel_i;
    else
      for i in 0 to 9
      loop
        word_s(i) <= parallel_i(9 - i);
      end loop;
    end if;
  end process;

  -- The fifo carries words as descending vectors, bit 9 first.
  fifo: nsl_memory.fifo.fifo_auto
    generic map(
      config_c => fifo_config_c
      )
    port map(
      reset_n_i => reset_n_i,
      clock_i(0) => word_clock_i,
      clock_i(1) => gearbox_clock_i,

      out_data_o => fifo_data_s,
      out_ready_i => fifo_ready_s,
      out_valid_o => fifo_valid_s,
      out_available_o => fifo_available_s,

      in_data_i => word_s,
      in_valid_i => '1',
      in_ready_o => open
      );

  reading: process(gearbox_clock_i, reset_n_s(0)) is
  begin
    if rising_edge(gearbox_clock_i) then
      if not reading_s then
        reading_s <= fifo_available_s >= fifo_prefill_c;
      elsif fifo_valid_s = '0' and narrow_ready_s = '1' then
        reading_s <= false;
      end if;
    end if;

    if reset_n_s(0) = '0' then
      reading_s <= false;
    end if;
  end process;

  narrow_in_s <= fifo_data_s;
  narrow_valid_s <= fifo_valid_s when reading_s else '0';
  fifo_ready_s <= narrow_ready_s when reading_s else '0';

  narrow: nsl_logic.gearbox.gearbox_narrow
    generic map(
      input_width_c => 10,
      output_width_c => 8
      )
    port map(
      clock_i => gearbox_clock_i,
      reset_n_i => reset_n_s(0),
      in_i => narrow_in_s,
      in_valid_i => narrow_valid_s,
      in_ready_o => narrow_ready_s,
      out_o => byte_s,
      out_valid_o => byte_valid_s
      );

  -- D0 is the first bit sent
  bytes: for i in 0 to 7
  generate
    d_s(i) <= byte_s(i) when byte_valid_s = '1' else '0';
  end generate;

  serializer: oserdese3
    generic map(
      data_width => 8,
      init => '0',
      sim_device => "ULTRASCALE_PLUS"
      )
    port map(
      oq => serial_o,
      t_out => open,
      clk => bit_clock_i,
      clkdiv => gearbox_clock_i,
      d => d_s,
      rst => serdes_reset_s,
      t => '0'
      );

end architecture;
