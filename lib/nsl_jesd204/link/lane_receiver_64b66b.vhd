library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_data, nsl_transceiver, nsl_logic, nsl_memory, nsl_jesd204;
use nsl_data.bytestream.all;
use nsl_data.scrambler.all;
use nsl_logic.bool.all;
use nsl_jesd204.jesd204.all;
use nsl_jesd204.coding.all;
use nsl_jesd204.link.all;

-- Blocks go to a delay line on reception, while the sync header
-- stream is decoded. They leave it once what is known about their
-- multiblock is settled, then get corrected and descrambled.
--
-- All state advances once per block.
entity lane_receiver_64b66b is
  generic(
    config_c : nsl_jesd204.jesd204.config_t
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;

    enable_i : in std_ulogic;

    lane_i : in nsl_transceiver.lane.rx_master_t;
    lane_o : out nsl_transceiver.lane.rx_slave_t;

    word_o : out rx_word_t;
    status_o : out rx_status_t
    );
end entity;

architecture beh of lane_receiver_64b66b is

  constant check_c : check_t := config_c.check;
  constant emb_blocks_c : positive := multiframe_word_count(config_c);
  constant parity_width_c : natural := parity_width(check_c);
  constant map_c : sync_word_map_t := sync_word_map(check_c);
  constant scrambler_c : scrambler_params_t := scrambler_params(JESD204_64B66B);

  constant emb_lock_count_c : natural := 4;
  constant emb_loss_count_c : natural := 8;

  -- Distance between the write and read addresses of the delay line.
  --
  -- The verdict on a multiblock is known one block after the end of
  -- the next one, for 32 blocks. With a CRC, a distance of 63 is the
  -- least that has the multiblock leave after that. The search for
  -- errors takes 36 blocks more.
  function delay return positive
  is
  begin
    case check_c is
      when JESD204_CHECK_NONE => return 1;
      when JESD204_CHECK_CRC3 | JESD204_CHECK_CRC12 => return 63;
      when JESD204_CHECK_FEC => return 100;
    end case;
  end function;

  function delay_address_width return positive
  is
  begin
    case check_c is
      when JESD204_CHECK_NONE => return 1;
      when JESD204_CHECK_CRC3 | JESD204_CHECK_CRC12 => return 6;
      when JESD204_CHECK_FEC => return 7;
    end case;
  end function;

  constant delay_c : positive := delay;
  constant address_width_c : positive := delay_address_width;
  subtype address_t is unsigned(address_width_c-1 downto 0);

  subtype block_t is std_ulogic_vector(0 to 63);
  subtype parity_t is std_ulogic_vector(0 to parity_width_c-1);

  -- Delay line entry: block, bad sync header, start of multiblock,
  -- start of extended multiblock
  constant entry_width_c : natural := 67;
  subtype entry_t is std_ulogic_vector(entry_width_c-1 downto 0);

  type state_t is (
    ST_INIT,
    ST_HUNT,
    ST_LOCK
    );

  type regs_t is
  record
    -- Reception
    data : block_t;
    sync_bit, sync_bad : std_ulogic;
    ready : std_ulogic;

    state : state_t;
    position : natural range 0 to emb_blocks_c-1;
    sync_word : std_ulogic_vector(0 to 31);
    valid_count : natural range 0 to emb_lock_count_c;
    invalid_count : natural range 0 to emb_loss_count_c;

    -- Check
    parity : std_ulogic_vector(0 to parity_width_c-1);
    parity_expected : parity_t;
    parity_received : parity_t;
    group_bad, last_group_bad : std_ulogic;
    verdict_bad : std_ulogic;

    waddr : address_t;
    settle : natural range 0 to 2 ** address_width_c;

    -- Delivery
    out_run : std_ulogic;
    out_block : natural range 0 to 31;
    out_bad, out_bad_last : std_ulogic;
    fixed_data : block_t;
    fixed_error, fixed_start, fixed_valid : std_ulogic;
    scrambler : scrambler_state_t;
    word : rx_word_t;
    corrected : std_ulogic;
    locked : std_ulogic;
  end record;

  signal r, rin : regs_t;

  signal tick_s : std_ulogic;
  signal write_data_s, read_data_s : entry_t;
  signal read_address_s : address_t;
  signal read_start_s, read_multiblock_s, read_bad_s : std_ulogic;
  signal read_block_s : block_t;

  -- Verdict on the multiblock leaving the delay line
  signal result_bad_s, result_corrected_s : std_ulogic;
  -- Bits to invert in the block leaving the delay line
  signal correction_s : block_t;

