library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_data, nsl_jesd204;
use nsl_data.bytestream.all;
use nsl_jesd204.jesd204.all;

-- Codes of the JESD204 link layers. Bit vectors with an ascending
-- range are in transmission order: index 0 is on the line first.
package coding is

  -- Octets are sent most significant bit first
  function to_bits(octets : byte_string) return std_ulogic_vector;
  function to_octets(bits : std_ulogic_vector) return byte_string;

  -- 8b/10b link: 1 + x^14 + x^15
  constant scrambler_8b10b_c : nsl_data.scrambler.scrambler_params_t
    := nsl_data.scrambler.scrambler_params(
      x"c001", word_bit_order => nsl_data.scrambler.BIT_ORDER_ASCENDING);
  -- 64b/66b link: 1 + x^39 + x^58
  constant scrambler_64b66b_c : nsl_data.scrambler.scrambler_params_t
    := nsl_data.scrambler.scrambler_params(
      x"0400_0080_0000_0001", word_bit_order => nsl_data.scrambler.BIT_ORDER_ASCENDING);

  function scrambler_params(encoding : encoding_t)
    return nsl_data.scrambler.scrambler_params_t;

  -- Parity over scrambled data of a multiblock, or of a quarter of
  -- it for CRC-3, starting from 0.
  constant max_parity_width_c : natural := 26;
  function parity_params(check : check_t) return nsl_data.crc.crc_params_t;
  -- Bits of parity, 0 without check
  function parity_width(check : check_t) return natural;
  -- Blocks a parity value covers
  function parity_block_count(check : check_t) return positive;

  -- Parity values are vectors of parity_width(check) bits in
  -- transmission order, highest exponent first. They start as zeros.
  --
  -- This is crc_update() of nsl_data.crc with parity_params() for
  -- whole 64-bit blocks, over tables made once.
  function parity_update(check : check_t;
                         parity : std_ulogic_vector;
                         block_bits : std_ulogic_vector) return std_ulogic_vector;

  -- Location of errors with FEC.
  --
  -- The syndrome is the parity computed over received data xor the
  -- parity received, as a parity vector. fec_scan_start() of it is
  -- the state for the first data bit of the multiblock, and
  -- fec_scan_advance() gives the state count bits further.  When
  -- fec_is_trapped() is true of the state for some bit, this bit is
  -- the first of the only burst that explains the syndrome, and
  -- fec_burst() tells which of the bits from there on are wrong.
  constant fec_burst_length_c : natural := 9;
  subtype fec_state_t is std_ulogic_vector(0 to 25);
  function fec_scan_start(syndrome : fec_state_t) return fec_state_t;
  function fec_scan_advance(state : fec_state_t; count : natural range 0 to 64) return fec_state_t;
  function fec_is_trapped(state : fec_state_t) return boolean;
  function fec_burst(state : fec_state_t) return std_ulogic_vector;
  -- Whether a syndrome is explained by wrong parity bits only
  function fec_is_parity_error(syndrome : fec_state_t) return boolean;

  -- What a bit of the sync word is
  type sync_bit_kind_t is (
    SYNC_BIT_ZERO,
    SYNC_BIT_ONE,
    SYNC_BIT_EOEMB,
    SYNC_BIT_PARITY,
    SYNC_BIT_COMMAND
    );
  type sync_bit_t is
  record
    kind : sync_bit_kind_t;
    -- Index in the parity vector, or in command bits by order of
    -- transmission
    index : natural range 0 to 31;
  end record;
  type sync_bit_vector is array (natural range <>) of sync_bit_t;
  subtype sync_word_map_t is sync_bit_vector(0 to 31);
  function sync_word_map(check : check_t) return sync_word_map_t;

  -- Initial lane alignment sequence, 8b/10b
  constant ilas_multiframe_count_c : natural := 4;
  constant ilas_config_octet_count_c : natural := 14;
  subtype ilas_config_t is byte_string(0 to ilas_config_octet_count_c-1);
  function ilas_config(cfg : config_t; lane : natural) return ilas_config_t;
  -- Bits of the configuration a receiver has an opinion about: those
  -- that change how frames are read
  function ilas_config_mask return ilas_config_t;

end package coding;

