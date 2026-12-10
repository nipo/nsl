library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_fixed_point;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;

entity box_filter is
  generic(
    in_c : nsl_fixed_point.stream.q_stream_config_t;
    out_c : nsl_fixed_point.stream.q_stream_config_t;
    count_l2_c : positive
    );
  port(
    clock_i: in std_ulogic;
    reset_n_i : in std_ulogic;

    in_i : in nsl_fixed_point.stream.master_t;
    in_o : out nsl_fixed_point.stream.slave_t;

    out_o : out nsl_fixed_point.stream.master_t;
    out_i : in nsl_fixed_point.stream.slave_t := nsl_fixed_point.stream.accept(out_c, true)
    );
end entity;

architecture beh of box_filter is

  constant window_c : positive := 2 ** count_l2_c;
  constant x_c : q_config_t := in_c.format;
  constant d_c : q_config_t := sub_config(x_c, x_c);
  -- The window sum always fits: wrapping intermediate results is exact.
  constant acc_c : q_config_t := with_overflow(sum_config(x_c, window_c),
                                               Q_OVERFLOW_WRAP);
  constant mean_c : q_config_t := scale_config(acc_c, -count_l2_c);

  type regs_t is
  record
    acc : q_t;
    -- Slot of the oldest sample, the next one to be overwritten
    slot : unsigned(count_l2_c-1 downto 0);
    -- Samples taken since reset, saturating at a full window
    filled : natural range 0 to window_c;
    valid : boolean;
  end record;

  signal r, rin : regs_t;
  signal write_s : std_ulogic;
  signal x_s, oldest_s : q_t;

  function can_take(r : regs_t; in_i : master_t; out_i : slave_t) return boolean
  is
  begin
    return (not r.valid or is_ready(out_c, out_i)) and is_valid(in_c, in_i);
  end function;

begin

  assert in_c.lanes = 1 and out_c.lanes = 1
    report "box_filter: streams must have a single lane"
    severity failure;
  assert in_c.stream.has_ready or not out_c.stream.has_ready
    report "box_filter: an input stream without ready needs an output stream without ready"
    severity failure;

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;
    if reset_n_i = '0' then
      r.acc <= zero(acc_c);
      r.slot <= (others => '0');
      r.filled <= 0;
      r.valid <= false;
    end if;
  end process;

  transition: process(r, out_i, in_i, oldest_s) is
    variable oldest : q_t;
  begin
    rin <= r;

    if r.valid and is_ready(out_c, out_i) then
      rin.valid <= false;
    end if;

    if can_take(r, in_i, out_i) then
      if r.filled = window_c then
        oldest := oldest_s;
      else
        oldest := zero(x_c);
        rin.filled <= r.filled + 1;
      end if;
      rin.acc <= add(acc_c, acc_c, r.acc,
                     d_c, sub(d_c, x_c, sample(in_c, in_i), x_c, oldest));
      rin.slot <= r.slot + 1;
      rin.valid <= true;
    end if;
  end process;

  write_s <= '1' when can_take(r, in_i, out_i) else '0';
  x_s <= sample(in_c, in_i);

  -- Reading the slot the next take will overwrite has its value ready
  -- by then, and is never the slot being written.
  history: nsl_fixed_point.ram.q_ram
    generic map(
      format_c => x_c,
      addr_size_c => count_l2_c
      )
    port map(
      clock_i => clock_i,

      write_address_i => r.slot,
      write_en_i => write_s,
      write_value_i => x_s,

      read_address_i => rin.slot,
      read_value_o => oldest_s
      );

  in_o <= accept(in_c, not r.valid or is_ready(out_c, out_i));
  out_o <= transfer(out_c, resize(out_c.format, mean_c, scale(acc_c, r.acc, -count_l2_c)),
                    valid => r.valid);

end architecture;
