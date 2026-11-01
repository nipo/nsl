library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_pcapng;
use nsl_pcapng.ring.all;
use nsl_pcapng.ring_writer_priv.all;

-- APB register file of ring_writer, see nsl_pcapng.ring for the map.
--
-- Holds the software-visible configuration and the committed and cut
-- pointers, updated by commits from the AXI engine, and counts
-- frontend events.  Every access completes without wait state.
entity ring_writer_registers is
  generic(
    apb_config_c : nsl_amba.apb.config_t;
    axi_config_c : nsl_amba.axi4_mm.config_t;
    track_count_c : positive;
    alignment_l2_c : natural
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;

    apb_i : in nsl_amba.apb.master_t;
    apb_o : out nsl_amba.apb.slave_t;
    irq_o : out std_ulogic;

    enable_o : out std_ulogic;
    start_o : out std_ulogic;
    config_o : out track_config_vector(0 to track_count_c-1);

    status_i : in track_status_vector(0 to track_count_c-1);
    event_i : in event_t;
    frontend_idle_i : in std_ulogic;
    pushed_i : in unsigned(7 downto 0);
    commit_i : in commit_t;
    retired_i : in unsigned(7 downto 0);
    bus_error_i : in std_ulogic
    );
end entity;

architecture beh of ring_writer_registers is

  constant reg_count_l2_c : natural := 10;
  subtype reg_no_t is integer range 0 to 2**reg_count_l2_c-1;
  subtype word_t is unsigned(31 downto 0);

  function min(a, b : natural) return natural is
  begin
    if a < b then
      return a;
    end if;
    return b;
  end function;

  constant size_l2_max_c : natural := min(31, axi_config_c.address_width);

  type track_regs_t is
  record
    base: addr_t;
    size_l2: natural range 0 to 31;
    drop_policy: boolean;
    committed: ptr_t;
    release: ptr_t;
    cut_request: boolean;
    cut_done: boolean;
    cut_pointer: ptr_t;
    record_count: word_t;
    abort_count: word_t;
    drop_count: word_t;
    -- Derived from the above, registered
    ring_mask: ptr_t;
    ptr_mask: ptr_t;
    limit: ptr_t;
  end record;

  type track_regs_vector is array(natural range <>) of track_regs_t;

  type regs_t is
  record
    enable: boolean;
    start: boolean;
    bus_error: boolean;
    pending: std_ulogic_vector(track_count_c-1 downto 0);
    mask: std_ulogic_vector(track_count_c-1 downto 0);
    stray_count: word_t;
    irq: std_ulogic;
    idle: boolean;
    t: track_regs_vector(0 to track_count_c-1);
  end record;

  signal r, rin: regs_t;

  signal reg_no_s : reg_no_t;
  signal w_value_s, r_value_s : unsigned(31 downto 0);
  signal w_strobe_s : std_ulogic;

  -- Track whose register block holds reg, or -1
  function reg_track(reg : reg_no_t) return integer is
    constant first_c : natural := ring_reg_track_base_c / 4;
    constant stride_c : natural := ring_reg_track_stride_c / 4;
  begin
    if reg < first_c then
      return -1;
    end if;
    if (reg - first_c) / stride_c < track_count_c then
      return (reg - first_c) / stride_c;
    end if;
    return -1;
  end function;

  function reg_offset(reg : reg_no_t) return natural is
    constant stride_c : natural := ring_reg_track_stride_c / 4;
  begin
    return (reg mod stride_c) * 4;
  end function;

  function low_mask(l2 : natural) return ptr_t is
    variable ret : ptr_t;
  begin
    for i in ret'range
    loop
      if i < l2 then
        ret(i) := '1';
      else
        ret(i) := '0';
      end if;
    end loop;
    return ret;
  end function;

  function clamp_size(v : word_t) return natural is
  begin
    if v < alignment_l2_c then
      return alignment_l2_c;
    elsif v > size_l2_max_c then
      return size_l2_max_c;
    end if;
    return to_integer(v(4 downto 0));
  end function;

  function bool_bit(b : boolean) return std_ulogic is
  begin
    if b then
      return '1';
    end if;
    return '0';
  end function;

