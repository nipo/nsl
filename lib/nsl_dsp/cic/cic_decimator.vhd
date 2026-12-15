library ieee;
use ieee.std_logic_1164.all;

library nsl_fixed_point, nsl_dsp;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;
use nsl_dsp.cic.all;

entity cic_decimator is
  generic(
    in_c : nsl_fixed_point.stream.q_stream_config_t;
    out_c : nsl_fixed_point.stream.q_stream_config_t;
    stages_c : positive;
    decimation_c : positive;
    differential_delay_c : positive := 1
    );
  port(
    clock_i: in std_ulogic;
    reset_n_i : in std_ulogic;

    in_i : in nsl_fixed_point.stream.master_t;
    out_o : out nsl_fixed_point.stream.master_t
    );
end entity;

architecture beh of cic_decimator is

  constant x_c : q_config_t := in_c.format;
  constant growth_c : natural := cic_growth(stages_c, decimation_c, differential_delay_c);
  -- Modular register format
  constant acc_c : q_config_t := q_config(x_c.msb + growth_c, x_c.lsb, true,
                                          Q_ROUND_TRUNCATE, Q_OVERFLOW_WRAP);
  -- Same bits, weighted by 2 ** -growth_c
  constant y_c : q_config_t := q_config(x_c.msb, x_c.lsb - growth_c, true);
  constant p_c : positive := in_c.samples_per_beat;
  constant filters_c : positive := in_c.lanes / p_c;
  constant n_c : positive := stages_c;
  constant m_c : positive := differential_delay_c;

  -- Stage s of filter f at index f * n_c + s
  subtype stage_vector is q_vector(0 to filters_c * n_c - 1);
  -- Sample k of a beat of integrator s of filter f, at index
  -- (f * n_c + s) * p_c + k
  subtype integrator_vector is q_vector(0 to filters_c * n_c * p_c - 1);
  -- Comb input delayed by d + 1 samples, at index (f * n_c + s) * m_c + d
  subtype delay_vector is q_vector(0 to filters_c * n_c * m_c - 1);

  type flag_vector is array (natural range <>) of boolean;

  type regs_t is
  record
    -- Integrators, each updated the cycle after the stage before
    integrator : integrator_vector;
    integrator_valid : flag_vector(0 to n_c - 1);
    -- Index of the next sample leaving integrators, modulo R
    phase : natural range 0 to decimation_c - 1;
    -- Decimated samples entering combs, then each comb's output
    comb_in : q_vector(0 to filters_c - 1);
    comb_in_valid : boolean;
    comb : stage_vector;
    comb_valid : flag_vector(0 to n_c - 1);
    delay : delay_vector;
  end record;

  signal r, rin : regs_t;

begin

  assert p_c <= 2 and p_c <= decimation_c
    report "cic_decimator: input must have one or two samples per beat, and no more than R"
    severity failure;
  assert out_c.samples_per_beat = 1
    report "cic_decimator: output must have one sample per beat"
    severity failure;
  assert out_c.channels = in_c.channels and out_c.is_complex = in_c.is_complex
    report "cic_decimator: streams must have the same channels and complexity"
    severity failure;
  assert not in_c.stream.has_ready and not out_c.stream.has_ready
    report "cic_decimator: streams must not have ready"
    severity failure;
  assert in_c.user = 0 and in_c.lane_user = 0 and out_c.user = 0 and out_c.lane_user = 0
    report "cic_decimator: streams must not carry sideband"
    severity failure;

  regs: process(clock_i, reset_n_i) is
  begin
    if rising_edge(clock_i) then
      r <= rin;
    end if;
    if reset_n_i = '0' then
      r.integrator <= (others => zero(acc_c));
      r.integrator_valid <= (others => false);
      r.phase <= 0;
      r.comb_in_valid <= false;
      r.comb_valid <= (others => false);
      r.comb <= (others => zero(acc_c));
      r.delay <= (others => zero(acc_c));
    end if;
  end process;

  transition: process(r, in_i) is
    variable x : q_vector(0 to in_c.lanes - 1);
    variable comb_input, sum : q_t;
    variable base : natural;
    variable phase : natural range 0 to decimation_c - 1;
  begin
    rin <= r;

    x := samples(in_c, in_i);
    for s in 0 to n_c - 1
    loop
      if s = 0 then
        rin.integrator_valid(s) <= is_valid(in_c, in_i);
      else
        rin.integrator_valid(s) <= r.integrator_valid(s - 1);
      end if;
    end loop;

    -- Each stage takes running sums over the samples of a beat
    for f in 0 to filters_c - 1
    loop
      for s in 0 to n_c - 1
      loop
        base := (f * n_c + s) * p_c;
        if (s = 0 and is_valid(in_c, in_i)) or (s /= 0 and r.integrator_valid(s - 1)) then
          sum := r.integrator(base + p_c - 1);
          for k in 0 to p_c - 1
          loop
            if s = 0 then
              sum := add(acc_c, acc_c, sum, x_c, x(k * filters_c + f));
            else
              sum := add(acc_c, sum, r.integrator(base - p_c + k));
            end if;
            rin.integrator(base + k) <= sum;
          end loop;
        end if;
      end loop;
    end loop;

    rin.comb_in_valid <= false;
    if r.integrator_valid(n_c - 1) then
      phase := r.phase;
      for k in 0 to p_c - 1
      loop
        if phase = decimation_c - 1 then
          rin.comb_in_valid <= true;
          for f in 0 to filters_c - 1
          loop
            rin.comb_in(f) <= r.integrator((f * n_c + n_c - 1) * p_c + k);
          end loop;
          phase := 0;
        else
          phase := phase + 1;
        end if;
      end loop;
      rin.phase <= phase;
    end if;

    for s in 0 to n_c - 1
    loop
      if s = 0 then
        rin.comb_valid(s) <= r.comb_in_valid;
      else
        rin.comb_valid(s) <= r.comb_valid(s - 1);
      end if;

      if (s = 0 and r.comb_in_valid) or (s /= 0 and r.comb_valid(s - 1)) then
        for f in 0 to filters_c - 1
        loop
          if s = 0 then
            comb_input := r.comb_in(f);
          else
            comb_input := r.comb(f * n_c + s - 1);
          end if;
          base := (f * n_c + s) * m_c;
          rin.comb(f * n_c + s) <= sub(acc_c, comb_input, r.delay(base + m_c - 1));
          rin.delay(base) <= comb_input;
          for d in 1 to m_c - 1
          loop
            rin.delay(base + d) <= r.delay(base + d - 1);
          end loop;
        end loop;
      end if;
    end loop;
  end process;

  output: process(r) is
    variable y : q_vector(0 to filters_c - 1);
  begin
    for f in 0 to filters_c - 1
    loop
      y(f) := resize(out_c.format, y_c,
                     from_suv(y_c, to_suv(acc_c, r.comb(f * n_c + n_c - 1))));
    end loop;
    out_o <= transfer(out_c, y, valid => r.comb_valid(n_c - 1));
  end process;

end architecture;
