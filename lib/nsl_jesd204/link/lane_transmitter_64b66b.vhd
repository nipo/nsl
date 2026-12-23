library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_data, nsl_transceiver, nsl_logic, nsl_jesd204;
use nsl_data.bytestream.all;
use nsl_data.scrambler.all;
use nsl_logic.bool.all;
use nsl_jesd204.jesd204.all;
use nsl_jesd204.coding.all;
use nsl_jesd204.link.all;

-- The command channel carries idle headers, all zeros.
entity lane_transmitter_64b66b is
  generic(
    config_c : nsl_jesd204.jesd204.config_t;
    lane_c : natural
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;

    data_i : in byte_string(0 to config_c.lane_octet_count-1);
    take_o : out std_ulogic;

    lane_o : out nsl_transceiver.lane.tx_master_t;
    lane_i : in nsl_transceiver.lane.tx_slave_t
    );
end entity;

architecture beh of lane_transmitter_64b66b is

  constant check_c : check_t := config_c.check;
  constant emb_blocks_c : positive := multiframe_word_count(config_c);
  constant parity_width_c : natural := parity_width(check_c);
  constant map_c : sync_word_map_t := sync_word_map(check_c);
  constant scrambler_c : scrambler_params_t := scrambler_params(JESD204_64B66B);

  subtype block_t is std_ulogic_vector(0 to 63);

  type regs_t is
  record
    running : std_ulogic;
    position : natural range 0 to emb_blocks_c-1;
    scrambler : scrambler_state_t;

    -- Block out of the scrambler
    data : block_t;
    sync_bit_base : std_ulogic;
    parity_bit : std_ulogic;
    parity_index : natural range 0 to 31;
    group_start, group_end : std_ulogic;
    data_valid : std_ulogic;

    parity : std_ulogic_vector(0 to parity_width_c-1);
    parity_sent : std_ulogic_vector(0 to parity_width_c-1);

    line_data : block_t;
    line_sync : std_ulogic;
    line_valid : std_ulogic;
  end record;

  signal r, rin : regs_t;

  function scrambler_start return scrambler_state_t
  is
    variable ret : scrambler_state_t := scrambler_init(scrambler_c);
  begin
    -- Lanes start apart for them not to look alike
    ret.value(0 to 57) := (others => '0');
    ret.value(57) := '1';
    ret.value(lane_c mod 32) := '1';
    return ret;
  end function;

begin

  assert config_c.encoding = JESD204_64B66B
    report "lane_transmitter_64b66b: not a 64b/66b link"
    severity failure;

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;

    if reset_n_i = '0' then
      r.running <= '0';
      r.data_valid <= '0';
      r.line_valid <= '0';
      r.position <= 0;
      r.scrambler <= scrambler_start;
      r.parity_sent <= (others => '0');
    end if;
  end process;

  transition: process(r, data_i, lane_i) is
    variable scrambler : scrambler_state_t;
    variable bits : block_t;
    variable parity : std_ulogic_vector(0 to parity_width_c-1);
  begin
    rin <= r;
    rin.running <= '1';

    if r.running = '1' and lane_i.ready = '1' then
      scrambler := r.scrambler;
      scramble(scrambler_c, r.scrambler, to_bits(data_i), scrambler, bits);
      rin.scrambler <= scrambler;
      rin.data <= bits;
      rin.data_valid <= '1';

      if r.position = emb_blocks_c-1 then
        rin.position <= 0;
      else
        rin.position <= r.position + 1;
      end if;

      rin.parity_bit <= to_logic(map_c(r.position mod 32).kind = SYNC_BIT_PARITY);
      rin.parity_index <= map_c(r.position mod 32).index;
      case map_c(r.position mod 32).kind is
        when SYNC_BIT_ONE =>
          rin.sync_bit_base <= '1';
        when SYNC_BIT_EOEMB =>
          rin.sync_bit_base <= to_logic(r.position / 32 = config_c.emb_multiblock_count - 1);
        when others =>
          rin.sync_bit_base <= '0';
      end case;
      rin.group_start <= to_logic(r.position mod parity_block_count(check_c) = 0);
      rin.group_end <= to_logic((r.position + 1) mod parity_block_count(check_c) = 0);

      rin.line_data <= r.data;
      rin.line_sync <= r.sync_bit_base;
      rin.line_valid <= r.data_valid;

      if check_c /= JESD204_CHECK_NONE and r.data_valid = '1' then
        if r.parity_bit = '1' then
          rin.line_sync <= r.parity_sent(r.parity_index mod parity_width_c);
        end if;

        parity := r.parity;
        if r.group_start = '1' then
          parity := (others => '0');
        end if;
        parity := parity_update(check_c, parity, r.data);
        rin.parity <= parity;
        if r.group_end = '1' then
          rin.parity_sent <= parity;
        end if;
      end if;
    end if;
  end process;

  take_o <= r.running and lane_i.ready;

  lane: process(r) is
  begin
    lane_o <= nsl_transceiver.lane.null_tx_master_c;
    for i in 0 to 7 loop
      for b in 0 to 7 loop
        lane_o.data(i)(b) <= r.line_data(i*8+b);
      end loop;
      lane_o.aux(i) <= (others => '0');
    end loop;
    lane_o.aux(0)(0) <= not r.line_sync;
    lane_o.aux(0)(1) <= r.line_sync;
    lane_o.valid <= r.line_valid;
    lane_o.pcs_reset_n <= '1';
    lane_o.control <= (others => '0');
    lane_o.control_h <= (others => '0');
    lane_o.c2i_clock <= '0';
    lane_o.prbs_force_error <= '0';
  end process;

end architecture;
