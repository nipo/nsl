library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_data, nsl_logic, nsl_isolation;
use nsl_amba.axi4_mm.all;
use nsl_data.bytestream.all;
use nsl_logic.bool.all;
use nsl_isolation.decoupler.all;

entity axi4_mm_decoupler is
  generic(
    config_c : config_t;
    policy_c : mm_policy_t;
    max_outstanding_c : positive := 16
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;

    decouple_i : in std_ulogic;
    closed_o : out std_ulogic;

    -- From the master side
    in_i : in master_t;
    in_o : out slave_t;

    -- To the slave side
    out_o : out master_t;
    out_i : in slave_t
    );
end entity;

architecture beh of axi4_mm_decoupler is

  type state_t is (
    -- Transactions pass
    ST_OPEN,
    -- No new transaction, those started finish
    ST_DRAIN,
    -- Nothing passes: requests are answered with an error (MM_ERROR),
    -- or held (MM_HOLD)
    ST_CLOSED
    );

  -- Error responder, while closed
  type ew_state_t is (ST_EW_IDLE, ST_EW_DATA, ST_EW_RESP);
  type er_state_t is (ST_ER_IDLE, ST_ER_DATA);

  constant max_c : integer := max_outstanding_c;
  -- Counters get one step of slack each way: while inputs settle after
  -- a clock edge, a count may be stepped from a stale handshake. Settled
  -- values stay within -max_c to max_c.
  subtype pending_t is integer range -1 to max_c + 1;
  subtype owed_t is integer range -max_c - 1 to max_c + 1;

  type regs_t is
  record
    state : state_t;
    -- Writes with address passed, response not back yet
    aw_pending : pending_t;
    -- Write addresses passed minus write bursts completed: negative when
    -- data goes ahead of its address
    w_owed : owed_t;
    -- Inside a write burst
    w_mid : boolean;
    -- Reads with address passed, last data not back yet
    ar_pending : pending_t;
    -- A request shown when draining starts is kept until taken, as AXI
    -- wants
    aw_kept, w_kept, ar_kept : boolean;

    ew_state : ew_state_t;
    ew_id : std_ulogic_vector(config_c.id_width-1 downto 0);
    er_state : er_state_t;
    er_id : std_ulogic_vector(config_c.id_width-1 downto 0);
    er_left : unsigned(config_c.len_width-1 downto 0);
  end record;

  signal r, rin : regs_t;

  -- What may pass, from the state and counters
  signal aw_ok, w_ok, ar_ok : boolean;

  function idle_responder(r : regs_t) return boolean
  is
  begin
    return r.ew_state = ST_EW_IDLE and r.er_state = ST_ER_IDLE;
  end function;

