library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_data, nsl_transceiver, nsl_line_coding, nsl_logic, nsl_jesd204;
use nsl_data.bytestream.all;
use nsl_data.scrambler.all;
use nsl_line_coding.ibm_8b10b.all;
use nsl_logic.bool.all;
use nsl_jesd204.jesd204.all;
use nsl_jesd204.coding.all;
use nsl_jesd204.link.all;

-- Stages:
--
-- - code group synchronization, on words as the transceiver frames
--   them,
-- - rotation of octets for the first octet of the alignment sequence
--   to start a word,
-- - removal of the alignment sequence and alignment characters,
-- - descrambling.
entity lane_receiver_8b10b is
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

architecture beh of lane_receiver_8b10b is

  constant width_c : positive := config_c.lane_octet_count;
  constant frame_c : positive := config_c.frame_octet_count;
  constant multiframe_words_c : positive := multiframe_word_count(config_c);

  constant scrambler_c : scrambler_params_t := scrambler_params(JESD204_8B10B);
  constant ilas_config_c : ilas_config_t := ilas_config(config_c, 0);
  constant ilas_mask_c : ilas_config_t := ilas_config_mask;

  -- Words with 4 octets at least, as many as synchronization counts
  constant words_of_4_c : positive := (width_c + 3) / width_c;

  -- Symbols with what is asked about them already decoded
  type symbol_t is
  record
    data : byte;
    control : std_ulogic;
    error : std_ulogic;
    is_k : std_ulogic;
    is_r : std_ulogic;
    is_a : std_ulogic;
    is_f : std_ulogic;
  end record;
  type symbol_vector is array (natural range <>) of symbol_t;
  subtype word_t is symbol_vector(0 to width_c-1);

  type state_t is (
    ST_RESET,
    -- No code group synchronization
    ST_HUNT,
    -- Synchronized, transmitter still sends /K/
    ST_COMMA,
    ST_RUN
    );

  type regs_t is
  record
    state : state_t;
    cur, prev : word_t;
    k_count : natural range 0 to words_of_4_c;
    clean_count : natural range 0 to words_of_4_c;
    error_count : natural range 0 to 7;
    shift : natural range 0 to width_c-1;

    aligned : word_t;
    aligned_valid : std_ulogic;

    -- Position of the aligned word
    word_index : natural range 0 to multiframe_words_c-1;
    multiframe_index : natural range 0 to ilas_multiframe_count_c;
    frame_octet : natural range 0 to frame_c-1;
    last_octet : byte;
    last_error : std_ulogic;
    stray_count : natural range 0 to 3;
    bad_sequence : std_ulogic;
    mismatch, mismatch_seen : std_ulogic;

    line_data : byte_string(0 to width_c-1);
    line_error : std_ulogic_vector(0 to width_c-1);
    line_start : std_ulogic;
    line_valid : std_ulogic;

    scrambler : scrambler_state_t;
    error_history : std_ulogic_vector(0 to 1);
    word : rx_word_t;
    locked : std_ulogic;
  end record;

  signal r, rin : regs_t;

  function all_k(w : word_t) return boolean
  is
  begin
    for i in w'range loop
      if w(i).is_k = '0' then
        return false;
      end if;
    end loop;
    return true;
  end function;

  function error_count(w : word_t) return natural
  is
    variable ret : natural range 0 to 7 := 0;
  begin
    for i in w'range loop
      if w(i).error = '1' and ret /= 7 then
        ret := ret + 1;
      end if;
    end loop;
    return ret;
  end function;