begin

  assert config_c.encoding = JESD204_64B66B
    report "lane_receiver_64b66b: not a 64b/66b link"
    severity failure;

  tick_s <= lane_i.valid;

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;

    if reset_n_i = '0' then
      r.state <= ST_INIT;
      r.ready <= '0';
      r.out_run <= '0';
      r.fixed_valid <= '0';
      r.word.valid <= '0';
      r.corrected <= '0';
      r.locked <= '0';
      r.waddr <= (others => '0');
      r.position <= 0;
      r.settle <= 0;
    end if;
  end process;

  transition: process(r, enable_i, lane_i,
                      read_block_s, read_bad_s, read_start_s, read_multiblock_s,
                      result_bad_s, result_corrected_s, correction_s) is
    variable sync_word : std_ulogic_vector(0 to 31);
    variable parity : std_ulogic_vector(0 to parity_width_c-1);
    variable last_multiblock, pilot_ok, end_of_emb, mismatch : boolean;
    variable scrambler : scrambler_state_t;
    variable bits : block_t;
    variable bad : std_ulogic;
  begin
    rin <= r;
    rin.word.valid <= '0';
    rin.corrected <= '0';
    rin.locked <= to_logic(r.state = ST_LOCK);

    if lane_i.valid = '1' then
      -- The lane has the first bit of an octet as its bit 0
      for i in 0 to 7 loop
        for b in 0 to 7 loop
          rin.data(i*8+b) <= lane_i.data(i)(b);
        end loop;
      end loop;
      -- Header 01 is a one
      rin.sync_bit <= lane_i.aux(0)(1);
      rin.sync_bad <= to_logic(lane_i.aux(0)(0) = lane_i.aux(0)(1));
      rin.ready <= '1';

      -- Sync header stream
      sync_word := r.sync_word(1 to 31) & r.sync_bit;
      rin.sync_word <= sync_word;
      last_multiblock := r.position / 32 = config_c.emb_multiblock_count - 1;
      end_of_emb := sync_word(27 to 31) = "00001" and sync_word(22) = '1';
      pilot_ok := sync_word(27 to 31) = "00001"
                  and (sync_word(22) = '1') = last_multiblock;

      if r.position = emb_blocks_c-1 then
        rin.position <= 0;
      else
        rin.position <= r.position + 1;
      end if;

      case r.state is
        when ST_INIT =>
          rin.valid_count <= 0;
          rin.invalid_count <= 0;
          if end_of_emb then
            rin.position <= 0;
            rin.state <= ST_HUNT;
          end if;

        when ST_HUNT =>
          if r.position mod 32 = 31 then
            if not pilot_ok then
              rin.state <= ST_INIT;
            elsif last_multiblock then
              rin.valid_count <= r.valid_count + 1;
              if r.valid_count = emb_lock_count_c - 1 then
                rin.state <= ST_LOCK;
              end if;
            end if;
          end if;

        when ST_LOCK =>
          if r.position mod 32 = 31 then
            if not pilot_ok then
              rin.invalid_count <= r.invalid_count + 1;
              if r.invalid_count = emb_loss_count_c - 1 then
                rin.state <= ST_INIT;
              end if;
            elsif last_multiblock then
              rin.invalid_count <= 0;
            end if;
          end if;
      end case;

      -- Parity, computed and received
      if check_c /= JESD204_CHECK_NONE then
        parity := r.parity;
        if r.position mod parity_block_count(check_c) = 0 then
          parity := (others => '0');
        end if;
        parity := parity_update(check_c, parity, r.data);
        rin.parity <= parity;
        if (r.position + 1) mod parity_block_count(check_c) = 0 then
          rin.parity_expected <= parity;
        end if;
        if map_c(r.position mod 32).kind = SYNC_BIT_PARITY then
          rin.parity_received <= r.parity_received(1 to parity_width_c-1) & r.sync_bit;
        end if;

        mismatch := r.parity_received /= r.parity_expected;
        if check_c = JESD204_CHECK_CRC3 then
          -- 4 values in a multiblock, each for the 8 blocks before it.
          -- The first is about the end of the multiblock before.
          if r.position mod 32 = 3 then
            rin.last_group_bad <= r.group_bad or to_logic(mismatch);
            rin.group_bad <= '0';
          elsif r.position mod 8 = 3 then
            rin.group_bad <= r.group_bad or to_logic(mismatch);
          end if;
          if r.position mod 32 = 31 then
            rin.verdict_bad <= r.last_group_bad;
          end if;
        elsif r.position mod 32 = 31 then
          rin.verdict_bad <= to_logic(mismatch);
        end if;
      end if;

      rin.waddr <= r.waddr + 1;

      -- What is in the delay line got marked before lock, wait for it
      -- to leave
      if r.state /= ST_LOCK then
        rin.settle <= 0;
        rin.out_run <= '0';
      elsif r.settle /= 2 ** address_width_c then
        rin.settle <= r.settle + 1;
      end if;

      -- Delivery
      bad := r.out_bad;
      if read_multiblock_s = '1' then
        bad := result_bad_s;
        if r.out_run = '1' then
          rin.corrected <= result_corrected_s;
        end if;
      end if;
      rin.out_bad <= bad;

      rin.fixed_data <= read_block_s xor correction_s;
      rin.fixed_error <= bad or read_bad_s;
      rin.fixed_start <= read_start_s;
      rin.fixed_valid <= r.out_run;
      if r.state = ST_LOCK and r.settle = 2 ** address_width_c
        and read_start_s = '1' then
        rin.out_run <= '1';
        rin.fixed_valid <= '1';
      end if;

      scrambler := r.scrambler;
      unscramble(scrambler_c, r.scrambler, r.fixed_data, scrambler, bits);
      rin.scrambler <= scrambler;
      rin.word.data <= to_octets(bits);
      -- Descrambling takes the 58 bits before
      rin.out_bad_last <= r.fixed_error;
      rin.word.error <= (others => r.fixed_error or r.out_bad_last);
      rin.word.start <= r.fixed_start;
      rin.word.valid <= r.fixed_valid;
    end if;

    if enable_i = '0' then
      rin.out_run <= '0';
      rin.fixed_valid <= '0';
      rin.word.valid <= '0';
    end if;

    if lane_i.pcs_aligned = '0' then
      rin.state <= ST_INIT;
      rin.out_run <= '0';
      rin.fixed_valid <= '0';
      rin.word.valid <= '0';
      rin.ready <= '0';
    end if;
  end process;

  write_data_s <= r.data
                  & r.sync_bad
                  & to_logic(r.position mod 32 = 0)
                  & to_logic(r.position = 0);
  read_address_s <= r.waddr - delay_c;

  delay_line: nsl_memory.ram.ram_2p_r_w
    generic map(
      addr_size_c => address_width_c,
      data_size_c => entry_width_c,
      clock_count_c => 1
      )
    port map(
      clock_i(0) => clock_i,

      write_address_i => r.waddr,
      write_en_i => tick_s,
      write_data_i => write_data_s,

      read_address_i => read_address_s,
      read_en_i => tick_s,
      read_data_o => read_data_s
      );

  read_block_s <= read_data_s(entry_width_c-1 downto 3);
  read_bad_s <= read_data_s(2);
  read_multiblock_s <= read_data_s(1);
  read_start_s <= read_data_s(0);

  no_fec: if check_c /= JESD204_CHECK_FEC generate
    result_bad_s <= r.verdict_bad when check_c /= JESD204_CHECK_NONE else '0';
    result_corrected_s <= '0';
    correction_s <= (others => '0');
  end generate;

  fec: if check_c = JESD204_CHECK_FEC generate

    constant burst_c : natural := fec_burst_length_c;
    subtype burst_t is std_ulogic_vector(0 to burst_c-1);
    -- A burst may run into the next block
    subtype mask_t is std_ulogic_vector(0 to 64+burst_c-2);

    type fec_result_t is
    record
      bad, corrected, found : std_ulogic;
      index : natural range 0 to 31;
      mask : mask_t;
    end record;

    -- One block of the scan
    type scan_t is
    record
      first, last : boolean;
      index : natural range 0 to 31;
    end record;
    type scan_vector is array (natural range <>) of scan_t;

    type fec_regs_t is
    record
      syndrome : fec_state_t;
      start : boolean;
      -- Position of the scan along its stages
      scan : scan_vector(0 to 3);

      state, trap_state : fec_state_t;
      nonzero, parity_only : std_ulogic;
      trapped, burst_trapped : block_t;
      burst : burst_t;
      mask : mask_t;
      any : std_ulogic;

      pending, result, active : fec_result_t;
      block_index : natural range 0 to 31;
      correction : block_t;
    end record;

    signal f, fin : fec_regs_t;

  begin

    fec_regs: process(clock_i) is
    begin
      if rising_edge(clock_i) then
        f <= fin;
      end if;
    end process;

    fec_transition: process(f, r, tick_s, read_multiblock_s) is
      variable burst : burst_t;
      variable mask : mask_t;
      variable result, active : fec_result_t;
      variable index : natural range 0 to 31;
    begin
      fin <= f;

      if tick_s = '1' then
        -- Syndrome, at the end of the multiblock that carries parity
        fin.start <= false;
        if r.position mod 32 = 31 then
          fin.syndrome <= r.parity_received xor r.parity_expected;
          fin.start <= true;
        end if;

        -- State for the first bit of every block
        fin.scan(0).first <= f.start;
        fin.scan(0).last <= f.scan(0).index = 30 and not f.start;
        if f.start then
          fin.state <= fec_scan_start(f.syndrome);
          fin.scan(0).index <= 0;
        else
          fin.state <= fec_scan_advance(f.state, 64);
          fin.scan(0).index <= (f.scan(0).index + 1) mod 32;
        end if;
        fin.scan(1 to 3) <= f.scan(0 to 2);

        -- State for every bit of the block
        for i in block_t'range loop
          fin.trapped(i) <= to_logic(fec_is_trapped(fec_scan_advance(f.state, i)));
        end loop;
        fin.trap_state <= f.state;

        -- At most one bit starts the burst
        burst := (others => '0');
        for i in block_t'range loop
          if f.trapped(i) = '1' then
            burst := burst or fec_burst(fec_scan_advance(f.trap_state, i));
          end if;
        end loop;
        fin.burst <= burst;
        fin.burst_trapped <= f.trapped;

        mask := (others => '0');
        for i in block_t'range loop
          if f.burst_trapped(i) = '1' then
            mask(i to i+burst_c-1) := mask(i to i+burst_c-1) or f.burst;
          end if;
        end loop;
        fin.mask <= mask;
        fin.any <= to_logic(f.burst_trapped /= (f.burst_trapped'range => '0'));

        if f.start then
          fin.nonzero <= to_logic(f.syndrome /= (f.syndrome'range => '0'));
          fin.parity_only <= to_logic(fec_is_parity_error(f.syndrome));
        end if;

        -- scan(3) goes with mask
        result := f.pending;
        if f.scan(3).first then
          result.found := '0';
          result.corrected := '0';
          result.bad := f.nonzero and not f.parity_only;
        end if;
        if f.any = '1' and result.bad = '1' and result.found = '0' then
          result.found := '1';
          result.corrected := '1';
          result.bad := '0';
          result.index := f.scan(3).index;
          result.mask := f.mask;
        end if;
        fin.pending <= result;
        if f.scan(3).last then
          fin.result <= result;
        end if;

        -- Correction of the block being read next
        active := f.active;
        index := (f.block_index + 1) mod 32;
        if read_multiblock_s = '1' then
          active := f.result;
          index := 1;
        end if;
        fin.active <= active;
        fin.block_index <= index;
      end if;
    end process;

    result_bad_s <= f.result.bad;
    result_corrected_s <= f.result.corrected;

    correct: process(f, read_multiblock_s) is
      variable now : fec_result_t;
      variable index : natural range 0 to 31;
    begin
      now := f.active;
      index := f.block_index;
      if read_multiblock_s = '1' then
        now := f.result;
        index := 0;
      end if;

      correction_s <= (others => '0');
      if now.found = '1' then
        if index = now.index then
          correction_s <= now.mask(0 to 63);
        elsif index = now.index + 1 then
          correction_s(0 to burst_c-2) <= now.mask(64 to 64+burst_c-2);
        end if;
      end if;
    end process;
  end generate;

  word_o <= r.word;
  status_o.locked <= r.locked;
  status_o.mismatch <= '0';
  status_o.corrected <= r.corrected;

  lane_o.ready <= '1';
  lane_o.pcs_reset_n <= '1';
  lane_o.align_trigger <= '0';
  lane_o.chbond_start <= '0';
  lane_o.control <= (others => '0');
  lane_o.prbs_select <= nsl_transceiver.lane.PRBS_NONE;
  lane_o.prbs_error_reset <= '0';

end architecture;
