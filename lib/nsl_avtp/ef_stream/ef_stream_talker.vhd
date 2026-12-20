library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_amba, nsl_avtp, nsl_time;
use nsl_avtp.avtp.all;

entity ef_stream_talker is
  generic(
    in_config_c : nsl_amba.axi4_stream.config_t;
    out_config_c : nsl_amba.axi4_stream.config_t;
    max_payload_c : positive;
    producer_timestamp_c : boolean := false
    );
  port(
    clock_i : in std_ulogic;
    reset_n_i : in std_ulogic;

    stream_id_i : in avtp_stream_id_t;
    timestamp_i : in nsl_time.timestamp.timestamp_t;
    drop_i : in std_ulogic := '0';

    in_i : in nsl_amba.axi4_stream.master_t;
    in_o : out nsl_amba.axi4_stream.slave_t;

    out_o : out nsl_amba.axi4_stream.master_t;
    out_i : in nsl_amba.axi4_stream.slave_t
    );
end entity;

-- A multi-stream talker with a single stream, which goes from one
-- record to the next without election.
architecture beh of ef_stream_talker is
begin

  talker: nsl_avtp.ef_stream.ef_stream_multi_talker
    generic map(
      in_config_c => in_config_c,
      out_config_c => out_config_c,
      max_payload_c => max_payload_c,
      producer_timestamp_c => producer_timestamp_c,
      stream_count_c => 1
      )
    port map(
      clock_i => clock_i,
      reset_n_i => reset_n_i,

      stream_id_i(0) => stream_id_i,
      timestamp_i => timestamp_i,
      drop_i(0) => drop_i,

      in_i(0) => in_i,
      in_o(0) => in_o,

      out_o => out_o,
      out_i => out_i
      );

end architecture;
