library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_memory, nsl_amba, nsl_fixed_point;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.stream.all;

entity q_stream_fifo is
  generic(
    config_c : nsl_fixed_point.stream.q_stream_config_t;
    depth_c : positive;
    clock_count_c : integer range 1 to 2 := 1;
    counters_c : boolean := false
    );
  port(
    clock_i : in std_ulogic_vector(0 to clock_count_c-1);
    reset_n_i : in std_ulogic;

    in_i : in nsl_fixed_point.stream.master_t;
    in_o : out nsl_fixed_point.stream.slave_t;
    in_free_o : out integer range 0 to depth_c;

    out_o : out nsl_fixed_point.stream.master_t;
    out_i : in nsl_fixed_point.stream.slave_t;
    out_available_o : out integer range 0 to depth_c + 1
    );
end entity;

architecture beh of q_stream_fifo is

  constant sideband_c : string := "ioul";
  constant w_c : positive := width(config_c.format);
  constant samples_w_c : positive := config_c.lanes * w_c;
  constant sideband_w_c : natural := nsl_amba.axi4_stream.vector_length(config_c.stream, sideband_c);
  subtype word_t is std_ulogic_vector(0 to samples_w_c + sideband_w_c - 1);

  function pack(m : master_t) return word_t
  is
    constant s : q_vector(0 to config_c.lanes - 1) := samples(config_c, m);
    variable ret : word_t;
  begin
    for i in s'range
    loop
      ret(i * w_c to i * w_c + w_c - 1) := to_suv(config_c.format, s(i));
    end loop;
    ret(samples_w_c to ret'right)
      := nsl_amba.axi4_stream.vector_pack(config_c.stream, sideband_c, m);
    return ret;
  end function;

  function unpack(v : word_t; valid : boolean) return master_t
  is
    constant side : master_t
      := nsl_amba.axi4_stream.vector_unpack(config_c.stream, sideband_c, v(samples_w_c to v'right));
    variable s : q_vector(0 to config_c.lanes - 1);
  begin
    for i in s'range
    loop
      s(i) := from_suv(config_c.format, v(i * w_c to i * w_c + w_c - 1));
    end loop;
    return transfer(config_c, s,
                    id => id(config_c, side),
                    user => user(config_c, side),
                    dest => dest(config_c, side),
                    valid => valid,
                    last => is_last(config_c, side));
  end function;

  signal in_data_s, out_data_s : word_t;
  signal in_valid_s, in_ready_s, out_valid_s, out_ready_s : std_ulogic;

begin

  storage: nsl_memory.fifo.fifo_auto
    generic map(
      config_c => nsl_memory.fifo.fifo_config(
        data_width => word_t'length,
        word_count => depth_c,
        clock_count => clock_count_c,
        counters => counters_c)
      )
    port map(
      reset_n_i => reset_n_i,
      clock_i => clock_i,

      out_data_o => out_data_s,
      out_ready_i => out_ready_s,
      out_valid_o => out_valid_s,
      out_available_o => out_available_o,

      in_data_i => in_data_s,
      in_valid_i => in_valid_s,
      in_ready_o => in_ready_s,
      in_free_o => in_free_o
      );

  in_data_s <= pack(in_i);
  in_valid_s <= '1' when is_valid(config_c, in_i) else '0';
  in_o <= accept(config_c, in_ready_s = '1');

  out_o <= unpack(out_data_s, out_valid_s = '1');
  out_ready_s <= '1' when is_ready(config_c, out_i) else '0';

end architecture;
