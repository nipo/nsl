-- AXI4-MM decoupler bench.
--
-- A region with a slave port and a master port, decoupled at random
-- times by decoupler_sequencer, as a driver would:
--
-- * Slave port (MM_ERROR): a static master does writes and reads with
--   bursts, IDs, write data sent ahead of its address, several in
--   flight, and stalls on responses, into a RAM in the region. Every
--   response is checked: matching the request, OKAY with the right data
--   while coupled, SLVERR with zero data only while the gate is closed.
--
-- * Master port (MM_HOLD): two memory testers with different seeds
--   take turns in the region (one per region reset, as RMs would),
--   writing a static RAM and reading it back. A run completed checks
--   that every write landed.
--
-- On both sides of every gate: a request shown stays until taken, and
-- when a gate is closed, or the region reset, no transaction is open.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

library nsl_amba, nsl_isolation, nsl_data, nsl_logic;
use nsl_amba.axi4_mm.all;
use nsl_isolation.decoupler.all;
use nsl_data.bytestream.all;
use nsl_logic.bool.all;

entity mm_bench is
  generic(
    name_c : string;
    lite_c : boolean;
    -- Probability for a request to be withdrawn early
    cancel_c : real;
    -- Probability for the static master to stall a response cycle
    stall_c : real;
    transaction_count_c : positive
    );
  port(
    clock_i : in std_ulogic;
    done_o : out std_ulogic
    );
end entity;

architecture beh of mm_bench is

  function cfg_f(lite : boolean) return config_t is
  begin
    if lite then
      return config(address_width => 16, data_bus_width => 32);
    end if;
    return config(address_width => 16, data_bus_width => 32,
                  id_width => 2, max_length => 16, burst => true);
  end function;

  constant cfg_c : config_t := cfg_f(lite_c);
  constant n_c : integer := transaction_count_c;
  constant outstanding_c : integer := 6;

  function max_len_f return integer is
  begin
    if lite_c then return 1; end if;
    return 16;
  end function;

  -- Write k: one 64-byte block each
  function w_len(k : integer) return integer is
  begin
    return (k * 7 + k / 3) mod max_len_f;
  end function;
  function w_data(k, beat : integer) return unsigned is
  begin
    return to_unsigned((k * 4099 + beat * 131 + 7) mod 2**30, 32);
  end function;
  function id_of(n : integer) return std_ulogic_vector is
  begin
    return std_ulogic_vector(to_unsigned(n mod 4, cfg_c.id_width));
  end function;

  type int_array is array (natural range <>) of integer;

  function slave_idle return slave_t is
  begin
    return slave_t'(aw => accept(cfg_c, false), w => accept(cfg_c, false),
                    b => write_response_defaults(cfg_c),
                    ar => accept(cfg_c, false),
                    r => read_data_defaults(cfg_c));
  end function;

  signal reset_n_s : std_ulogic := '0';

  -- Sequencer
  signal decouple_s, decoupled_s, region_reset_n_s : std_ulogic;
  signal decouple_in_s, decouple_out_s : std_ulogic;
  signal closed_in_s, closed_out_s : std_ulogic_vector(0 downto 0);
  signal no_ack_s : std_ulogic_vector(-1 downto 0);

  -- Static master to the region slave
  signal sm_aw, sm_ar : address_t;
  signal sm_w : write_data_t;
  signal sm_b, sm_r : handshake_t;
  signal sm_m, rs_m : master_t;
  signal sm_s, rs_s : slave_t;

  -- Region masters to the static slave
  signal sel_s : std_ulogic := '0';
  signal ta_m, tb_m, rm_m, st_m : master_t;
  signal ta_s, tb_s, rm_s, st_s : slave_t;
  signal ta_reset_n_s, tb_reset_n_s : std_ulogic;
  signal ta_done_s, tb_done_s : std_ulogic;
  signal ta_err_s, tb_err_s : unsigned(31 downto 0);

  -- Static master progress, each written by one process
  signal aw_shown, aw_sent, w_shown, w_sent, b_count, ar_sent, r_count : integer := 0;
  signal latest_ok : integer := -1;
  signal rd_k, rd_len : int_array(0 to n_c - 1) := (others => 0);
  signal b_err, r_err, w_ahead, data_first : integer := 0;
  signal master_done, requests_done : boolean := false;
  signal swaps, cancels, runs : integer := 0;

