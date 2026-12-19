library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library work;
use work.timestamp.all;
use work.discipline.all;

entity discipline_tick_source is
  generic(
    average_l2_c : natural := 14;
    step_threshold_ns_c : natural := 10000;
    input_delay_ns_c : natural := 0
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;

    enable_i : in std_ulogic := '1';

    tick_i : in std_ulogic;
    reference_i : in timestamp_t;

    timestamp_i : in timestamp_t;

    offset_o : out timestamp_nanosecond_offset_t;
    offset_valid_o : out std_ulogic;

    sample_o : out timestamp_nanosecond_offset_t;
    sample_valid_o : out std_ulogic;

    step_reference_o : out timestamp_t;
    step_sync_o : out timestamp_t;
    step_valid_o : out std_ulogic
    );
end entity;

architecture beh of discipline_tick_source is

  subtype offset_t is timestamp_nanosecond_offset_t;

  constant ns_per_second_c : natural := 1000000000;

  -- A nanosecond field plus a delay below a second, or the difference
  -- of two nanosecond fields, plus or minus a second.
  subtype ns_t is signed(32 downto 0);
  -- Difference of two second fields.
  subtype sec_t is signed(timestamp_second_t'length downto 0);

  constant ns_c : ns_t := to_signed(ns_per_second_c, ns_t'length);
  constant threshold_c : ns_t := to_signed(step_threshold_ns_c, ns_t'length);

  subtype acc_t is signed(offset_t'length + average_l2_c - 1 downto 0);
  constant last_sample_c : natural := 2 ** average_l2_c - 1;

  type regs_t is
  record
    -- Stage 1: sampled at the strobe.
    local : timestamp_t;
    reference : timestamp_t;
    ref_ns : ns_t;
    s1 : std_ulogic;

    -- Stage 2: reference + delay, normalized.
    s2 : std_ulogic;

    -- Stage 3: local - reference.
    ds : sec_t;
    dn : ns_t;
    s3 : std_ulogic;

    -- Stage 4: folded into one offset, or out of range.
    offset : ns_t;
    in_range : boolean;
    s4 : std_ulogic;

    acc : acc_t;
    count : natural range 0 to last_sample_c;

    out_offset : offset_t;
    out_offset_valid : std_ulogic;
    sample : offset_t;
    sample_valid : std_ulogic;
    step_valid : std_ulogic;
  end record;

  signal r, rin : regs_t;

begin

  assert step_threshold_ns_c < ns_per_second_c / 2
    report "Step threshold must stay below half a second"
    severity failure;

  assert input_delay_ns_c < ns_per_second_c
    report "Input delay must stay below a second"
    severity failure;

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;

    if reset_n_i = '0' then
      r.s1 <= '0';
      r.s2 <= '0';
      r.s3 <= '0';
      r.s4 <= '0';
      r.acc <= (others => '0');
      r.count <= 0;
      r.out_offset_valid <= '0';
      r.sample_valid <= '0';
      r.step_valid <= '0';
    end if;
  end process;

  transition: process(r, enable_i, tick_i, reference_i, timestamp_i) is
    variable acc : acc_t;
  begin
    acc := (others => '-');
    rin <= r;

    rin.s1 <= '0';
    rin.s2 <= '0';
    rin.s3 <= '0';
    rin.s4 <= '0';
    rin.out_offset_valid <= '0';
    rin.sample_valid <= '0';
    rin.step_valid <= '0';

    if tick_i = '1' then
      rin.local <= timestamp_i;
      rin.reference <= reference_i;
      rin.ref_ns <= signed(resize(reference_i.nanosecond, ns_t'length))
                    + to_signed(input_delay_ns_c, ns_t'length);
      rin.s1 <= '1';
    end if;

    if r.s1 = '1' then
      -- Both terms are below a second, one carry is enough.
      if r.ref_ns >= ns_c then
        rin.ref_ns <= r.ref_ns - ns_c;
        rin.reference.second <= r.reference.second + 1;
      end if;
      rin.s2 <= '1';
    end if;

    if r.s2 = '1' then
      rin.reference.nanosecond <= unsigned(r.ref_ns(timestamp_nanosecond_t'range));
      rin.ds <= signed(resize(r.local.second, sec_t'length))
                - signed(resize(r.reference.second, sec_t'length));
      rin.dn <= signed(resize(r.local.nanosecond, ns_t'length)) - r.ref_ns;
      rin.s3 <= '1';
    end if;

    if r.s3 = '1' then
      rin.in_range <= true;
      if r.ds = 0 then
        rin.offset <= r.dn;
      elsif r.ds = 1 then
        rin.offset <= r.dn + ns_c;
      elsif r.ds = -1 then
        rin.offset <= r.dn - ns_c;
      else
        rin.offset <= (others => '-');
        rin.in_range <= false;
      end if;
      rin.s4 <= '1';
    end if;

    if r.s4 = '1' then
      if r.in_range and r.offset <= threshold_c and r.offset >= -threshold_c then
        rin.sample <= resize(r.offset, offset_t'length);
        rin.sample_valid <= '1';

        acc := r.acc + resize(r.offset, acc_t'length);
        if r.count = last_sample_c then
          -- Rounded mean.
          if average_l2_c = 0 then
            rin.out_offset <= resize(acc, offset_t'length);
          else
            rin.out_offset <= resize(
              shift_right(acc + shift_left(to_signed(1, acc_t'length), average_l2_c - 1),
                          average_l2_c),
              offset_t'length);
          end if;
          rin.out_offset_valid <= '1';
          rin.acc <= (others => '0');
          rin.count <= 0;
        else
          rin.acc <= acc;
          rin.count <= r.count + 1;
        end if;
      else
        rin.step_valid <= '1';
        rin.acc <= (others => '0');
        rin.count <= 0;
      end if;
    end if;

    if enable_i = '0' then
      rin.s1 <= '0';
      rin.s2 <= '0';
      rin.s3 <= '0';
      rin.s4 <= '0';
      rin.acc <= (others => '0');
      rin.count <= 0;
    end if;
  end process;

  moore: process(r) is
  begin
    offset_o <= r.out_offset;
    offset_valid_o <= r.out_offset_valid;
    sample_o <= r.sample;
    sample_valid_o <= r.sample_valid;

    step_reference_o.second <= r.reference.second;
    step_reference_o.nanosecond <= r.reference.nanosecond;
    step_reference_o.abs_change <= '0';
    step_sync_o <= r.local;
    step_valid_o <= r.step_valid;
  end process;

end architecture;
