library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_audio, nsl_logic, nsl_memory, nsl_synthesis, nsl_fixed_point, work;
use nsl_logic.bool.all;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;
use nsl_audio.pcm_stream.all;
use work.effect.all;

entity pcm_shaper is
  generic(
    in_config_c : nsl_fixed_point.stream.q_stream_config_t;
    out_config_c : nsl_fixed_point.stream.q_stream_config_t;
    shape_c : shape_t := SHAPE_TANH;
    knee_c : real := 0.5;
    domain_l2_c : natural := 2;
    table_l2_c : natural := 8
    );
  port(
    reset_n_i : in std_ulogic;
    clock_i : in std_ulogic;

    in_i : in nsl_amba.axi4_stream.master_t;
    in_o : out nsl_amba.axi4_stream.slave_t;

    out_o : out nsl_amba.axi4_stream.master_t;
    out_i : in nsl_amba.axi4_stream.slave_t
    );
end entity;

architecture beh of pcm_shaper is

  constant out_bits_c: natural := width(out_config_c.format);
  constant channels_c: natural := in_config_c.lanes;

  -- An incoming sample at the outgoing least significant bit, with
  -- one bit above the table's domain to tell what is past it
  constant int_c: q_config_t := sq(domain_l2_c + 1, out_config_c.format.lsb,
                                   out_config_c.format.round, Q_OVERFLOW_SATURATE);
  constant in_bits_c: natural := width(int_c);

  -- A magnitude the table has something to say about: full scale of
  -- the outgoing stream, domain_l2_c times over.
  constant magnitude_bits_c: natural := out_bits_c - 1 + domain_l2_c;
  -- What is left of a magnitude once the table point has been taken
  -- out of it, which is how far between two points it fell.
  constant frac_bits_c: natural
    := shaper_frac_bits(out_bits_c, domain_l2_c, table_l2_c);
  constant value_bits_c: natural := out_bits_c - 1;
  constant delta_bits_c: natural := frac_bits_c + 2;
  constant word_bytes_c: natural
    := shaper_word_bytes(out_bits_c, domain_l2_c, table_l2_c);

  constant full_scale_c: unsigned(value_bits_c-1 downto 0) := (others => '1');
  constant beyond_zero_c: unsigned(in_bits_c-1 downto magnitude_bits_c)
    := (others => '0');

  type state_t is (
    ST_TAKE,
    ST_MAGNITUDE,
    ST_FETCH,
    ST_SCALE,
    ST_SUM,
    ST_SIGN,
    ST_PUT
    );

  type regs_t is
  record
    state: state_t;
    taken: q_vector(0 to channels_c-1);
    made: q_vector(0 to channels_c-1);
    channel: natural range 0 to channels_c-1;
    framing: std_ulogic_vector(in_config_c.user-1 downto 0);
    sideband: std_ulogic_vector(channels_c * in_config_c.lane_user - 1 downto 0);
    last: std_ulogic;

    magnitude: unsigned(in_bits_c-1 downto 0);
    negative: std_ulogic;
    -- Magnitude past the top of the table, where the curve has
    -- nothing left to say
    beyond: std_ulogic;
    frac: unsigned(frac_bits_c-1 downto 0);
    base: unsigned(value_bits_c-1 downto 0);
    product: unsigned(delta_bits_c+frac_bits_c-1 downto 0);
    value: unsigned(value_bits_c-1 downto 0);
  end record;

  signal r, rin: regs_t;

  signal rom_read_s: std_ulogic;
  signal rom_address_s: unsigned(table_l2_c-1 downto 0);
  signal rom_data_s: std_ulogic_vector(8*word_bytes_c-1 downto 0);