begin

  reset: process
  begin
    reset_n_s <= '0';
    for i in 1 to 5 loop
      wait until rising_edge(clock_i);
    end loop;
    reset_n_s <= '1';
    wait;
  end process;

  sequencer: nsl_isolation.decoupler.decoupler_sequencer
    generic map(
      cycle_count_c => 2,
      in_count_c => 1,
      out_count_c => 1,
      ack_count_c => 0
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_s,
      decouple_i => decouple_s,
      decoupled_o => decoupled_s,
      region_reset_n_o => region_reset_n_s,
      ack_i => no_ack_s,
      decouple_in_o => decouple_in_s,
      closed_in_i => closed_in_s,
      decouple_out_o => decouple_out_s,
      closed_out_i => closed_out_s
      );

  -- Slave port: requests go in, closes in the input step
  in_gate: nsl_isolation.decoupler.axi4_mm_decoupler
    generic map(
      config_c => cfg_c,
      policy_c => MM_ERROR
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_s,
      decouple_i => decouple_in_s,
      closed_o => closed_in_s(0),
      in_i => sm_m,
      in_o => sm_s,
      out_o => rs_m,
      out_i => rs_s
      );

  region_ram: nsl_amba.ram.axi4_mm_ram
    generic map(
      config_c => cfg_c,
      byte_size_l2_c => 15
      )
    port map(
      clock_i => clock_i,
      reset_n_i => region_reset_n_s,
      axi_i => rs_m,
      axi_o => rs_s
      );

  -- Master port: requests go out, closes in the output step
  out_gate: nsl_isolation.decoupler.axi4_mm_decoupler
    generic map(
      config_c => cfg_c,
      policy_c => MM_HOLD
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_s,
      decouple_i => decouple_out_s,
      closed_o => closed_out_s(0),
      in_i => rm_m,
      in_o => rm_s,
      out_o => st_m,
      out_i => st_s
      );

  static_ram: nsl_amba.ram.axi4_mm_ram
    generic map(
      config_c => cfg_c,
      byte_size_l2_c => 12
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_s,
      axi_i => st_m,
      axi_o => st_s
      );

  -- Two RMs taking turns, swapped while the region is in reset
  swap: process(clock_i)
    variable was_reset : boolean := false;
  begin
    if rising_edge(clock_i) then
      if region_reset_n_s = '0' and not was_reset and reset_n_s = '1' then
        sel_s <= not sel_s;
      end if;
      was_reset := region_reset_n_s = '0';
    end if;
  end process;

  ta_reset_n_s <= region_reset_n_s when sel_s = '0' else '0';
  tb_reset_n_s <= region_reset_n_s when sel_s = '1' else '0';
  rm_m <= ta_m when sel_s = '0' else tb_m;
  ta_s <= rm_s when sel_s = '0' else slave_idle;
  tb_s <= rm_s when sel_s = '1' else slave_idle;

  tester_a: nsl_amba.mm_traffic.axi4_mm_memory_tester
    generic map(
      config_c => cfg_c,
      region_byte_l2_c => 9 - boolean'pos(lite_c),
      burst_length_c => (max_len_f + 1) / 2,
      seed_c => 1,
      outstanding_c => 4
      )
    port map(
      clock_i => clock_i,
      reset_n_i => ta_reset_n_s,
      start_i => '1',
      axi_o => ta_m,
      axi_i => ta_s,
      done_o => ta_done_s,
      error_count_o => ta_err_s
      );

  tester_b: nsl_amba.mm_traffic.axi4_mm_memory_tester
    generic map(
      config_c => cfg_c,
      region_byte_l2_c => 9 - boolean'pos(lite_c),
      burst_length_c => (max_len_f + 1) / 2,
      seed_c => 2,
      outstanding_c => 4
      )
    port map(
      clock_i => clock_i,
      reset_n_i => tb_reset_n_s,
      start_i => '1',
      axi_o => tb_m,
      axi_i => tb_s,
      done_o => tb_done_s,
      error_count_o => tb_err_s
      );

  sm_m <= master_t'(aw => sm_aw, w => sm_w, b => sm_b, ar => sm_ar, r => sm_r);

  -- Static master: write addresses
  aw_proc: process
    variable s1, s2 : positive := 3;
    variable u : real;
  begin
    sm_aw <= address_defaults(cfg_c);
    wait until reset_n_s = '1';
    for k in 0 to n_c - 1 loop
      uniform(s1, s2, u);
      for i in 1 to integer(u * 6.0) loop
        wait until rising_edge(clock_i);
      end loop;
      while k - b_count >= outstanding_c loop
        wait until rising_edge(clock_i);
      end loop;
      if not lite_c and k mod 4 = 2 then
        -- Data first: the address follows a while after the data is
        -- shown (not after it is taken, which AXI forbids waiting for)
        while w_shown <= k loop
          wait until rising_edge(clock_i);
        end loop;
        for i in 1 to 12 loop
          wait until rising_edge(clock_i);
        end loop;
        data_first <= data_first + 1;
      end if;
      sm_aw <= address(cfg_c, id => id_of(k), addr => to_unsigned(k * 64, 16),
                       len_m1 => to_unsigned(w_len(k), cfg_c.len_width));
      aw_shown <= k + 1;
      loop
        wait until rising_edge(clock_i);
        exit when sm_s.aw.ready = '1';
      end loop;
      aw_sent <= k + 1;
      sm_aw <= address_defaults(cfg_c);
    end loop;
    wait;
  end process;

  -- Static master: write data, up to one write ahead of its address
  w_proc: process
    variable s1, s2 : positive := 5;
    variable u : real;
  begin
    sm_w <= write_data_defaults(cfg_c);
    wait until reset_n_s = '1';
    for k in 0 to n_c - 1 loop
      while k > aw_sent loop
        wait until rising_edge(clock_i);
      end loop;
      if k mod 4 = 3 then
        -- Address first: the data follows a while after it is shown
        while aw_shown <= k loop
          wait until rising_edge(clock_i);
        end loop;
        for i in 1 to 12 loop
          wait until rising_edge(clock_i);
        end loop;
      end if;
      for beat in 0 to w_len(k) loop
        uniform(s1, s2, u);
        for i in 1 to integer(u * 2.0) loop
          wait until rising_edge(clock_i);
        end loop;
        sm_w <= write_data(cfg_c, value => w_data(k, beat), strb => "1111",
                           last => beat = w_len(k));
        if beat = 0 then
          w_shown <= k + 1;
        end if;
        loop
          wait until rising_edge(clock_i);
          exit when sm_s.w.ready = '1';
        end loop;
        sm_w <= write_data_defaults(cfg_c);
      end loop;
      if aw_sent <= k then
        -- Every beat taken before the address
        w_ahead <= w_ahead + 1;
      end if;
      w_sent <= k + 1;
    end loop;
    wait;
  end process;

  -- Static master: write responses, in order
  b_proc: process
    variable s1, s2 : positive := 7;
    variable u : real;
    variable k : integer := 0;
  begin
    sm_b <= accept(cfg_c, false);
    wait until reset_n_s = '1';
    while k < n_c loop
      wait until rising_edge(clock_i);
      if sm_s.b.valid = '1' and sm_b.ready = '1' then
        assert k < aw_sent and k < w_sent
          report name_c & ": write response " & integer'image(k) & " before its request"
          severity failure;
        assert id(cfg_c, sm_s.b) = id_of(k)
          report name_c & ": write response " & integer'image(k) & " with a wrong ID"
          severity failure;
        if resp(cfg_c, sm_s.b) = RESP_OKAY then
          latest_ok <= k;
        else
          assert resp(cfg_c, sm_s.b) = RESP_SLVERR
            report name_c & ": write response " & to_string(resp(cfg_c, sm_s.b))
            severity failure;
          assert closed_in_s(0) = '1'
            report name_c & ": write error while the gate is not closed"
            severity failure;
          b_err <= b_err + 1;
        end if;
        k := k + 1;
        b_count <= k;
      end if;
      uniform(s1, s2, u);
      sm_b <= accept(cfg_c, u >= stall_c);
    end loop;
    sm_b <= accept(cfg_c, false);
    wait;
  end process;

  -- Static master: read addresses, of blocks written OKAY
  ar_proc: process
    variable s1, s2 : positive := 11;
    variable u : real;
    variable k, len : integer;
  begin
    sm_ar <= address_defaults(cfg_c);
    wait until reset_n_s = '1';
    for j in 0 to n_c - 1 loop
      uniform(s1, s2, u);
      for i in 1 to integer(u * 6.0) loop
        wait until rising_edge(clock_i);
      end loop;
      while j - r_count >= outstanding_c or latest_ok < 0 loop
        wait until rising_edge(clock_i);
      end loop;
      k := latest_ok;
      len := (j * 5) mod (w_len(k) + 1);
      rd_k(j) <= k;
      rd_len(j) <= len;
      sm_ar <= address(cfg_c, id => id_of(j * 3), addr => to_unsigned(k * 64, 16),
                       len_m1 => to_unsigned(len, cfg_c.len_width));
      loop
        wait until rising_edge(clock_i);
        exit when sm_s.ar.ready = '1';
      end loop;
      ar_sent <= j + 1;
      sm_ar <= address_defaults(cfg_c);
    end loop;
    wait;
  end process;

  -- Static master: read data, in order
  r_proc: process
    variable s1, s2 : positive := 13;
    variable u : real;
    variable j, beat : integer := 0;
  begin
    sm_r <= accept(cfg_c, false);
    wait until reset_n_s = '1';
    while j < n_c loop
      wait until rising_edge(clock_i);
      if sm_s.r.valid = '1' and sm_r.ready = '1' then
        assert j < ar_sent
          report name_c & ": read data " & integer'image(j) & " before its request"
          severity failure;
        assert id(cfg_c, sm_s.r) = id_of(j * 3)
          report name_c & ": read data " & integer'image(j) & " with a wrong ID"
          severity failure;
        if resp(cfg_c, sm_s.r) = RESP_OKAY then
          assert value(cfg_c, sm_s.r) = w_data(rd_k(j), beat)
            report name_c & ": read " & integer'image(j) & " beat " & integer'image(beat)
            & " of block " & integer'image(rd_k(j)) & " wrong"
            severity failure;
        else
          assert resp(cfg_c, sm_s.r) = RESP_SLVERR
            report name_c & ": read response " & to_string(resp(cfg_c, sm_s.r))
            severity failure;
          assert value(cfg_c, sm_s.r) = 0
            report name_c & ": read error with data" severity failure;
          assert closed_in_s(0) = '1'
            report name_c & ": read error while the gate is not closed"
            severity failure;
          if beat = 0 then
            r_err <= r_err + 1;
          end if;
        end if;
        assert is_last(cfg_c, sm_s.r) = (beat = rd_len(j))
          report name_c & ": read " & integer'image(j) & " last at beat "
          & integer'image(beat) & ", length " & integer'image(rd_len(j) + 1)
          severity failure;
        if beat = rd_len(j) then
          beat := 0;
          j := j + 1;
          r_count <= j;
        else
          beat := beat + 1;
        end if;
      end if;
      uniform(s1, s2, u);
      sm_r <= accept(cfg_c, u >= stall_c);
    end loop;
    sm_r <= accept(cfg_c, false);
    wait;
  end process;

  master_done <= b_count = n_c and r_count = n_c;

  -- Decoupling requests, as a driver: sometimes withdrawn early, and
  -- withdrawn after a timeout
  requests: process
    variable s1, s2 : positive := 17;
    variable u : real;
    variable t : integer;
  begin
    decouple_s <= '0';
    wait until reset_n_s = '1';
    while not master_done or swaps < 8 loop
      uniform(s1, s2, u);
      for i in 1 to 30 + integer(u * 500.0) loop
        wait until rising_edge(clock_i);
      end loop;
      decouple_s <= '1';
      uniform(s1, s2, u);
      if u < cancel_c then
        uniform(s1, s2, u);
        for i in 0 to integer(u * 20.0) loop
          wait until rising_edge(clock_i);
        end loop;
      else
        t := 0;
        while decoupled_s = '0' and t < 20000 loop
          wait until rising_edge(clock_i);
          t := t + 1;
        end loop;
        assert decoupled_s = '1'
          report name_c & ": decoupling stuck" severity failure;
      end if;
      if decoupled_s = '0' then
        cancels <= cancels + 1;
        decouple_s <= '0';
        wait until rising_edge(clock_i);
      else
        -- Decoupled: requests to the slave port get errors meanwhile
        uniform(s1, s2, u);
        for i in 0 to integer(u * 300.0) loop
          wait until rising_edge(clock_i);
        end loop;
        decouple_s <= '0';
        wait until rising_edge(clock_i) and decoupled_s = '0';
        swaps <= swaps + 1;
      end if;
    end loop;
    requests_done <= true;
    wait;
  end process;

  -- No transaction open across a closed gate or a region reset, and a
  -- request shown stays until taken, on both sides of both gates
  monitor: process(clock_i)
    type counts_t is array (0 to 4) of integer; -- aw, w last, b, ar, r last
    variable rs, st : counts_t := (others => 0);
    variable p_rs_m, p_st_m, p_sm_m : master_t;
    variable p_rs_s, p_st_s, p_sm_s : slave_t;

    procedure count(variable c : inout counts_t; m : master_t; s : slave_t) is
    begin
      if is_valid(cfg_c, m.aw) and is_ready(cfg_c, s.aw) then c(0) := c(0) + 1; end if;
      if is_valid(cfg_c, m.w) and is_ready(cfg_c, s.w) and is_last(cfg_c, m.w) then
        c(1) := c(1) + 1;
      end if;
      if is_valid(cfg_c, s.b) and is_ready(cfg_c, m.b) then c(2) := c(2) + 1; end if;
      if is_valid(cfg_c, m.ar) and is_ready(cfg_c, s.ar) then c(3) := c(3) + 1; end if;
      if is_valid(cfg_c, s.r) and is_ready(cfg_c, m.r) and is_last(cfg_c, s.r) then
        c(4) := c(4) + 1;
      end if;
    end procedure;

    procedure idle(what : string; c : counts_t) is
    begin
      assert c(0) = c(1) and c(1) = c(2) and c(3) = c(4)
        report name_c & ": " & what & ": transaction open (aw " & integer'image(c(0))
        & ", w " & integer'image(c(1)) & ", b " & integer'image(c(2))
        & ", ar " & integer'image(c(3)) & ", r " & integer'image(c(4)) & ")"
        severity failure;
    end procedure;

    procedure stable(what : string; pm, m : master_t; ps, s : slave_t;
                     requests, responses : boolean) is
    begin
      if requests then
        assert not (is_valid(cfg_c, pm.aw) and not is_ready(cfg_c, ps.aw))
          or (is_valid(cfg_c, m.aw)
              and vector_pack(cfg_c, m.aw) = vector_pack(cfg_c, pm.aw))
          report name_c & ": " & what & ": write address withdrawn or changed" severity failure;
        assert not (is_valid(cfg_c, pm.w) and not is_ready(cfg_c, ps.w))
          or (is_valid(cfg_c, m.w)
              and vector_pack(cfg_c, m.w) = vector_pack(cfg_c, pm.w))
          report name_c & ": " & what & ": write data withdrawn or changed" severity failure;
        assert not (is_valid(cfg_c, pm.ar) and not is_ready(cfg_c, ps.ar))
          or (is_valid(cfg_c, m.ar)
              and vector_pack(cfg_c, m.ar) = vector_pack(cfg_c, pm.ar))
          report name_c & ": " & what & ": read address withdrawn or changed" severity failure;
      end if;
      if responses then
        assert not (is_valid(cfg_c, ps.b) and not is_ready(cfg_c, pm.b))
          or (is_valid(cfg_c, s.b)
              and vector_pack(cfg_c, s.b) = vector_pack(cfg_c, ps.b))
          report name_c & ": " & what & ": write response withdrawn or changed" severity failure;
        assert not (is_valid(cfg_c, ps.r) and not is_ready(cfg_c, pm.r))
          or (is_valid(cfg_c, s.r)
              and vector_pack(cfg_c, s.r) = vector_pack(cfg_c, ps.r))
          report name_c & ": " & what & ": read data withdrawn or changed" severity failure;
      end if;
    end procedure;
  begin
    if rising_edge(clock_i) and reset_n_s = '1' then
      stable("region slave port", p_rs_m, rs_m, p_rs_s, rs_s, true, region_reset_n_s = '1');
      stable("static slave", p_st_m, st_m, p_st_s, st_s, true, true);
      stable("static master", p_sm_m, sm_m, p_sm_s, sm_s, false, true);

      if closed_in_s(0) = '1' then
        assert rs_m.aw.valid = '0' and rs_m.w.valid = '0' and rs_m.ar.valid = '0'
          report name_c & ": request into the region while closed" severity failure;
      end if;
      if closed_out_s(0) = '1' then
        assert st_m.aw.valid = '0' and st_m.w.valid = '0' and st_m.ar.valid = '0'
          report name_c & ": request out of the region while closed" severity failure;
      end if;

      count(rs, rs_m, rs_s);
      count(st, st_m, st_s);
      if region_reset_n_s = '0' then
        idle("region slave port in reset", rs);
        idle("static slave, region in reset", st);
      end if;
      if closed_in_s(0) = '1' then
        idle("region slave port closed", rs);
      end if;
      if closed_out_s(0) = '1' then
        idle("static slave, gate closed", st);
      end if;

      p_rs_m := rs_m; p_rs_s := rs_s;
      p_st_m := st_m; p_st_s := st_s;
      p_sm_m := sm_m; p_sm_s := sm_s;
    end if;
  end process;

  -- Region masters: a completed run read back everything it wrote
  runs_proc: process(clock_i)
    variable pa, pb : std_ulogic := '0';
  begin
    if rising_edge(clock_i) then
      if ta_done_s = '1' and pa = '0' then
        assert ta_err_s = 0
          report name_c & ": region master A read back " & integer'image(to_integer(ta_err_s))
          & " errors" severity failure;
        runs <= runs + 1;
      end if;
      if tb_done_s = '1' and pb = '0' then
        assert tb_err_s = 0
          report name_c & ": region master B read back " & integer'image(to_integer(tb_err_s))
          & " errors" severity failure;
        runs <= runs + 1;
      end if;
      pa := ta_done_s;
      pb := tb_done_s;
    end if;
  end process;

  finish: process
  begin
    done_o <= '0';
    wait until requests_done;
    wait until rising_edge(clock_i);
    report name_c & ": " & integer'image(swaps) & " decouplings, "
      & integer'image(cancels) & " cancelled, "
      & integer'image(b_err) & " writes and " & integer'image(r_err)
      & " reads answered with errors, " & integer'image(data_first)
      & " writes with data shown first, " & integer'image(w_ahead)
      & " with data taken first, " & integer'image(runs) & " region master runs";
    assert swaps >= 8 report name_c & ": too few decouplings" severity failure;
    assert b_err > 0 and r_err > 0
      report name_c & ": error responses never exercised" severity failure;
    assert runs > 1 report name_c & ": region masters never completed" severity failure;
    assert lite_c or data_first > 0
      report name_c & ": write data never shown first" severity failure;
    done_o <= '1';
    wait;
  end process;

end architecture;
