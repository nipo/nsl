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

entity lane_transmitter_8b10b is
  generic(
    config_c : nsl_jesd204.jesd204.config_t;
    lane_c : natural
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;

    sync_n_i : in std_ulogic;

    data_i : in byte_string(0 to config_c.lane_octet_count-1);
    take_o : out std_ulogic;

    lane_o : out nsl_transceiver.lane.tx_master_t;
    lane_i : in nsl_transceiver.lane.tx_slave_t
    );
end entity;

architecture beh of lane_transmitter_8b10b is

  constant width_c : positive := config_c.lane_octet_count;
  constant frame_c : positive := config_c.frame_octet_count;
  constant multiframe_words_c : positive := multiframe_word_count(config_c);

  constant scrambler_c : scrambler_params_t := scrambler_params(JESD204_8B10B);
  constant ilas_config_c : ilas_config_t := ilas_config(config_c, lane_c);

  type state_t is (
    ST_RESET,
    ST_COMMA,
    ST_SEQUENCE,
    ST_DATA
    );

  type regs_t is
  record
    state : state_t;
    word_index : natural range 0 to multiframe_words_c-1;
    multiframe_index : natural range 0 to ilas_multiframe_count_c-1;
    frame_octet : natural range 0 to frame_c-1;
    ramp : unsigned(7 downto 0);

    scrambler : scrambler_state_t;
    last_octet : byte;
    last_replaced : std_ulogic;

    data : byte_string(0 to width_c-1);
    control : std_ulogic_vector(0 to width_c-1);
    valid : std_ulogic;
  end record;

  signal r, rin : regs_t;

  function scrambler_start return scrambler_state_t
  is
    variable ret : scrambler_state_t := scrambler_init(scrambler_c);
  begin
    -- Recommended by the standard. The octet before data is ones.
    ret.value(0 to 14) := "111111110000000";
    return ret;
  end function;

begin

  assert config_c.encoding = JESD204_8B10B
    report "lane_transmitter_8b10b: not an 8b/10b link"
    severity failure;

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;

    if reset_n_i = '0' then
      r.state <= ST_RESET;
      r.valid <= '0';
    end if;
  end process;

  transition: process(r, sync_n_i, data_i, lane_i) is
    variable octet, position : natural;
    variable bits : std_ulogic_vector(0 to width_c*8-1);
    variable octets : byte_string(0 to width_c-1);
    variable scrambler : scrambler_state_t;
    variable last : byte;
    variable replaced, end_of_multiframe : boolean;
  begin
    rin <= r;

    if r.state = ST_RESET then
      rin.state <= ST_COMMA;
      rin.word_index <= 0;
    elsif lane_i.ready = '1' then
      rin.valid <= '1';

      if r.word_index = multiframe_words_c-1 then
        rin.word_index <= 0;
      else
        rin.word_index <= r.word_index + 1;
      end if;

      case r.state is
        when ST_RESET =>
          null;

        when ST_COMMA =>
          rin.data <= (others => K28_5.data);
          rin.control <= (others => '1');
          rin.multiframe_index <= 0;
          rin.frame_octet <= 0;
          rin.ramp <= (others => '0');
          rin.scrambler <= scrambler_start;
          rin.last_replaced <= '1';
          if r.word_index = multiframe_words_c-1 and sync_n_i = '1' then
            rin.state <= ST_SEQUENCE;
          end if;

        when ST_SEQUENCE =>
          rin.ramp <= r.ramp + width_c;
          rin.control <= (others => '0');
          for i in 0 to width_c-1 loop
            octet := r.word_index * width_c + i;
            rin.data(i) <= std_ulogic_vector(r.ramp + i);
            if r.multiframe_index = 1 then
              if octet = 1 then
                rin.data(i) <= K28_4.data;
                rin.control(i) <= '1';
              elsif octet >= 2 and octet < 2 + ilas_config_octet_count_c then
                rin.data(i) <= ilas_config_c(octet - 2);
              end if;
            end if;
            if octet = 0 then
              rin.data(i) <= K28_0.data;
              rin.control(i) <= '1';
            elsif octet = multiframe_words_c * width_c - 1 then
              rin.data(i) <= K28_3.data;
              rin.control(i) <= '1';
            end if;
          end loop;

          if r.word_index = multiframe_words_c-1 then
            if r.multiframe_index = ilas_multiframe_count_c-1 then
              rin.state <= ST_DATA;
            else
              rin.multiframe_index <= r.multiframe_index + 1;
            end if;
          end if;

        when ST_DATA =>
          octets := data_i;
          if config_c.scrambled then
            scrambler := r.scrambler;
            scramble(scrambler_c, r.scrambler, to_bits(data_i), scrambler, bits);
            rin.scrambler <= scrambler;
            octets := to_octets(bits);
          end if;

          rin.control <= (others => '0');
          rin.data <= octets;

          position := r.frame_octet;
          last := r.last_octet;
          replaced := r.last_replaced = '1';
          for i in 0 to width_c-1 loop
            if position = frame_c-1 then
              position := 0;
              end_of_multiframe := r.word_index = multiframe_words_c-1
                                   and i = width_c-1;
              if config_c.scrambled then
                if end_of_multiframe then
                  rin.control(i) <= to_logic(octets(i) = K28_3.data);
                else
                  rin.control(i) <= to_logic(octets(i) = K28_7.data);
                end if;
              elsif octets(i) = last and end_of_multiframe then
                rin.data(i) <= K28_3.data;
                rin.control(i) <= '1';
                replaced := true;
              elsif octets(i) = last and not replaced then
                rin.data(i) <= K28_7.data;
                rin.control(i) <= '1';
                replaced := true;
              else
                replaced := false;
              end if;
              last := octets(i);
            else
              position := position + 1;
            end if;
          end loop;
          rin.frame_octet <= position;
          rin.last_octet <= last;
          rin.last_replaced <= to_logic(replaced);
      end case;

      -- Only stop between frames, for data to start again with one
      if sync_n_i = '0' and r.state /= ST_COMMA
        and r.word_index = multiframe_words_c-1 then
        rin.state <= ST_COMMA;
      end if;
    end if;
  end process;

  take_o <= lane_i.ready when r.state = ST_DATA else '0';

  lane: process(r) is
  begin
    lane_o <= nsl_transceiver.lane.null_tx_master_c;
    for i in 0 to width_c-1 loop
      lane_o.data(i) <= r.data(i);
      lane_o.aux(i) <= (0 => r.control(i), others => '0');
    end loop;
    lane_o.valid <= r.valid;
    lane_o.pcs_reset_n <= '1';
    lane_o.control <= (others => '0');
    lane_o.control_h <= (others => '0');
    lane_o.c2i_clock <= '0';
    lane_o.prbs_force_error <= '0';
  end process;

end architecture;
