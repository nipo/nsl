library ieee;
use ieee.std_logic_1164.all;

library nsl_fixed_point;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;

entity q_stream_merger is
  generic(
    in_c : nsl_fixed_point.stream.q_stream_config_t;
    out_c : nsl_fixed_point.stream.q_stream_config_t;
    inputs_c : positive;
    depth_c : positive := 2
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;

    in_i : in nsl_fixed_point.stream.master_vector(0 to inputs_c - 1);
    in_o : out nsl_fixed_point.stream.slave_vector(0 to inputs_c - 1);

    out_o : out nsl_fixed_point.stream.master_t;
    out_i : in nsl_fixed_point.stream.slave_t := nsl_fixed_point.stream.accept(out_c, true)
    );
end entity;

architecture beh of q_stream_merger is

  constant lanes_c : positive := in_c.lanes;
  constant w_c : natural := in_c.lane_user;

  -- Beat d of input i at index (i * depth_c + d) * lanes_c, oldest at
  -- index 0
  subtype store_t is q_vector(0 to inputs_c * depth_c * lanes_c - 1);
  subtype sideband_t is std_ulogic_vector(inputs_c * depth_c * lanes_c * w_c - 1 downto 0);
  type count_vector is array (natural range <>) of natural range 0 to depth_c;

  type regs_t is
  record
    store : store_t;
    sideband : sideband_t;
    count : count_vector(0 to inputs_c - 1);
  end record;

  signal r, rin : regs_t;

  function all_stored(r : regs_t) return boolean is
  begin
    for i in r.count'range
    loop
      if r.count(i) = 0 then
        return false;
      end if;
    end loop;
    return true;
  end function;

  function popped(r : regs_t; out_ready : boolean) return boolean is
  begin
    return all_stored(r) and out_ready;
  end function;

  function can_push(r : regs_t; i : natural; out_ready : boolean) return boolean is
  begin
    return r.count(i) < depth_c or popped(r, out_ready);
  end function;

  -- Heads of all inputs as output lanes
  function heads(r : regs_t) return master_t is
    variable ins : master_vector(0 to inputs_c - 1);
  begin
    for i in ins'range
    loop
      ins(i) := transfer(in_c,
                         r.store(i * depth_c * lanes_c to i * depth_c * lanes_c + lanes_c - 1),
                         lane_users => r.sideband((i * depth_c * lanes_c + lanes_c) * w_c - 1
                                                  downto i * depth_c * lanes_c * w_c),
                         valid => all_stored(r));
    end loop;
    return merge_channels(in_c, ins, out_c);
  end function;

begin

  assert in_c.stream.has_ready or not out_c.stream.has_ready
    report "q_stream_merger: an input stream without ready needs an output stream without ready"
    severity failure;
  assert in_c.user = 0 and in_c.stream.id_width = 0 and in_c.stream.dest_width = 0
    and not in_c.stream.has_last
    report "q_stream_merger: beat sideband, TID, TDEST and TLAST are not supported"
    severity failure;

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
      for i in 0 to inputs_c - 1
      loop
        assert in_c.stream.has_ready or reset_n_i = '0' or not is_valid(in_c, in_i(i))
          or can_push(r, i, is_ready(out_c, out_i))
          report "q_stream_merger: input " & integer'image(i) & " overflows its storage"
          severity failure;
      end loop;
    end if;
    if reset_n_i = '0' then
      r.count <= (others => 0);
    end if;
  end process;

  transition: process(r, in_i, out_i) is
    variable pop : boolean;
    variable count, base, sb_base : natural;
  begin
    rin <= r;

    pop := popped(r, is_ready(out_c, out_i));

    for i in 0 to inputs_c - 1
    loop
      count := r.count(i);
      base := i * depth_c * lanes_c;
      sb_base := base * w_c;
      if pop then
        for d in 0 to depth_c - 2
        loop
          rin.store(base + d * lanes_c to base + (d + 1) * lanes_c - 1)
            <= r.store(base + (d + 1) * lanes_c to base + (d + 2) * lanes_c - 1);
          rin.sideband(sb_base + (d + 1) * lanes_c * w_c - 1 downto sb_base + d * lanes_c * w_c)
            <= r.sideband(sb_base + (d + 2) * lanes_c * w_c - 1 downto sb_base + (d + 1) * lanes_c * w_c);
        end loop;
        count := count - 1;
      end if;

      if is_valid(in_c, in_i(i)) and can_push(r, i, is_ready(out_c, out_i)) then
        rin.store(base + count * lanes_c to base + (count + 1) * lanes_c - 1)
          <= samples(in_c, in_i(i));
        rin.sideband(sb_base + (count + 1) * lanes_c * w_c - 1 downto sb_base + count * lanes_c * w_c)
          <= lane_users(in_c, in_i(i));
        count := count + 1;
      end if;

      rin.count(i) <= count;
    end loop;
  end process;

  outputs: process(r, out_i) is
  begin
    for i in 0 to inputs_c - 1
    loop
      in_o(i) <= accept(in_c, can_push(r, i, is_ready(out_c, out_i)));
    end loop;
    out_o <= heads(r);
  end process;

end architecture;
