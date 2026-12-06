library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_data;
use nsl_amba.axi4_stream.all;
use nsl_amba.stream_mux.all;
use nsl_data.bytestream.all;

entity axi4_stream_mux_device is
  generic (
    h2d_channel_count_c : integer range 1 to STREAM_MUX_MAX_CHANNELS_C;
    d2h_channel_count_c : integer range 1 to STREAM_MUX_MAX_CHANNELS_C;
    max_payload_c : integer range 1 to 4096 := 64;
    h2d_depth_c : integer range 4 to 65536 := 128;
    d2h_depth_c : integer range 4 to 65536 := 128;
    refresh_cycles_c : natural := 0
    );
  port (
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;

    rx_i : in master_t;
    rx_o : out slave_t;
    tx_o : out master_t;
    tx_i : in slave_t;

    h2d_o : out master_vector(0 to h2d_channel_count_c-1);
    h2d_i : in slave_vector(0 to h2d_channel_count_c-1);
    d2h_i : in master_vector(0 to d2h_channel_count_c-1);
    d2h_o : out slave_vector(0 to d2h_channel_count_c-1)
    );
end entity;

architecture beh of axi4_stream_mux_device is

  constant identify_c : byte_string(0 to stream_mux_identify(
    h2d_channel_count_c, d2h_channel_count_c, max_payload_c)'length-1)
    := stream_mux_identify(h2d_channel_count_c, d2h_channel_count_c,
                           max_payload_c);

  function max(a, b : integer) return integer is
  begin
    if a > b then
      return a;
    end if;
    return b;
  end function;

  -- Credit is refreshed once it has moved by this much. Half the buffer
  -- keeps credit frames rare; it is lowered when needed so that a host
  -- left with less than a full chunk of credit always gets a refresh
  -- once the buffer drains.
  function threshold(depth, payload : integer) return integer is
    variable t : integer := depth / 2;
  begin
    if depth - payload + 1 < t then
      t := depth - payload + 1;
    end if;
    return max(t, 1);
  end function;

  subtype counter_t is unsigned(31 downto 0);
  type counter_vector is array (natural range <>) of counter_t;
  type free_vector is array (natural range <>) of integer range 0 to h2d_depth_c;

  constant threshold_c : counter_t := to_unsigned(threshold(h2d_depth_c, max_payload_c), 32);
  constant depth_c : counter_t := to_unsigned(h2d_depth_c, 32);

  type rx_state_t is (
    RX_HDR,         -- expecting a header byte
    RX_DATA,        -- routing a data body to rx_chan
    RX_CREDIT,      -- collecting the 4 limit bytes of a credit record
    RX_CREDIT_HDR,  -- expecting the next credit record header, or the end
    RX_DROP         -- dropping the rest of a link frame
    );

  type tx_state_t is (
    TX_IDLE,
    TX_IDENT,       -- identify reply
    TX_SYNC,        -- sync reply
    TX_CREDIT,      -- one credit record
    TX_DATA_PREFIX, -- user-on-first prefix
    TX_DATA_HDR,    -- data header, pops the chunk descriptor
    TX_DATA_BODY    -- chunk bytes
    );

  type regs_t is
  record
    synced : boolean;

    rx_state : rx_state_t;
    rx_chan : natural range 0 to STREAM_MUX_MAX_CHANNELS_C-1;
    rx_last : boolean;
    rx_user : std_ulogic;
    rx_prefix : boolean;
    rx_idx : natural range 0 to 3;
    rx_value : counter_t;

    ident_pending : boolean;
    sync_pending : boolean;

    tx_state : tx_state_t;
    tx_idx : natural range 0 to max(identify_c'length, 5);
    tx_chan : natural range 0 to STREAM_MUX_MAX_CHANNELS_C-1;
    tx_len : natural range 0 to max_payload_c;
    tx_last : boolean;
    tx_user : boolean;
    tx_value : counter_t;
    tx_rr : natural range 0 to d2h_channel_count_c-1;

    -- Device-to-host: bytes sent since sync, and the host's grant.
    d2h_sent : counter_vector(0 to d2h_channel_count_c-1);
    d2h_limit : counter_vector(0 to d2h_channel_count_c-1);
    -- Host-to-device: bytes drained out of the buffer since sync, offset
    -- so that drained + depth is the limit to grant; and the last limit
    -- advertised.
    h2d_drained : counter_vector(0 to h2d_channel_count_c-1);
    h2d_adv : counter_vector(0 to h2d_channel_count_c-1);
    h2d_force : std_ulogic_vector(0 to h2d_channel_count_c-1);

    refresh_timer : natural range 0 to refresh_cycles_c;
  end record;

  signal r, rin : regs_t;

  signal h2d_in_s, h2d_s : master_vector(0 to h2d_channel_count_c-1);
  signal h2d_in_ready_s : slave_vector(0 to h2d_channel_count_c-1);
  signal h2d_free_s : free_vector(0 to h2d_channel_count_c-1);

  signal data_s, desc_s : master_vector(0 to d2h_channel_count_c-1);
  signal data_ready_s, desc_ready_s : slave_vector(0 to d2h_channel_count_c-1);

  -- Replaces byte idx of a little-endian field, bit by bit with constant
  -- indices: synthesis refuses a slice whose bounds depend on a register.
  function byte_set(field : counter_t; idx : natural; b : byte) return counter_t
  is
    variable ret : counter_t;
  begin
    for i in ret'range
    loop
      if i / 8 = idx then
        ret(i) := b(i mod 8);
      else
        ret(i) := field(i);
      end if;
    end loop;
    return ret;
  end function;

  function byte_get(field : counter_t; idx : natural) return byte
  is
    variable ret : byte;
  begin
    for i in ret'range
    loop
      ret(i) := field(idx * 8 + i);
    end loop;
    return ret;
  end function;

  function chan_bits(c : natural) return std_ulogic_vector is
  begin
    return std_ulogic_vector(to_unsigned(c, 6));
  end function;

  function rx_ready(r : regs_t; h2d_ready : slave_vector) return boolean is
  begin
    if r.rx_state = RX_DATA and r.rx_chan < h2d_channel_count_c then
      return is_ready(channel_config_c, h2d_ready(r.rx_chan));
    end if;
    return true;
  end function;

begin

  regs: process(clock_i, reset_n_i)
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;

    if reset_n_i = '0' then
      r.synced <= false;
      r.rx_state <= RX_HDR;
      r.rx_prefix <= false;
      r.ident_pending <= false;
      r.sync_pending <= false;
      r.tx_state <= TX_IDLE;
      r.tx_rr <= 0;
      r.d2h_sent <= (others => (others => '0'));
      r.d2h_limit <= (others => (others => '0'));
      r.h2d_drained <= (others => (others => '0'));
      r.h2d_adv <= (others => (others => '0'));
      r.h2d_force <= (others => '0');
      r.refresh_timer <= 0;
    end if;
  end process;

  transition: process(r, rx_i, tx_i, h2d_s, h2d_i, h2d_in_ready_s, h2d_free_s,
                      data_s, desc_s)
    variable v : regs_t;
    variable b : byte;
    variable l : boolean;
    variable picked : boolean;
    variable c : natural;

    impure function desc_len(c : natural) return natural is
    begin
      return to_integer(value(chunk_desc_config_c, desc_s(c))) + 1;
    end function;

    impure function eligible(c : natural) return boolean is
    begin
      return is_valid(chunk_desc_config_c, desc_s(c))
        and r.d2h_limit(c) - r.d2h_sent(c) >= desc_len(c);
    end function;

    impure function h2d_limit(c : natural) return counter_t is
    begin
      return r.h2d_drained(c) + depth_c;
    end function;

    impure function needs_refresh(c : natural) return boolean is
    begin
      return r.h2d_force(c) = '1'
        or h2d_limit(c) - r.h2d_adv(c) >= threshold_c;
    end function;

    procedure pick_data(c : natural) is
      variable u : std_ulogic_vector(1 downto 0);
    begin
      u := user(chunk_desc_config_c, desc_s(c));
      v.tx_chan := c;
      v.tx_len := desc_len(c);
      v.tx_last := u(0) = '1';
      v.tx_user := u(1) = '1';
      v.d2h_sent(c) := r.d2h_sent(c) + desc_len(c);
      if u(1) = '1' then
        v.tx_state := TX_DATA_PREFIX;
      else
        v.tx_state := TX_DATA_HDR;
      end if;
      picked := true;
    end procedure;

  begin
    v := r;

    -- Credit given back by every host-to-device channel as it drains.
    for i in 0 to h2d_channel_count_c-1
    loop
      if is_valid(channel_config_c, h2d_s(i))
        and is_ready(channel_config_c, h2d_i(i)) then
        v.h2d_drained(i) := r.h2d_drained(i) + 1;
      end if;
    end loop;

    -- Transmit scheduling. Identify, then sync, then channel 0, then
    -- credit, then the other channels round-robin.
    case r.tx_state is
      when TX_IDLE =>
        picked := false;

        if r.ident_pending then
          v.ident_pending := false;
          v.tx_state := TX_IDENT;
          v.tx_idx := 0;
          picked := true;
        elsif r.sync_pending then
          v.sync_pending := false;
          v.tx_state := TX_SYNC;
          picked := true;
        elsif eligible(0) then
          pick_data(0);
        end if;

        if not picked and r.synced then
          for i in 0 to h2d_channel_count_c-1
          loop
            if not picked and needs_refresh(i) then
              v.tx_chan := i;
              v.tx_value := h2d_limit(i);
              v.h2d_adv(i) := h2d_limit(i);
              v.h2d_force(i) := '0';
              v.tx_idx := 0;
              v.tx_state := TX_CREDIT;
              picked := true;
            end if;
          end loop;
        end if;

        -- Every channel but 0, starting after the last one served and
        -- ending with it.
        if not picked then
          for i in 1 to d2h_channel_count_c
          loop
            c := (r.tx_rr + i) mod d2h_channel_count_c;
            if not picked and c /= 0 and eligible(c) then
              pick_data(c);
              v.tx_rr := c;
            end if;
          end loop;
        end if;

        if refresh_cycles_c /= 0 then
          if picked or not r.synced then
            v.refresh_timer := 0;
          elsif r.refresh_timer = refresh_cycles_c then
            v.refresh_timer := 0;
            v.h2d_force := (others => '1');
          else
            v.refresh_timer := r.refresh_timer + 1;
          end if;
        end if;

      when TX_IDENT =>
        if is_ready(link_config_c, tx_i) then
          if r.tx_idx = identify_c'length - 1 then
            v.tx_state := TX_IDLE;
          else
            v.tx_idx := r.tx_idx + 1;
          end if;
        end if;

      when TX_SYNC =>
        if is_ready(link_config_c, tx_i) then
          v.tx_state := TX_IDLE;
        end if;

      when TX_CREDIT =>
        if is_ready(link_config_c, tx_i) then
          if r.tx_idx = 4 then
            v.tx_state := TX_IDLE;
          else
            v.tx_idx := r.tx_idx + 1;
          end if;
        end if;

      when TX_DATA_PREFIX =>
        if is_ready(link_config_c, tx_i) then
          v.tx_state := TX_DATA_HDR;
        end if;

      when TX_DATA_HDR =>
        if is_ready(link_config_c, tx_i) then
          v.tx_state := TX_DATA_BODY;
        end if;

      when TX_DATA_BODY =>
        if is_ready(link_config_c, tx_i)
          and is_valid(chunk_data_config_c, data_s(r.tx_chan)) then
          if r.tx_len = 1 then
            v.tx_state := TX_IDLE;
          else
            v.tx_len := r.tx_len - 1;
          end if;
        end if;
    end case;

    -- Receive parsing. Last, so that a sync overrides whatever the
    -- other paths did to the counters in the same cycle.
    if is_valid(link_config_c, rx_i) and rx_ready(r, h2d_in_ready_s) then
      b := bytes(link_config_c, rx_i)(0);
      l := is_last(link_config_c, rx_i);

      case r.rx_state is
        when RX_HDR =>
          v.rx_prefix := false;

          if b(7) = '0' then
            -- Data. An empty one is malformed and dropped.
            if not l then
              v.rx_state := RX_DATA;
              v.rx_chan := to_integer(unsigned(b(5 downto 0)));
              v.rx_last := b(6) = '1';
              if r.rx_prefix then
                v.rx_user := '1';
              else
                v.rx_user := '0';
              end if;
            end if;

          elsif b(7 downto 6) = "10" then
            if not l then
              v.rx_state := RX_CREDIT;
              v.rx_chan := to_integer(unsigned(b(5 downto 0)));
              v.rx_idx := 0;
            end if;

          elsif b = STREAM_MUX_USER_FIRST_C then
            -- Applies to the data header that follows in this frame.
            v.rx_prefix := not l;

          else
            if b = STREAM_MUX_IDENTIFY_C then
              v.ident_pending := true;

            elsif b = STREAM_MUX_SYNC_C then
              v.sync_pending := true;
              v.synced := true;
              v.refresh_timer := 0;
              for i in 0 to d2h_channel_count_c-1
              loop
                v.d2h_sent(i) := (others => '0');
                v.d2h_limit(i) := (others => '0');
              end loop;
              for i in 0 to h2d_channel_count_c-1
              loop
                -- Grant what the buffer can take now: whatever the
                -- previous session left in it is not granted again.
                v.h2d_drained(i) := to_unsigned(h2d_free_s(i), 32) - depth_c;
                v.h2d_adv(i) := (others => '0');
                v.h2d_force(i) := '1';
              end loop;
            end if;

            -- Identify and sync carry nothing more; anything else is
            -- reserved. Either way the rest of the frame is dropped.
            if not l then
              v.rx_state := RX_DROP;
            end if;
          end if;

        when RX_DATA =>
          v.rx_user := '0';
          if l then
            v.rx_state := RX_HDR;
          end if;

        when RX_CREDIT =>
          v.rx_value := byte_set(r.rx_value, r.rx_idx, b);
          if r.rx_idx = 3 then
            if r.rx_chan < d2h_channel_count_c then
              v.d2h_limit(r.rx_chan) := byte_set(r.rx_value, 3, b);
            end if;
            if l then
              v.rx_state := RX_HDR;
            else
              v.rx_state := RX_CREDIT_HDR;
            end if;
          elsif l then
            -- Truncated record: malformed, ignored.
            v.rx_state := RX_HDR;
          else
            v.rx_idx := r.rx_idx + 1;
          end if;

        when RX_CREDIT_HDR =>
          if l then
            v.rx_state := RX_HDR;
          elsif b(7 downto 6) = "10" then
            v.rx_state := RX_CREDIT;
            v.rx_chan := to_integer(unsigned(b(5 downto 0)));
            v.rx_idx := 0;
          else
            v.rx_state := RX_DROP;
          end if;

        when RX_DROP =>
          if l then
            v.rx_state := RX_HDR;
          end if;
      end case;
    end if;

    rin <= v;
  end process;

  mealy: process(r, rx_i, tx_i, h2d_in_ready_s, data_s)
  begin
    rx_o <= accept(link_config_c, rx_ready(r, h2d_in_ready_s));

    for i in 0 to h2d_channel_count_c-1
    loop
      if r.rx_state = RX_DATA and r.rx_chan = i then
        h2d_in_s(i) <= transfer(channel_config_c,
                                bytes => bytes(link_config_c, rx_i),
                                user => (0 => r.rx_user),
                                valid => is_valid(link_config_c, rx_i),
                                last => is_last(link_config_c, rx_i) and r.rx_last);
      else
        h2d_in_s(i) <= transfer_defaults(channel_config_c);
      end if;
    end loop;

    for i in 0 to d2h_channel_count_c-1
    loop
      data_ready_s(i) <= accept(chunk_data_config_c,
                                r.tx_state = TX_DATA_BODY and r.tx_chan = i
                                and is_ready(link_config_c, tx_i));
      desc_ready_s(i) <= accept(chunk_desc_config_c,
                                r.tx_state = TX_DATA_HDR and r.tx_chan = i
                                and is_ready(link_config_c, tx_i));
    end loop;

    case r.tx_state is
      when TX_IDLE =>
        tx_o <= transfer_defaults(link_config_c);

      when TX_IDENT =>
        tx_o <= transfer(link_config_c,
                         bytes => (0 => identify_c(r.tx_idx)),
                         last => r.tx_idx = identify_c'length - 1);

      when TX_SYNC =>
        tx_o <= transfer(link_config_c,
                         bytes => (0 => STREAM_MUX_SYNC_C),
                         last => true);

      when TX_CREDIT =>
        if r.tx_idx = 0 then
          tx_o <= transfer(link_config_c,
                           bytes => (0 => "10" & chan_bits(r.tx_chan)),
                           last => false);
        else
          tx_o <= transfer(link_config_c,
                           bytes => (0 => byte_get(r.tx_value, r.tx_idx - 1)),
                           last => r.tx_idx = 4);
        end if;

      when TX_DATA_PREFIX =>
        tx_o <= transfer(link_config_c,
                         bytes => (0 => STREAM_MUX_USER_FIRST_C),
                         last => false);

      when TX_DATA_HDR =>
        if r.tx_last then
          tx_o <= transfer(link_config_c,
                           bytes => (0 => "01" & chan_bits(r.tx_chan)),
                           last => false);
        else
          tx_o <= transfer(link_config_c,
                           bytes => (0 => "00" & chan_bits(r.tx_chan)),
                           last => false);
        end if;

      when TX_DATA_BODY =>
        tx_o <= transfer(link_config_c,
                         bytes => bytes(chunk_data_config_c, data_s(r.tx_chan)),
                         valid => is_valid(chunk_data_config_c, data_s(r.tx_chan)),
                         last => r.tx_len = 1);
    end case;
  end process;

  h2d_o <= h2d_s;

  h2d_buffers: for i in 0 to h2d_channel_count_c-1
  generate
    fifo: nsl_amba.stream_fifo.axi4_stream_fifo
      generic map(
        config_c => channel_config_c,
        depth_c => h2d_depth_c,
        clock_count_c => 1
        )
      port map(
        clock_i(0) => clock_i,
        reset_n_i => reset_n_i,

        in_i => h2d_in_s(i),
        in_o => h2d_in_ready_s(i),
        in_free_o => h2d_free_s(i),

        out_o => h2d_s(i),
        out_i => h2d_i(i),
        out_available_o => open
        );
  end generate;

  d2h_chunkers: for i in 0 to d2h_channel_count_c-1
  generate
    chunker: nsl_amba.stream_mux.axi4_stream_mux_chunker
      generic map(
        max_payload_c => max_payload_c,
        depth_c => d2h_depth_c
        )
      port map(
        clock_i => clock_i,
        reset_n_i => reset_n_i,

        in_i => d2h_i(i),
        in_o => d2h_o(i),

        data_o => data_s(i),
        data_i => data_ready_s(i),

        desc_o => desc_s(i),
        desc_i => desc_ready_s(i)
        );
  end generate;

end architecture;
