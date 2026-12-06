library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_data;
use nsl_amba.axi4_stream.all;
use nsl_amba.stream_mux.all;

entity axi4_stream_mux_chunker is
  generic (
    max_payload_c : integer range 1 to 4096;
    depth_c : integer range 4 to 65536
    );
  port (
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;

    in_i : in master_t;
    in_o : out slave_t;

    data_o : out master_t;
    data_i : in slave_t;

    desc_o : out master_t;
    desc_i : in slave_t
    );
end entity;

architecture beh of axi4_stream_mux_chunker is

  -- A chunk only becomes visible once its descriptor is written, so
  -- the data buffer must hold a whole chunk or a chunk could never
  -- close.
  constant desc_depth_c : natural := 8;

  type regs_t is
  record
    -- Bytes of the open chunk.
    count : natural range 0 to max_payload_c - 1;
    -- User-on-first of the open chunk.
    user : std_ulogic;
  end record;

  signal r, rin : regs_t;

  -- Descriptor user bits: bit 0 last, bit 1 user-on-first.
  function desc_user(last, user_first : boolean) return std_ulogic_vector
  is
    variable ret : std_ulogic_vector(1 downto 0) := "00";
  begin
    if last then
      ret(0) := '1';
    end if;
    if user_first then
      ret(1) := '1';
    end if;
    return ret;
  end function;

  signal data_in_s, desc_in_s : master_t;
  signal data_in_ready_s, desc_in_ready_s : slave_t;

begin

  assert depth_c >= max_payload_c
    report "Chunk buffer must hold at least one chunk"
    severity failure;

  regs: process(clock_i, reset_n_i)
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;

    if reset_n_i = '0' then
      r.count <= 0;
      r.user <= '0';
    end if;
  end process;

  -- One process for transition and outputs: they share every decision.
  logic: process(r, in_i, data_in_ready_s, desc_in_ready_s)
    variable u, l, split, closing, ready, cur_user : boolean;
    variable b : nsl_data.bytestream.byte;
  begin
    rin <= r;

    u := user(channel_config_c, in_i)(0) = '1';
    l := is_last(channel_config_c, in_i);
    b := bytes(channel_config_c, in_i)(0);

    -- A byte with user set must open a chunk: close the open one
    -- first, without taking the byte.
    split := u and r.count /= 0;
    closing := l or r.count = max_payload_c - 1;
    ready := is_ready(chunk_data_config_c, data_in_ready_s)
             and is_ready(chunk_desc_config_c, desc_in_ready_s);

    if r.count = 0 then
      cur_user := u;
    else
      cur_user := r.user = '1';
    end if;

    data_in_s <= transfer_defaults(chunk_data_config_c);
    desc_in_s <= transfer_defaults(chunk_desc_config_c);
    in_o <= accept(channel_config_c, false);

    if split then
      desc_in_s <= transfer(chunk_desc_config_c,
                            value => to_unsigned(r.count - 1, 16),
                            user => desc_user(false, r.user = '1'),
                            valid => is_valid(channel_config_c, in_i));
      if is_valid(channel_config_c, in_i)
        and is_ready(chunk_desc_config_c, desc_in_ready_s) then
        rin.count <= 0;
        rin.user <= '0';
      end if;
    else
      in_o <= accept(channel_config_c, ready);
      data_in_s <= transfer(chunk_data_config_c,
                            bytes => (0 => b),
                            valid => is_valid(channel_config_c, in_i) and ready);
      if closing then
        desc_in_s <= transfer(chunk_desc_config_c,
                              value => to_unsigned(r.count, 16),
                              user => desc_user(l, cur_user),
                              valid => is_valid(channel_config_c, in_i) and ready);
      end if;

      if is_valid(channel_config_c, in_i) and ready then
        if closing then
          rin.count <= 0;
          rin.user <= '0';
        else
          rin.count <= r.count + 1;
          if cur_user then
            rin.user <= '1';
          else
            rin.user <= '0';
          end if;
        end if;
      end if;
    end if;
  end process;

  data_fifo: nsl_amba.stream_fifo.axi4_stream_fifo
    generic map(
      config_c => chunk_data_config_c,
      depth_c => depth_c,
      clock_count_c => 1
      )
    port map(
      clock_i(0) => clock_i,
      reset_n_i => reset_n_i,

      in_i => data_in_s,
      in_o => data_in_ready_s,
      in_free_o => open,

      out_o => data_o,
      out_i => data_i,
      out_available_o => open
      );

  desc_fifo: nsl_amba.stream_fifo.axi4_stream_fifo
    generic map(
      config_c => chunk_desc_config_c,
      depth_c => desc_depth_c,
      clock_count_c => 1
      )
    port map(
      clock_i(0) => clock_i,
      reset_n_i => reset_n_i,

      in_i => desc_in_s,
      in_o => desc_in_ready_s,
      in_free_o => open,

      out_o => desc_o,
      out_i => desc_i,
      out_available_o => open
      );

end architecture;