begin

  assert config_c.encoding = JESD204_8B10B
    report "lane_receiver_8b10b: not an 8b/10b link"
    severity failure;

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;

    if reset_n_i = '0' then
      r.state <= ST_RESET;
      r.aligned_valid <= '0';
      r.line_valid <= '0';
      r.word.valid <= '0';
      r.bad_sequence <= '0';
      r.mismatch <= '0';
      r.locked <= '0';
    end if;
  end process;

  transition: process(r, enable_i, lane_i) is
    variable both : symbol_vector(0 to 2*width_c-1);
    variable sym : symbol_t;
    variable count, octet : natural;
    variable last : byte;
    variable last_error : std_ulogic;
    variable stray, placed, found : boolean;
    variable bits : std_ulogic_vector(0 to width_c*8-1);
    variable scrambler : scrambler_state_t;
    variable history : std_ulogic_vector(0 to width_c+1);
    variable d : data_t;
  begin
    rin <= r;

    rin.locked <= to_logic(r.state = ST_COMMA or r.state = ST_RUN);

    -- Code groups
    if lane_i.valid = '1' then
      for i in 0 to width_c-1 loop
        d.data := lane_i.data(i);
        d.control := lane_i.aux(i)(0);
        rin.cur(i).data <= d.data;
        rin.cur(i).control <= d.control;
        rin.cur(i).error <= lane_i.aux(i)(1) or lane_i.aux(i)(2);
        rin.cur(i).is_k <= to_logic(d = K28_5
                                    and lane_i.aux(i)(2 downto 1) = "00");
        rin.cur(i).is_r <= to_logic(d = K28_0);
        rin.cur(i).is_a <= to_logic(d = K28_3);
        rin.cur(i).is_f <= to_logic(d = K28_7);
      end loop;
      rin.prev <= r.cur;

      both := r.prev & r.cur;
      rin.aligned <= both(r.shift to r.shift + width_c - 1);

      if not all_k(r.cur) then
        rin.k_count <= 0;
      elsif r.k_count /= words_of_4_c then
        rin.k_count <= r.k_count + 1;
      end if;

      -- An error, then 3 more before 4 valid symbols, is a loss
      count := error_count(r.cur);
      if count = 0 then
        if r.clean_count = words_of_4_c - 1 then
          rin.error_count <= 0;
        else
          rin.clean_count <= r.clean_count + 1;
        end if;
      else
        rin.clean_count <= 0;
        if r.error_count + count > 7 then
          rin.error_count <= 7;
        else
          rin.error_count <= r.error_count + count;
        end if;
      end if;
    end if;

    rin.aligned_valid <= '0';

    case r.state is
      when ST_RESET =>
        rin.state <= ST_HUNT;
        rin.k_count <= 0;

      when ST_HUNT =>
        rin.error_count <= 0;
        rin.clean_count <= 0;
        rin.mismatch <= '0';
        if r.k_count = words_of_4_c then
          rin.state <= ST_COMMA;
        end if;

      when ST_COMMA =>
        if lane_i.valid = '1' then
          -- First symbol which is not /K/ has to open the sequence. A
          -- broken one tells nothing.
          found := false;
          for i in 0 to width_c-1 loop
            if not found and r.cur(i).is_k = '0' then
              found := true;
              if r.cur(i).error = '0' then
                if r.cur(i).is_r = '1' then
                  rin.shift <= i;
                  rin.state <= ST_RUN;
                else
                  rin.state <= ST_RESET;
                end if;
              end if;
            end if;
          end loop;
        end if;

      when ST_RUN =>
        rin.aligned_valid <= lane_i.valid;
        if r.k_count = words_of_4_c then
          -- Another lane asked for synchronization
          rin.state <= ST_COMMA;
          rin.aligned_valid <= '0';
        end if;
        if r.bad_sequence = '1' then
          rin.state <= ST_RESET;
          rin.aligned_valid <= '0';
        end if;
    end case;

    if r.error_count >= 4 and (r.state = ST_RUN or r.state = ST_COMMA) then
      rin.state <= ST_RESET;
      rin.aligned_valid <= '0';
    end if;

    -- Framing
    rin.line_valid <= '0';
    rin.line_start <= '0';
    rin.bad_sequence <= '0';

    if r.state /= ST_RUN then
      rin.word_index <= 0;
      rin.multiframe_index <= 0;
      rin.frame_octet <= 0;
      rin.stray_count <= 0;
      rin.mismatch_seen <= '0';
    elsif r.aligned_valid = '1' then
      if r.word_index /= multiframe_words_c-1 then
        rin.word_index <= r.word_index + 1;
      else
        rin.word_index <= 0;
        if r.multiframe_index /= ilas_multiframe_count_c then
          rin.multiframe_index <= r.multiframe_index + 1;
        end if;
      end if;

      if r.multiframe_index /= ilas_multiframe_count_c then
        sym := r.aligned(0);
        if r.word_index = 0 and sym.is_r = '0' and sym.error = '0' then
          rin.bad_sequence <= '1';
        end if;
        sym := r.aligned(width_c-1);
        if r.word_index = multiframe_words_c-1
          and sym.is_a = '0' and sym.error = '0' then
          rin.bad_sequence <= '1';
        end if;

        rin.last_octet <= r.aligned(width_c-1).data;
        rin.last_error <= r.aligned(width_c-1).error;

        if r.multiframe_index = 1 then
          for i in 0 to width_c-1 loop
            octet := r.word_index * width_c + i;
            if octet >= 2 and octet < 2 + ilas_config_octet_count_c then
              if ((r.aligned(i).data xor ilas_config_c(octet-2))
                  and ilas_mask_c(octet-2)) /= x"00"
                and r.aligned(i).error = '0' then
                rin.mismatch_seen <= '1';
              end if;
            end if;
          end loop;
        end if;
        if r.multiframe_index = 2 then
          rin.mismatch <= r.mismatch_seen;
        end if;
      else
        rin.line_valid <= '1';

        last := r.last_octet;
        last_error := r.last_error;
        octet := r.frame_octet;
        stray := false;
        placed := false;
        for i in 0 to width_c-1 loop
          sym := r.aligned(i);
          rin.line_data(i) <= sym.data;
          rin.line_error(i) <= sym.error;

          if sym.control = '1' and sym.error = '0' then
            -- The code of /A/ and /F/ is the value of the scrambled
            -- octet they stand for
            if octet = frame_c-1 and (sym.is_f = '1' or sym.is_a = '1') then
              placed := true;
              if not config_c.scrambled then
                -- Same octet as in the frame before, right or wrong
                sym.data := last;
                sym.error := last_error;
                rin.line_data(i) <= last;
                rin.line_error(i) <= last_error;
              end if;
            else
              rin.line_error(i) <= '1';
              if sym.is_f = '1' or sym.is_a = '1' then
                stray := true;
              end if;
            end if;
          end if;

          if octet = frame_c-1 then
            last := sym.data;
            last_error := sym.error;
            octet := 0;
          else
            octet := octet + 1;
          end if;
        end loop;
        rin.last_octet <= last;
        rin.last_error <= last_error;
        rin.frame_octet <= octet;

        if placed then
          rin.stray_count <= 0;
        elsif stray then
          if r.stray_count = 3 then
            rin.bad_sequence <= '1';
          else
            rin.stray_count <= r.stray_count + 1;
          end if;
        end if;
      end if;

      if r.multiframe_index = ilas_multiframe_count_c-1
        and r.word_index = multiframe_words_c-1 then
        rin.line_start <= '1';
      end if;
    end if;

    -- line_start goes up with the last word of the sequence and waits
    -- there for the first word of data
    if r.line_start = '1' and r.line_valid = '0' and r.state = ST_RUN then
      rin.line_start <= '1';
    end if;

    -- Descrambling
    rin.word.valid <= r.line_valid;
    if r.line_valid = '1' then
      rin.word.start <= r.line_start;
      rin.word.data <= (others => (others => '-'));
      rin.word.error <= (others => '-');

      if config_c.scrambled then
        scrambler := r.scrambler;
        unscramble(scrambler_c, r.scrambler, to_bits(r.line_data), scrambler, bits);
        rin.scrambler <= scrambler;
        rin.word.data(0 to width_c-1) <= to_octets(bits);

        -- An octet takes the two before to decode. The transmitter
        -- did not scramble the sequence, so what it ended with does
        -- not help with first octets of data.
        history := r.error_history & r.line_error;
        if r.line_start = '1' then
          history(0 to 1) := "11";
        end if;
        for i in 0 to width_c-1 loop
          rin.word.error(i) <= history(i) or history(i+1) or history(i+2);
        end loop;
        rin.error_history <= history(width_c to width_c+1);
      else
        rin.word.data(0 to width_c-1) <= r.line_data;
        rin.word.error(0 to width_c-1) <= r.line_error;
      end if;
    end if;

    if enable_i = '0' or lane_i.pcs_aligned = '0' then
      rin.state <= ST_RESET;
      rin.aligned_valid <= '0';
      rin.line_valid <= '0';
      rin.word.valid <= '0';
    end if;
  end process;

  word_o <= r.word;
  status_o.locked <= r.locked;
  status_o.mismatch <= r.mismatch;
  status_o.corrected <= '0';

  lane_o.ready <= '1';
  lane_o.pcs_reset_n <= '1';
  -- Commas only show up in data by accident
  lane_o.align_trigger <= to_logic(r.state = ST_HUNT);
  lane_o.chbond_start <= '0';
  lane_o.control <= (others => '0');
  lane_o.prbs_select <= nsl_transceiver.lane.PRBS_NONE;
  lane_o.prbs_error_reset <= '0';

end architecture;