package body coding is

  function to_bits(octets : byte_string) return std_ulogic_vector
  is
    alias xo : byte_string(0 to octets'length-1) is octets;
    variable ret : std_ulogic_vector(0 to octets'length*8-1);
  begin
    for i in xo'range loop
      for b in 0 to 7 loop
        ret(i*8+b) := xo(i)(7-b);
      end loop;
    end loop;
    return ret;
  end function;

  function to_octets(bits : std_ulogic_vector) return byte_string
  is
    alias xb : std_ulogic_vector(0 to bits'length-1) is bits;
    variable ret : byte_string(0 to bits'length/8-1);
  begin
    for i in ret'range loop
      for b in 0 to 7 loop
        ret(i)(7-b) := xb(i*8+b);
      end loop;
    end loop;
    return ret;
  end function;

  function scrambler_params(encoding : encoding_t)
    return nsl_data.scrambler.scrambler_params_t
  is
  begin
    if encoding = JESD204_8B10B then
      return scrambler_8b10b_c;
    end if;
    return scrambler_64b66b_c;
  end function;

  -- In CRC functions, a descending bit order takes the leftmost bit
  -- of a vector first.
  function parity(poly : std_ulogic_vector) return nsl_data.crc.crc_params_t
  is
  begin
    return nsl_data.crc.crc_params(
      poly => poly,
      complement_state => false,
      complement_input => false,
      byte_bit_order => nsl_data.crc.BIT_ORDER_DESCENDING,
      spill_order => nsl_data.crc.EXP_ORDER_DESCENDING,
      byte_order => BYTE_ORDER_DECREASING);
  end function;

  function parity_params(check : check_t) return nsl_data.crc.crc_params_t
  is
  begin
    case check is
      when JESD204_CHECK_FEC =>
        -- x^26 + x^21 + x^17 + x^9 + x^4 + 1
        return parity(x"4220211");
      when JESD204_CHECK_CRC12 =>
        -- x^12 + x^9 + x^8 + x^3 + x^2 + x + 1. The standard calls it
        -- 0x987, leaving the constant term out.
        return parity(x"130f");
      when others =>
        -- x^3 + x + 1
        return parity(x"b");
    end case;
  end function;

  function parity_width(check : check_t) return natural
  is
  begin
    case check is
      when JESD204_CHECK_FEC => return 26;
      when JESD204_CHECK_CRC12 => return 12;
      when JESD204_CHECK_CRC3 => return 3;
      when JESD204_CHECK_NONE => return 0;
    end case;
  end function;

  function parity_block_count(check : check_t) return positive
  is
  begin
    if check = JESD204_CHECK_CRC3 then
      return 8;
    end if;
    return 32;
  end function;

  -- x^n modulo the generator, for values 26 bits at most
  type power_vector is array (0 to 90) of std_ulogic_vector(0 to max_parity_width_c-1);

  function powers(check : check_t) return power_vector
  is
    constant params : nsl_data.crc.crc_params_t := parity_params(check);
    constant width : natural := params.order;
    variable ret : power_vector := (others => (others => '0'));
  begin
    ret(0)(width-1) := '1';
    for n in 1 to ret'right loop
      ret(n)(0 to width-2) := ret(n-1)(1 to width-1);
      for i in 0 to width-1 loop
        if ret(n-1)(0) = '1' and params.poly(width-1-i) = '1' then
          ret(n)(i) := not ret(n)(i);
        end if;
      end loop;
    end loop;
    return ret;
  end function;

  constant crc3_powers_c : power_vector := powers(JESD204_CHECK_CRC3);
  constant crc12_powers_c : power_vector := powers(JESD204_CHECK_CRC12);
  constant fec_powers_c : power_vector := powers(JESD204_CHECK_FEC);

  function parity_update(check : check_t;
                         parity : std_ulogic_vector;
                         block_bits : std_ulogic_vector) return std_ulogic_vector
  is
    constant width : natural := parity'length;
    variable bits : std_ulogic_vector(0 to block_bits'length-1) := block_bits;
    variable ret : std_ulogic_vector(0 to max_parity_width_c-1) := (others => '0');
    variable exponent : natural;
  begin
    -- Parity adds to the bits that enter first
    bits(0 to width-1) := bits(0 to width-1) xor parity;
    for i in bits'range loop
      if bits(i) = '1' then
        exponent := width + bits'length - 1 - i;
        case check is
          when JESD204_CHECK_FEC => ret := ret xor fec_powers_c(exponent);
          when JESD204_CHECK_CRC12 => ret := ret xor crc12_powers_c(exponent);
          when others => ret := ret xor crc3_powers_c(exponent);
        end case;
      end if;
    end loop;
    return ret(0 to width-1);
  end function;

  function fec_scan_advance(state : fec_state_t; count : natural range 0 to 64) return fec_state_t
  is
    variable ret : fec_state_t := (others => '0');
  begin
    for i in state'range loop
      if state(i) = '1' then
        ret := ret xor fec_powers_c(fec_state_t'right - i + count);
      end if;
    end loop;
    return ret;
  end function;

  function fec_scan_start(syndrome : fec_state_t) return fec_state_t
  is
    -- Generator, without its leading term
    constant poly : fec_state_t := "00" & x"220211";
    -- x^6639, x^8687 being 1: brings the first bit of the shortened
    -- code word to x^25
    constant rotation : fec_state_t := "01" & x"2e0297";
    variable acc : fec_state_t := (others => '0');
    variable carry : std_ulogic;
  begin
    for i in rotation'range loop
      carry := acc(0);
      acc := acc(1 to 25) & '0';
      if carry = '1' then
        acc := acc xor poly;
      end if;
      if rotation(i) = '1' then
        acc := acc xor syndrome;
      end if;
    end loop;
    return acc;
  end function;

  function fec_is_trapped(state : fec_state_t) return boolean
  is
    constant zero : std_ulogic_vector(fec_burst_length_c to 25) := (others => '0');
  begin
    return state(0) = '1' and state(fec_burst_length_c to 25) = zero;
  end function;

  function fec_burst(state : fec_state_t) return std_ulogic_vector
  is
  begin
    return state(0 to fec_burst_length_c-1);
  end function;

  function fec_is_parity_error(syndrome : fec_state_t) return boolean
  is
    variable outside : std_ulogic;
  begin
    for first in 0 to 25 - fec_burst_length_c + 1 loop
      outside := '0';
      for i in syndrome'range loop
        if i < first or i >= first + fec_burst_length_c then
          outside := outside or syndrome(i);
        end if;
      end loop;
      if outside = '0' then
        return true;
      end if;
    end loop;
    return false;
  end function;

  function sync_word_map(check : check_t) return sync_word_map_t
  is
    variable ret : sync_word_map_t := (others => (kind => SYNC_BIT_ZERO, index => 0));
    variable parity_index, command_index : natural := 0;

    procedure put(i : natural; kind : sync_bit_kind_t) is
    begin
      ret(i).kind := kind;
      if kind = SYNC_BIT_PARITY then
        ret(i).index := parity_index;
        parity_index := parity_index + 1;
      elsif kind = SYNC_BIT_COMMAND then
        ret(i).index := command_index;
        command_index := command_index + 1;
      end if;
    end procedure;
  begin
    for i in 0 to 26 loop
      if i = 22 then
        put(i, SYNC_BIT_EOEMB);
      elsif check = JESD204_CHECK_FEC then
        put(i, SYNC_BIT_PARITY);
      elsif i mod 4 = 3 or i = 21 then
        put(i, SYNC_BIT_ONE);
      elsif check = JESD204_CHECK_CRC3 and i mod 8 < 3 then
        -- Every group carries the parity of the 8 blocks before it
        ret(i) := (kind => SYNC_BIT_PARITY, index => i mod 8);
      elsif check = JESD204_CHECK_CRC12 and i < 15 then
        put(i, SYNC_BIT_PARITY);
      else
        put(i, SYNC_BIT_COMMAND);
      end if;
    end loop;
    ret(31).kind := SYNC_BIT_ONE;
    return ret;
  end function;

  function to_field(value : natural; width : natural) return std_ulogic_vector
  is
  begin
    return std_ulogic_vector(to_unsigned(value mod 2**width, width));
  end function;

  function to_bit(v : boolean) return std_ulogic
  is
  begin
    if v then
      return '1';
    end if;
    return '0';
  end function;

  function ilas_config(cfg : config_t; lane : natural) return ilas_config_t
  is
    variable ret : ilas_config_t := (others => x"00");
    variable sum : natural := 0;
  begin
    ret(0) := to_field(cfg.device_id, 8);
    ret(1) := "0000" & to_field(cfg.bank_id, 4);
    ret(2) := "000" & to_field(lane, 5);
    ret(3) := to_bit(cfg.scrambled) & "00" & to_field(cfg.lane_count-1, 5);
    ret(4) := to_field(cfg.frame_octet_count-1, 8);
    ret(5) := to_field(cfg.multiframe_frame_count-1, 8);
    ret(6) := to_field(cfg.converter_count-1, 8);
    ret(7) := to_field(cfg.control_width, 2) & '0' & to_field(cfg.sample_width-1, 5);
    -- Subclass 0
    ret(8) := "000" & to_field(cfg.word_width-1, 5);
    -- JESD204B, whose sequence this is
    ret(9) := "001" & to_field(cfg.frame_sample_count-1, 5);
    ret(10) := to_bit(cfg.high_density) & "0000000";

    -- The checksum adds fields, not octets
    sum := cfg.device_id + cfg.bank_id + lane
      + cfg.lane_count-1 + cfg.frame_octet_count-1
      + cfg.multiframe_frame_count-1 + cfg.converter_count-1
      + cfg.control_width + cfg.sample_width-1 + cfg.word_width-1
      + 1 + cfg.frame_sample_count-1;
    if cfg.scrambled then
      sum := sum + 1;
    end if;
    if cfg.high_density then
      sum := sum + 1;
    end if;
    ret(13) := to_field(sum, 8);
    return ret;
  end function;

  function ilas_config_mask return ilas_config_t
  is
  begin
    return (
      3 => "10011111",
      4 | 5 | 6 => x"ff",
      7 => "11011111",
      8 | 9 => "00011111",
      10 => "10011111",
      others => x"00");
  end function;

end package body coding;
