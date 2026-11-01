library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_data, nsl_pcapng;
use nsl_amba.axi4_mm.all;
use nsl_data.bytestream.all;
use nsl_pcapng.ring_writer_priv.all;

-- AXI write engine of ring_writer.
--
-- Takes write descriptors in order.  A burst descriptor presents its
-- address and its data beats, taken from the beat fifo, together: the
-- address channel and the data channel do not wait on each other.  The
-- next descriptor is taken once both are done.
--
-- Every descriptor taken enters a response queue, in order.  A burst
-- leaves it on its write response, a marker leaves it as soon as it
-- reaches the head.  All writes use the same ID, so responses come in
-- order, and a commit leaving the queue means every write before it
-- completed.  The queue depth bounds the bursts in flight.
entity ring_writer_engine is
  generic(
    axi_config_c : nsl_amba.axi4_mm.config_t
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;

    axi_o : out nsl_amba.axi4_mm.master_t;
    axi_i : in nsl_amba.axi4_mm.slave_t;

    beat_i : in std_ulogic_vector(beat_width(2**axi_config_c.data_bus_width_l2)-1 downto 0);
    beat_valid_i : in std_ulogic;
    beat_ready_o : out std_ulogic;

    desc_i : in std_ulogic_vector(desc_width(axi_config_c.address_width)-1 downto 0);
    desc_valid_i : in std_ulogic;
    desc_ready_o : out std_ulogic;

    commit_o : out commit_t;
    retired_o : out unsigned(7 downto 0);
    bus_error_o : out std_ulogic
    );
end entity;

architecture beh of ring_writer_engine is

  constant bus_bytes_c : natural := 2**axi_config_c.data_bus_width_l2;
  constant queue_depth_l2_c : natural := 2;
  constant queue_depth_c : natural := 2**queue_depth_l2_c;

  type state_t is (
    ST_RESET,
    ST_IDLE,
    ST_BURST
    );

  type queue_t is array(0 to queue_depth_c-1) of desc_t;

  type regs_t is
  record
    state: state_t;
    desc: desc_t;
    aw_pending: boolean;
    w_pending: boolean;
    w_left: unsigned(7 downto 0);

    queue: queue_t;
    q_rd: unsigned(queue_depth_l2_c-1 downto 0);
    q_wr: unsigned(queue_depth_l2_c-1 downto 0);
    q_count: natural range 0 to queue_depth_c;

    commit: commit_t;
    retired: unsigned(7 downto 0);
    bus_error: std_ulogic;
  end record;

  signal r, rin: regs_t;

  function can_take(r : regs_t) return boolean is
  begin
    return r.state = ST_IDLE and r.q_count < queue_depth_c;
  end function;

  function head(r : regs_t) return desc_t is
  begin
    return r.queue(to_integer(r.q_rd));
  end function;

  function b_ready(r : regs_t) return boolean is
  begin
    return r.q_count /= 0 and head(r).burst;
  end function;

begin

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;

    if reset_n_i = '0' then
      r.state <= ST_RESET;
      r.q_count <= 0;
      r.q_rd <= (others => '0');
      r.q_wr <= (others => '0');
      r.commit.valid <= false;
      r.retired <= (others => '0');
      r.bus_error <= '0';
    end if;
  end process;

  transition: process(r, axi_i, beat_valid_i, desc_i, desc_valid_i) is
    variable take, retire, w_beat : boolean;
    variable d, h : desc_t;
  begin
    rin <= r;

    d := desc_unpack(desc_i, axi_config_c.address_width);
    h := head(r);
    take := can_take(r) and desc_valid_i = '1';
    retire := r.q_count /= 0 and (not h.burst or is_valid(axi_config_c, axi_i.b));
    w_beat := r.state = ST_BURST and r.w_pending
              and beat_valid_i = '1' and is_ready(axi_config_c, axi_i.w);

    rin.commit.valid <= false;
    rin.bus_error <= '0';

    if take then
      rin.queue(to_integer(r.q_wr)) <= d;
      rin.q_wr <= r.q_wr + 1;
    end if;

    if retire then
      rin.q_rd <= r.q_rd + 1;
      rin.retired <= r.retired + 1;
      rin.commit.valid <= h.commit;
      rin.commit.epb <= h.epb;
      rin.commit.cut <= h.cut;
      rin.commit.track <= h.track;
      rin.commit.ptr <= h.ptr;
      if h.burst and resp(axi_config_c, axi_i.b) /= RESP_OKAY then
        rin.bus_error <= '1';
      end if;
    end if;

    if take and not retire then
      rin.q_count <= r.q_count + 1;
    elsif retire and not take then
      rin.q_count <= r.q_count - 1;
    end if;

    case r.state is
      when ST_RESET =>
        rin.state <= ST_IDLE;

      when ST_IDLE =>
        if take and d.burst then
          rin.desc <= d;
          rin.aw_pending <= true;
          rin.w_pending <= true;
          rin.w_left <= d.len_m1;
          rin.state <= ST_BURST;
        end if;

      when ST_BURST =>
        if r.aw_pending and is_ready(axi_config_c, axi_i.aw) then
          rin.aw_pending <= false;
        end if;
        if w_beat then
          rin.w_left <= r.w_left - 1;
          if r.w_left = 0 then
            rin.w_pending <= false;
          end if;
        end if;
        if (not r.aw_pending or is_ready(axi_config_c, axi_i.aw))
          and (not r.w_pending or (w_beat and r.w_left = 0)) then
          rin.state <= ST_IDLE;
        end if;
    end case;
  end process;

  moore: process(r) is
  begin
    axi_o.aw <= address_defaults(axi_config_c);
    if r.state = ST_BURST and r.aw_pending then
      axi_o.aw <= address(axi_config_c,
                          addr => r.desc.addr(axi_config_c.address_width-1 downto 0),
                          len_m1 => r.desc.len_m1(axi_config_c.len_width-1 downto 0),
                          size_l2 => to_unsigned(axi_config_c.data_bus_width_l2, 3),
                          burst => BURST_INCR,
                          valid => true);
    end if;

    axi_o.b <= accept(axi_config_c, b_ready(r));
    axi_o.ar <= address_defaults(axi_config_c);
    axi_o.r <= accept(axi_config_c, false);

    desc_ready_o <= '0';
    if can_take(r) then
      desc_ready_o <= '1';
    end if;

    commit_o <= r.commit;
    retired_o <= r.retired;
    bus_error_o <= r.bus_error;
  end process;

  mealy: process(r, beat_i, beat_valid_i, axi_i) is
    variable active : boolean;
  begin
    active := r.state = ST_BURST and r.w_pending;

    axi_o.w <= write_data(axi_config_c,
                          bytes => beat_data(beat_i, bus_bytes_c),
                          strb => beat_strb(beat_i, bus_bytes_c),
                          last => r.w_left = 0,
                          valid => active and beat_valid_i = '1');

    beat_ready_o <= '0';
    if active and is_ready(axi_config_c, axi_i.w) then
      beat_ready_o <= '1';
    end if;
  end process;

end architecture;