begin

  assert apb_config_c.data_bus_width_l2 = 2
    report "ring_writer needs a 32-bit APB"
    severity failure;

  assert apb_config_c.address_width >= 12
    report "ring_writer needs 12 bits of APB address"
    severity failure;

  assert track_count_c <= max_track_count_c
    report "ring_writer supports up to 32 tracks"
    severity failure;

  regmap: nsl_amba.apb.apb_regmap
    generic map(
      config_c => apb_config_c,
      reg_count_l2_c => reg_count_l2_c
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_i,

      apb_i => apb_i,
      apb_o => apb_o,

      reg_no_o => reg_no_s,
      w_value_o => w_value_s,
      w_strobe_o => w_strobe_s,
      r_value_i => r_value_s,
      r_strobe_o => open
      );

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;

    if reset_n_i = '0' then
      r.enable <= false;
      r.start <= false;
      r.bus_error <= false;
      r.pending <= (others => '0');
      r.mask <= (others => '0');
      r.stray_count <= (others => '0');
      r.irq <= '0';
      r.idle <= false;
      for t in 0 to track_count_c-1
      loop
        r.t(t).base <= (others => '0');
        r.t(t).size_l2 <= alignment_l2_c;
        r.t(t).drop_policy <= false;
        r.t(t).committed <= (others => '0');
        r.t(t).release <= (others => '0');
        r.t(t).cut_request <= false;
        r.t(t).cut_done <= false;
        r.t(t).cut_pointer <= (others => '0');
        r.t(t).record_count <= (others => '0');
        r.t(t).abort_count <= (others => '0');
        r.t(t).drop_count <= (others => '0');
      end loop;
    end if;
  end process;

  transition: process(r, reg_no_s, w_value_s, w_strobe_s,
                      event_i, frontend_idle_i, pushed_i,
                      commit_i, retired_i, bus_error_i) is
    variable wt : integer;
    variable woff : natural;
    variable starting : boolean;
  begin
    rin <= r;

    wt := reg_track(reg_no_s);
    woff := reg_offset(reg_no_s);
    starting := w_strobe_s = '1' and reg_no_s = ring_reg_control_c / 4
                and w_value_s(0) = '1' and not r.enable;

    rin.start <= starting;
    rin.idle <= not r.enable and frontend_idle_i = '1' and pushed_i = retired_i;
    rin.irq <= '0';
    if (r.pending and r.mask) /= (r.pending'range => '0') then
      rin.irq <= '1';
    end if;

    for t in 0 to track_count_c-1
    loop
      rin.t(t).ring_mask <= low_mask(r.t(t).size_l2);
      rin.t(t).ptr_mask <= low_mask(r.t(t).size_l2)(30 downto 0) & '1';
      -- Adding the ring size modulo twice the ring size flips its bit
      rin.t(t).limit <= (r.t(t).release xor (r.t(t).ptr_mask xor r.t(t).ring_mask))
                        and r.t(t).ptr_mask;
    end loop;

    if w_strobe_s = '1' then
      if wt < 0 then
        case reg_no_s * 4 is
          when ring_reg_control_c =>
            rin.enable <= w_value_s(0) = '1';

          when ring_reg_status_c =>
            if w_value_s(1) = '1' then
              rin.bus_error <= false;
            end if;

          when ring_reg_irq_pending_c =>
            for t in 0 to track_count_c-1
            loop
              if w_value_s(t) = '1' then
                rin.pending(t) <= '0';
              end if;
            end loop;

          when ring_reg_irq_mask_c =>
            rin.mask <= std_ulogic_vector(w_value_s(track_count_c-1 downto 0));

          when others =>
            null;
        end case;
      else
        case woff is
          when ring_reg_base_low_c =>
            if not r.enable then
              rin.t(wt).base(31 downto 0) <= w_value_s;
            end if;

          when ring_reg_base_high_c =>
            if not r.enable then
              rin.t(wt).base(63 downto 32) <= w_value_s;
            end if;

          when ring_reg_size_l2_c =>
            if not r.enable then
              rin.t(wt).size_l2 <= clamp_size(w_value_s);
            end if;

          when ring_reg_policy_c =>
            rin.t(wt).drop_policy <= w_value_s(0) = '1';

          when ring_reg_release_c =>
            rin.t(wt).release <= w_value_s and r.t(wt).ptr_mask and not to_unsigned(3, 32);

          when ring_reg_cut_c =>
            if w_value_s(0) = '1' then
              rin.t(wt).cut_request <= true;
              rin.t(wt).cut_done <= false;
            end if;

          when others =>
            null;
        end case;
      end if;
    end if;

    -- Hardware updates take precedence over a simultaneous write
    if bus_error_i = '1' then
      rin.bus_error <= true;
    end if;

    if event_i.stray then
      rin.stray_count <= r.stray_count + 1;
    end if;
    if event_i.abort then
      rin.t(event_i.track).abort_count <= r.t(event_i.track).abort_count + 1;
    end if;
    if event_i.drop then
      rin.t(event_i.track).drop_count <= r.t(event_i.track).drop_count + 1;
    end if;

    if commit_i.valid then
      rin.t(commit_i.track).committed <= commit_i.ptr;
      rin.pending(commit_i.track) <= '1';
      if commit_i.epb then
        rin.t(commit_i.track).record_count <= r.t(commit_i.track).record_count + 1;
      end if;
      if commit_i.cut then
        rin.t(commit_i.track).cut_pointer <= commit_i.ptr;
        rin.t(commit_i.track).cut_done <= true;
        rin.t(commit_i.track).cut_request <= false;
      end if;
    end if;

    if starting then
      rin.bus_error <= false;
      rin.pending <= (others => '0');
      rin.stray_count <= (others => '0');
      for t in 0 to track_count_c-1
      loop
        rin.t(t).committed <= (others => '0');
        rin.t(t).release <= (others => '0');
        rin.t(t).cut_request <= false;
        rin.t(t).cut_done <= false;
        rin.t(t).cut_pointer <= (others => '0');
        rin.t(t).record_count <= (others => '0');
        rin.t(t).abort_count <= (others => '0');
        rin.t(t).drop_count <= (others => '0');
      end loop;
    end if;
  end process;

  moore: process(r) is
    variable base_mask : addr_t;
  begin
    for i in base_mask'range
    loop
      if i < alignment_l2_c or i >= axi_config_c.address_width then
        base_mask(i) := '0';
      else
        base_mask(i) := '1';
      end if;
    end loop;

    enable_o <= bool_bit(r.enable);
    start_o <= bool_bit(r.start);
    irq_o <= r.irq;

    for t in 0 to track_count_c-1
    loop
      config_o(t).base <= r.t(t).base and base_mask;
      config_o(t).ring_mask <= r.t(t).ring_mask;
      config_o(t).ptr_mask <= r.t(t).ptr_mask;
      config_o(t).limit <= r.t(t).limit;
      config_o(t).drop_policy <= r.t(t).drop_policy;
      config_o(t).cut_request <= r.t(t).cut_request;
    end loop;
  end process;

  read_mux: process(r, reg_no_s, status_i) is
    variable rt : integer;
    variable ret : word_t;
  begin
    rt := reg_track(reg_no_s);
    ret := (others => '0');

    if rt < 0 then
      case reg_no_s * 4 is
        when ring_reg_control_c =>
          ret(0) := bool_bit(r.enable);

        when ring_reg_status_c =>
          ret(0) := bool_bit(r.idle);
          ret(1) := bool_bit(r.bus_error);

        when ring_reg_irq_pending_c =>
          ret(track_count_c-1 downto 0) := unsigned(r.pending);

        when ring_reg_irq_mask_c =>
          ret(track_count_c-1 downto 0) := unsigned(r.mask);

        when ring_reg_stray_count_c =>
          ret := r.stray_count;

        when ring_reg_info_c =>
          ret(7 downto 0) := to_unsigned(track_count_c, 8);
          ret(15 downto 8) := to_unsigned(alignment_l2_c, 8);
          ret(19 downto 16) := to_unsigned(axi_config_c.data_bus_width_l2, 4);

        when others =>
          null;
      end case;
    else
      case reg_offset(reg_no_s) is
        when ring_reg_base_low_c =>
          ret := r.t(rt).base(31 downto 0);
        when ring_reg_base_high_c =>
          ret := r.t(rt).base(63 downto 32);
        when ring_reg_size_l2_c =>
          ret := to_unsigned(r.t(rt).size_l2, 32);
        when ring_reg_policy_c =>
          ret(0) := bool_bit(r.t(rt).drop_policy);
        when ring_reg_committed_c =>
          ret := r.t(rt).committed;
        when ring_reg_release_c =>
          ret := r.t(rt).release;
        when ring_reg_cut_c =>
          ret(0) := bool_bit(r.t(rt).cut_request);
          ret(1) := bool_bit(r.t(rt).cut_done);
        when ring_reg_cut_pointer_c =>
          ret := r.t(rt).cut_pointer;
        when ring_reg_track_status_c =>
          ret(0) := bool_bit(status_i(rt).is_open);
          ret(1) := bool_bit(status_i(rt).discard);
        when ring_reg_record_count_c =>
          ret := r.t(rt).record_count;
        when ring_reg_abort_count_c =>
          ret := r.t(rt).abort_count;
        when ring_reg_drop_count_c =>
          ret := r.t(rt).drop_count;
        when others =>
          null;
      end case;
    end if;

    r_value_s <= ret;
  end process;

end architecture;