begin

  shape_check: nsl_synthesis.assertion.synth_assert
    generic map(
      message_c => "A saturator carries the channels and sideband it was "
      & "given, and gives full scale samples",
      condition_c => is_pcm(in_config_c) and is_pcm(out_config_c)
      and in_config_c.lanes = out_config_c.lanes
      and in_config_c.lane_user = out_config_c.lane_user
      and nsl_audio.pcm.is_full_scale(out_config_c.format)
      )
    port map(
      unused_i => '0'
      );

  curve: nsl_memory.rom.rom_bytes
    generic map(
      implementation_c => nsl_memory.rom.ROM_BLOCK,
      word_addr_size_c => table_l2_c,
      word_byte_count_c => word_bytes_c,
      contents_c => shaper_curve(shape_c, knee_c, out_bits_c,
                                 domain_l2_c, table_l2_c)
      )
    port map(
      clock_i => clock_i,
      read_i => rom_read_s,
      address_i => rom_address_s,
      data_o => rom_data_s
      );

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;

    if reset_n_i = '0' then
      r.state <= ST_TAKE;
      r.taken <= (others => zero(in_config_c.format));
      r.made <= (others => zero(out_config_c.format));
      r.channel <= 0;
      r.framing <= (others => '0');
      r.sideband <= (others => '0');
      r.last <= '0';
      r.magnitude <= (others => '0');
      r.negative <= '0';
      r.beyond <= '0';
      r.frac <= (others => '0');
      r.base <= (others => '0');
      r.product <= (others => '0');
      r.value <= (others => '0');
    end if;
  end process;

  transition: process(r, in_i, out_i, rom_data_s) is
    variable sample: signed(in_bits_c downto 0);
    variable magnitude: unsigned(in_bits_c-1 downto 0);
    variable delta: unsigned(delta_bits_c-1 downto 0);
    variable step: unsigned(delta_bits_c-1 downto 0);
    variable sum: unsigned(value_bits_c downto 0);
    variable signed_value: signed(out_bits_c-1 downto 0);
  begin
    rin <= r;

    sample := resize(signed(to_suv(int_c, resize(int_c, in_config_c.format,
                                                 r.taken(r.channel)))),
                     in_bits_c+1);
    if sample < 0 then
      magnitude := resize(unsigned(-sample), in_bits_c);
    else
      magnitude := resize(unsigned(sample), in_bits_c);
    end if;

    -- The point the table gave and the way it was going from there,
    -- packed one after the other in a word.
    delta := unsigned(rom_data_s(value_bits_c+delta_bits_c-1 downto value_bits_c));
    -- How far along that way the magnitude fell
    step := r.product(r.product'left downto frac_bits_c);
    sum := resize(r.base, sum'length) + resize(step, sum'length);

    if r.negative = '1' then
      signed_value := -signed(resize(r.value, out_bits_c));
    else
      signed_value := signed(resize(r.value, out_bits_c));
    end if;

    case r.state is
      when ST_TAKE =>
        if is_valid(in_config_c, in_i) then
          rin.taken <= samples(in_config_c, in_i);
          rin.framing <= user(in_config_c, in_i);
          rin.sideband <= lane_users(in_config_c, in_i);
          rin.last <= to_logic(is_last(in_config_c, in_i));
          rin.channel <= 0;
          rin.state <= ST_MAGNITUDE;
        end if;

      when ST_MAGNITUDE =>
        rin.negative <= to_logic(sample < 0);
        rin.magnitude <= magnitude;
        rin.state <= ST_FETCH;

      when ST_FETCH =>
        rin.beyond <= to_logic(r.magnitude(in_bits_c-1 downto magnitude_bits_c)
                               /= beyond_zero_c);
        rin.frac <= r.magnitude(frac_bits_c-1 downto 0);
        rin.state <= ST_SCALE;

      when ST_SCALE =>
        rin.base <= unsigned(rom_data_s(value_bits_c-1 downto 0));
        rin.product <= delta * r.frac;
        rin.state <= ST_SUM;

      when ST_SUM =>
        if r.beyond = '1' then
          rin.value <= full_scale_c;
        else
          rin.value <= sum(value_bits_c-1 downto 0);
        end if;
        rin.state <= ST_SIGN;

      when ST_SIGN =>
        rin.made(r.channel) <= from_suv(out_config_c.format,
                                        std_ulogic_vector(signed_value));

        if r.channel = channels_c-1 then
          rin.state <= ST_PUT;
        else
          rin.channel <= r.channel + 1;
          rin.state <= ST_MAGNITUDE;
        end if;

      when ST_PUT =>
        if is_ready(out_config_c, out_i) then
          rin.state <= ST_TAKE;
        end if;
    end case;
  end process;

  moore: process(r) is
  begin
    in_o <= accept(in_config_c, r.state = ST_TAKE);
    out_o <= transfer(out_config_c, r.made,
                      user => r.framing,
                      lane_users => r.sideband,
                      valid => r.state = ST_PUT,
                      last => r.last = '1');

    rom_read_s <= to_logic(r.state = ST_FETCH);
    rom_address_s <= r.magnitude(magnitude_bits_c-1 downto frac_bits_c);
  end process;

end architecture;
