library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_fixed_point, nsl_amba, nsl_data, nsl_simulation;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.complex.all;
use nsl_fixed_point.serialization.all;
use nsl_fixed_point.stream.all;
use nsl_data.bytestream.all;
use nsl_data.endian.all;
use nsl_data.text.all;
use nsl_simulation.logging.all;
use nsl_simulation.control.all;

entity tb is
end tb;

architecture arch of tb is

  constant format_c : q_config_t := sq(11, -4);
  constant cfg_c : q_stream_config_t := q_stream_config(
    format => format_c, lanes => 3, user => 5, lane_user => 4, id => 2, dest => 3, last => true);

begin

  process
    procedure check(what: string; ok: boolean) is
    begin
      if not ok then
        log_error(what);
        terminate(1);
      end if;
    end procedure;

    procedure check_bytes(what: string; got, expected: byte_string) is
    begin
      if got /= expected then
        log_error(what & ": got " & to_string(got)
                  & ", expected " & to_string(expected));
        terminate(1);
      end if;
    end procedure;

    procedure check_q(what: string; c: q_config_t; got, expected: q_t) is
    begin
      if to_suv(c, got) /= to_suv(c, expected) then
        log_error(what & ": got " & to_string(c, got)
                  & ", expected " & to_string(c, expected));
        terminate(1);
      end if;
    end procedure;

    procedure check_config is
      constant left_c : q_stream_config_t := q_stream_config(
        format => format_c, lanes => 2, serial => q_serial(bytes => 4, alignment => Q_ALIGN_LEFT, endian => ENDIAN_BIG));
    begin
      check("data width", cfg_c.stream.data_width = 6);
      check("user width", cfg_c.stream.user_width = 5 + 3 * 4);
      check("id width", cfg_c.stream.id_width = 2);
      check("dest width", cfg_c.stream.dest_width = 3);
      check("has last", cfg_c.stream.has_last);
      check("no keep", not cfg_c.stream.has_keep and not cfg_c.stream.has_strobe);
      check("sample bytes", sample_bytes(cfg_c) = 2);
      check("container data width", left_c.stream.data_width = 8);

      check("compatible self", compatible(cfg_c, cfg_c));
      check("compatible ignores beat sideband",
            compatible(cfg_c, q_stream_config(format => format_c, lanes => 3, lane_user => 4)));
      check("incompatible lane sideband",
            not compatible(cfg_c, q_stream_config(format => format_c, lanes => 3, user => 5)));
      check("incompatible coding",
            not compatible(cfg_c, q_stream_config(format => format_c, lanes => 3, lane_user => 4,
                                                  serial => q_serial(coding => Q_CODING_OFFSET_BINARY))));
      check("compatible explicit size",
            compatible(cfg_c, q_stream_config(format => format_c, lanes => 3, lane_user => 4, serial => q_serial(bytes => 2))));
      check("compatible ignores padding",
            compatible(cfg_c, q_stream_config(format => format_c, lanes => 3, lane_user => 4, serial => q_serial(padding => Q_PAD_ZERO))));
      check("incompatible lanes",
            not compatible(cfg_c, q_stream_config(format => format_c, lanes => 2)));
      check("incompatible format",
            not compatible(cfg_c, q_stream_config(format => uq(11, -4), lanes => 3)));
      check("incompatible endian",
            not compatible(cfg_c, q_stream_config(format => format_c, lanes => 3, serial => q_serial(endian => ENDIAN_BIG))));
    end procedure;

    procedure check_beats is
      constant values_c : q_vector(0 to 2) := (
        to_q(format_c, -1.0), to_q(format_c, 2.5), to_q(format_c, -128.0));
      variable m : master_t;
      variable got : q_vector(0 to 2);
    begin
      m := transfer(cfg_c, values_c, id => "10", user => "10110",
                    lane_users => "0011" & "1010" & "0110", dest => "011", last => true);

      check("valid", is_valid(cfg_c, m));
      check("last", is_last(cfg_c, m));
      check("id", id(cfg_c, m) = "10");
      check("user", user(cfg_c, m) = "10110");
      check("lane users", lane_users(cfg_c, m) = "0011" & "1010" & "0110");
      check("lane user 0", lane_user(cfg_c, m, 0) = "0110");
      check("lane user 1", lane_user(cfg_c, m, 1) = "1010");
      check("lane user 2", lane_user(cfg_c, m, 2) = "0011");
      check("lane user range", lane_user(cfg_c, m, 2)(0) = '1' and lane_user(cfg_c, m, 2)(3) = '0');
      check("lane users range", lane_users(cfg_c, m)(0) = '0' and lane_users(cfg_c, m)(11) = '0'
            and lane_users(cfg_c, m)(8) = '1');
      check("tuser layout", nsl_amba.axi4_stream.user(as_stream_config(cfg_c), m)
            = "0011" & "1010" & "0110" & "10110");
      check("dest", dest(cfg_c, m) = "011");
      -- -1.0 is fff0, 2.5 is 0028, -128.0 is f800 in sq(11,-4)
      check_bytes("layout", nsl_amba.axi4_stream.bytes(as_stream_config(cfg_c), m),
                  from_hex("f0ff2800" & "00f8"));

      got := samples(cfg_c, m);
      for i in got'range
      loop
        check_q("samples", format_c, got(i), values_c(i));
        check_q("sample", format_c, sample(cfg_c, m, i), values_c(i));
      end loop;

      m := transfer(cfg_c, values_c, lane_users => "1111" & "0000" & "1001");
      check("beat sideband left out", user(cfg_c, m) = "00000");
      check("lane sideband alone", lane_user(cfg_c, m, 0) = "1001");
      m := transfer(cfg_c, values_c, user => "01101");
      check("lane sideband left out", lane_users(cfg_c, m) = "000000000000");
      check("beat sideband alone", user(cfg_c, m) = "01101");

      m := transfer(cfg_c, values_c, valid => false);
      check("not valid", not is_valid(cfg_c, m));
      check("not last", not is_last(cfg_c, m));

      check("ready", is_ready(cfg_c, accept(cfg_c, true)));
      check("not ready", not is_ready(cfg_c, accept(cfg_c, false)));
      m := transfer(cfg_c, values_c);
      check("taken", is_taken(cfg_c, m, accept(cfg_c, true)));
      check("not taken", not is_taken(cfg_c, m, accept(cfg_c, false)));
    end procedure;

    procedure check_single_lane is
      constant c : q_config_t := uq(-1, -20);
      constant s : q_stream_config_t := q_stream_config(
        format => c, serial => q_serial(bytes => 4, alignment => Q_ALIGN_LEFT));
      constant v : q_t := to_q(c, 0.75);
      variable m : master_t;
    begin
      m := transfer(s, v);
      check("single lane last without tlast", is_last(s, m));
      -- 0.75 left aligned in 32 bits is c0000000
      check_bytes("single lane layout", nsl_amba.axi4_stream.bytes(as_stream_config(s), m),
                  from_hex("000000c0"));
      check_q("single lane sample", c, sample(s, m), v);
      check_q("single lane samples", c, samples(s, m)(0), v);

      m := transfer(q_stream_config(format => c, lane_user => 3), v, lane_users => "101");
      check("single lane sideband", lane_user(q_stream_config(format => c, lane_user => 3), m, 0) = "101");
    end procedure;

    procedure check_complex is
      constant c : q_config_t := sq(3, -4);
      constant s : q_stream_config_t := q_stream_config(format => c, lanes => 2);
      constant v : q_complex_t := to_complex(c, 1.25, -2.5);
      variable m : master_t;
    begin
      m := transfer(s, v);
      check_q("complex lane 0", c, sample(s, m, 0), v.re);
      check_q("complex lane 1", c, sample(s, m, 1), v.im);
      check_q("complex real part", c, complex_sample(s, m).re, v.re);
      check_q("complex imaginary part", c, complex_sample(s, m).im, v.im);
    end procedure;

  begin
    check_config;
    check_beats;
    check_single_lane;
    check_complex;

    log_info("All stream checks passed");
    terminate(0);
    wait;
  end process;

end;