begin

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;
    if reset_n_i = '0' then
      r.state <= ST_CLOSED;
      r.aw_pending <= 0;
      r.w_owed <= 0;
      r.w_mid <= false;
      r.ar_pending <= 0;
      r.aw_kept <= false;
      r.w_kept <= false;
      r.ar_kept <= false;
      r.ew_state <= ST_EW_IDLE;
      r.er_state <= ST_ER_IDLE;
    end if;
  end process;

  permissions: process(r) is
  begin
    aw_ok <= false;
    w_ok <= false;
    ar_ok <= false;

    case r.state is
      when ST_OPEN =>
        aw_ok <= r.aw_pending < max_c and r.w_owed < max_c;
        w_ok <= r.w_mid or r.w_owed > -max_c;
        ar_ok <= r.ar_pending < max_c;

      when ST_DRAIN =>
        -- Only the address of data sent ahead (all of it, part of it,
        -- or its first beat kept), or an address kept
        aw_ok <= r.aw_kept
                 or (r.aw_pending < max_c
                     and (r.w_owed < 0 or (r.w_owed = 0 and (r.w_mid or r.w_kept))));
        -- Only data of an address passed or kept (a slave may wait for
        -- both before taking either), the rest of a burst, or a beat
        -- kept
        w_ok <= r.w_kept or r.w_mid or r.w_owed > 0 or (r.w_owed = 0 and r.aw_kept);
        ar_ok <= r.ar_kept;

      when ST_CLOSED =>
        null;
    end case;
  end process;

  transition: process(r, decouple_i, in_i, out_i, aw_ok, w_ok, ar_ok) is
    variable aw_pending, ar_pending : pending_t;
    variable w_owed : owed_t;
    variable w_mid : boolean;
  begin
    rin <= r;

    aw_pending := r.aw_pending;
    w_owed := r.w_owed;
    w_mid := r.w_mid;
    ar_pending := r.ar_pending;

    if r.state /= ST_CLOSED then
      if aw_ok and is_valid(config_c, in_i.aw) and is_ready(config_c, out_i.aw) then
        aw_pending := aw_pending + 1;
        w_owed := w_owed + 1;
      end if;
      if w_ok and is_valid(config_c, in_i.w) and is_ready(config_c, out_i.w) then
        if is_last(config_c, in_i.w) then
          w_owed := w_owed - 1;
          w_mid := false;
        else
          w_mid := true;
        end if;
      end if;
      if is_valid(config_c, out_i.b) and is_ready(config_c, in_i.b) then
        aw_pending := aw_pending - 1;
      end if;
      if ar_ok and is_valid(config_c, in_i.ar) and is_ready(config_c, out_i.ar) then
        ar_pending := ar_pending + 1;
      end if;
      if is_valid(config_c, out_i.r) and is_ready(config_c, in_i.r)
        and is_last(config_c, out_i.r) then
        ar_pending := ar_pending - 1;
      end if;
    end if;

    rin.aw_pending <= aw_pending;
    rin.w_owed <= w_owed;
    rin.w_mid <= w_mid;
    rin.ar_pending <= ar_pending;

    case r.state is
      when ST_OPEN =>
        if decouple_i = '1' then
          rin.state <= ST_DRAIN;
          -- Shown, not taken yet: kept until taken
          rin.aw_kept <= aw_ok and is_valid(config_c, in_i.aw)
                         and not is_ready(config_c, out_i.aw);
          rin.w_kept <= w_ok and is_valid(config_c, in_i.w)
                        and not is_ready(config_c, out_i.w);
          rin.ar_kept <= ar_ok and is_valid(config_c, in_i.ar)
                         and not is_ready(config_c, out_i.ar);
        end if;

      when ST_DRAIN =>
        if is_ready(config_c, out_i.aw) then
          rin.aw_kept <= false;
        end if;
        if is_ready(config_c, out_i.w) then
          rin.w_kept <= false;
        end if;
        if is_ready(config_c, out_i.ar) then
          rin.ar_kept <= false;
        end if;
        if decouple_i = '0' then
          -- Cancel: nothing was cut
          rin.state <= ST_OPEN;
          rin.aw_kept <= false;
          rin.w_kept <= false;
          rin.ar_kept <= false;
        elsif not (r.aw_kept or r.w_kept or r.ar_kept) and aw_pending = 0 and w_owed = 0 and not w_mid and ar_pending = 0 then
          rin.state <= ST_CLOSED;
        end if;

      when ST_CLOSED =>
        -- Open between error responses only
        if decouple_i = '0' and idle_responder(r) then
          rin.state <= ST_OPEN;
        end if;
    end case;

    -- Error responder: takes new requests while closed and still asked
    -- to, so that it gets idle for opening
    if policy_c = MM_ERROR and r.state = ST_CLOSED then
      case r.ew_state is
        when ST_EW_IDLE =>
          if decouple_i = '1' and is_valid(config_c, in_i.aw) then
            rin.ew_state <= ST_EW_DATA;
            rin.ew_id <= id(config_c, in_i.aw);
          end if;
        when ST_EW_DATA =>
          if is_valid(config_c, in_i.w) and is_last(config_c, in_i.w) then
            rin.ew_state <= ST_EW_RESP;
          end if;
        when ST_EW_RESP =>
          if is_ready(config_c, in_i.b) then
            rin.ew_state <= ST_EW_IDLE;
          end if;
      end case;

      case r.er_state is
        when ST_ER_IDLE =>
          if decouple_i = '1' and is_valid(config_c, in_i.ar) then
            rin.er_state <= ST_ER_DATA;
            rin.er_id <= id(config_c, in_i.ar);
            rin.er_left <= length_m1(config_c, in_i.ar, config_c.len_width);
          end if;
        when ST_ER_DATA =>
          if is_ready(config_c, in_i.r) then
            if config_c.len_width = 0 or r.er_left = 0 then
              rin.er_state <= ST_ER_IDLE;
            else
              rin.er_left <= r.er_left - 1;
            end if;
          end if;
      end case;
    end if;
  end process;

  moore: process(r, decouple_i, in_i, out_i, aw_ok, w_ok, ar_ok) is
    constant zero_c : byte_string(0 to 2**config_c.data_bus_width_l2 - 1) := (others => x"00");
  begin
    -- Through the gate, permissions applied
    out_o <= in_i;
    out_o.aw.valid <= to_logic(aw_ok and is_valid(config_c, in_i.aw));
    out_o.w.valid <= to_logic(w_ok and is_valid(config_c, in_i.w));
    out_o.ar.valid <= to_logic(ar_ok and is_valid(config_c, in_i.ar));
    in_o <= out_i;
    in_o.aw <= accept(config_c, aw_ok and is_ready(config_c, out_i.aw));
    in_o.w <= accept(config_c, w_ok and is_ready(config_c, out_i.w));
    in_o.ar <= accept(config_c, ar_ok and is_ready(config_c, out_i.ar));

    if r.state = ST_CLOSED then
      -- Nothing to the slave side, nothing taken from it
      out_o.b <= accept(config_c, false);
      out_o.r <= accept(config_c, false);
      in_o.b <= write_response_defaults(config_c);
      in_o.r <= read_data_defaults(config_c);

      if policy_c = MM_ERROR then
        case r.ew_state is
          when ST_EW_IDLE =>
            in_o.aw <= accept(config_c, decouple_i = '1');
          when ST_EW_DATA =>
            in_o.w <= accept(config_c, true);
          when ST_EW_RESP =>
            in_o.b <= write_response(config_c, id => r.ew_id, resp => RESP_SLVERR,
                                     valid => true);
        end case;

        case r.er_state is
          when ST_ER_IDLE =>
            in_o.ar <= accept(config_c, decouple_i = '1');
          when ST_ER_DATA =>
            in_o.r <= read_data(config_c, id => r.er_id, bytes => zero_c,
                                resp => RESP_SLVERR,
                                last => config_c.len_width = 0 or r.er_left = 0,
                                valid => true);
        end case;
      end if;
    end if;

    closed_o <= to_logic(r.state = ST_CLOSED);
  end process;

end architecture;
