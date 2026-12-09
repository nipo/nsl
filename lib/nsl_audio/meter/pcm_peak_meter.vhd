library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_audio, nsl_fixed_point, work;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;

entity pcm_peak_meter is
  generic(
    config_c : nsl_fixed_point.stream.q_stream_config_t;
    decay_l2_c : natural := 12
    );
  port(
    reset_n_i : in std_ulogic;
    clock_i : in std_ulogic;

    master_i : in nsl_amba.axi4_stream.master_t;
    slave_i : in nsl_amba.axi4_stream.slave_t;

    peak_o : out nsl_fixed_point.fixed_point.q_vector(0 to config_c.lanes-1)
    );
end entity;

architecture beh of pcm_peak_meter is

  constant peak_c: q_config_t := work.meter.peak_format(config_c.format);
  constant level_bits_c: natural := width(peak_c);
  constant channels_c: natural := config_c.lanes;

  subtype level_t is unsigned(level_bits_c-1 downto 0);
  type level_vector is array (natural range 0 to channels_c-1)
    of level_t;

  constant level_zero_c: level_t := (others => '0');
  -- Under this a halving rounds to nothing, so this is where the
  -- fall stops.
  constant floor_c: level_t := to_unsigned(2 ** decay_l2_c, level_bits_c);

  type regs_t is
  record
    peak: level_vector;
  end record;

  signal r, rin: regs_t;

begin

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;

    if reset_n_i = '0' then
      r.peak <= (others => level_zero_c);
    end if;
  end process;

  transition: process(r, master_i, slave_i) is
    variable taken: q_vector(0 to channels_c-1);
    variable magnitude, decayed: level_t;
  begin
    rin <= r;

    taken := samples(config_c, master_i);

    if is_taken(config_c, master_i, slave_i) then
      for c in 0 to channels_c-1
      loop
        magnitude := unsigned(to_suv(peak_c, absolute(peak_c, config_c.format, taken(c))));

        if r.peak(c) < floor_c then
          decayed := level_zero_c;
        else
          decayed := r.peak(c)
                     - resize(r.peak(c)(level_bits_c-1 downto decay_l2_c),
                              level_bits_c);
        end if;

        if magnitude > decayed then
          rin.peak(c) <= magnitude;
        else
          rin.peak(c) <= decayed;
        end if;
      end loop;
    end if;
  end process;

  moore: process(r) is
  begin
    for c in 0 to channels_c-1
    loop
      peak_o(c) <= from_suv(peak_c, std_ulogic_vector(r.peak(c)));
    end loop;
  end process;

end architecture;
