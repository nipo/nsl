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
    format => format_c, channels => 3, user => 5, lane_user => 4, id => 2, dest => 3, last => true);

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
        format => format_c, channels => 2, serial => q_serial(bytes => 4, alignment => Q_ALIGN_LEFT, endian => ENDIAN_BIG));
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
            compatible(cfg_c, q_stream_config(format => format_c, channels => 3, lane_user => 4)));
      check("incompatible lane sideband",
            not compatible(cfg_c, q_stream_config(format => format_c, channels => 3, user => 5)));
      check("incompatible coding",
            not compatible(cfg_c, q_stream_config(format => format_c, channels => 3, lane_user => 4,
                                                  serial => q_serial(coding => Q_CODING_OFFSET_BINARY))));
      check("compatible explicit size",
            compatible(cfg_c, q_stream_config(format => format_c, channels => 3, lane_user => 4, serial => q_serial(bytes => 2))));
      check("compatible ignores padding",
            compatible(cfg_c, q_stream_config(format => format_c, channels => 3, lane_user => 4, serial => q_serial(padding => Q_PAD_ZERO))));
      check("incompatible lanes",
            not compatible(cfg_c, q_stream_config(format => format_c, channels => 2)));
      check("incompatible format",
            not compatible(cfg_c, q_stream_config(format => uq(11, -4), channels => 3)));
      check("incompatible endian",
            not compatible(cfg_c, q_stream_config(format => format_c, channels => 3, serial => q_serial(endian => ENDIAN_BIG))));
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
      constant s : q_stream_config_t := q_stream_config(format => c, is_complex => true);
      constant v : q_complex_t := to_complex(c, 1.25, -2.5);
      variable m : master_t;
    begin
      m := transfer(s, v);
      check_q("complex lane 0", c, samples(s, m)(0), v.re);
      check_q("complex lane 1", c, samples(s, m)(1), v.im);
      check_q("complex real part", c, complex_sample(s, m).re, v.re);
      check_q("complex imaginary part", c, complex_sample(s, m).im, v.im);
    end procedure;

    procedure check_canonical is
      constant c : q_config_t := sq(7, 0);
      constant cx : q_stream_config_t := q_stream_config(
        format => c, channels => 3, samples_per_beat => 2, is_complex => true);
      constant re : q_stream_config_t := q_stream_config(
        format => c, channels => 2, samples_per_beat => 3);
      variable v : q_complex_vector(0 to 5);
      variable r : q_vector(0 to 5);
      variable m : master_t;
    begin
      check("complex lanes", cx.lanes = 12);
      check("real lanes", re.lanes = 6);
      check("triplet compatibility",
            not compatible(q_stream_config(format => c, channels => 2),
                           q_stream_config(format => c, samples_per_beat => 2)));
      check("complex lane index", lane_index(cx, 2, 1, true) = 11
            and lane_index(cx, 1, 0, false) = 2 and lane_index(cx, 0, 1) = 6);
      check("real lane index", lane_index(re, 1, 2) = 5 and lane_index(re, 1, 0) = 1);

      for i in v'range
      loop
        v(i) := to_complex(c, real(i), real(-i - 10));
      end loop;
      m := transfer(cx, v);
      for b in 0 to 1
      loop
        for ch in 0 to 2
        loop
          check_q("complex sample re", c, complex_sample(cx, m, ch, b).re, v(b * 3 + ch).re);
          check_q("complex sample im", c, complex_sample(cx, m, ch, b).im, v(b * 3 + ch).im);
          check_q("complex lane", c, samples(cx, m)(lane_index(cx, ch, b, true)), v(b * 3 + ch).im);
        end loop;
      end loop;
      for i in v'range
      loop
        check_q("complex samples", c, complex_samples(cx, m)(i).re, v(i).re);
      end loop;

      for i in r'range
      loop
        r(i) := to_q(c, real(3 * i));
      end loop;
      m := transfer(re, r);
      check_q("real sample", c, sample(re, m, 1, 2), r(5));
      check_q("real sample", c, sample(re, m, 0, 1), r(2));
    end procedure;

    procedure check_layout is
      constant c : q_config_t := sq(7, 0);
      -- 10 lanes: real parts in 1 to 4, imaginary parts in 5 to 8,
      -- lanes 0 and 9 unused
      constant layout_c : q_lane_layout_t := q_lane_layout(
        lanes => 10, channels => 2, samples_per_beat => 2, is_complex => true,
        re_offset => 1, im_offset => 5, channel_stride => 2, sample_stride => 1);
      -- Newest sample first
      constant reversed_c : q_lane_layout_t := q_lane_layout(
        lanes => 4, samples_per_beat => 4, re_offset => 3, sample_stride => -1);
      constant foreign_c : q_stream_config_t := q_stream_config(
        format => c, channels => 10, user => 2, lane_user => 3, id => 1, last => true);
      constant canonical_c : q_stream_config_t := q_stream_config(
        format => c, channels => 2, samples_per_beat => 2, is_complex => true,
        user => 2, lane_user => 3, id => 1, last => true);
      variable f, back : q_vector(0 to 9);
      variable k : q_vector(0 to 7);
      variable four : q_vector(0 to 3);
      variable sb : std_ulogic_vector(29 downto 0);
      variable m, cm, fm : master_t;
      variable z : q_complex_t;
    begin
      for i in f'range
      loop
        f(i) := to_q(c, real(i));
      end loop;
      k := to_canonical(layout_c, f);
      for b in 0 to 1
      loop
        for ch in 0 to 1
        loop
          check_q("layout re", c, k(((b * 2) + ch) * 2), f(1 + 2 * ch + b));
          check_q("layout im", c, k(((b * 2) + ch) * 2 + 1), f(5 + 2 * ch + b));
          check("layout lane index", lane_index(layout_c, ch, b, true) = 5 + 2 * ch + b);
        end loop;
      end loop;
      back := from_canonical(layout_c, k);
      for i in 1 to 8
      loop
        check_q("layout round trip", c, back(i), f(i));
      end loop;

      four := to_canonical(reversed_c, f(0 to 3));
      for i in four'range
      loop
        check_q("reversed layout", c, four(i), f(3 - i));
      end loop;

      for l in 0 to 9
      loop
        sb(l * 3 + 2 downto l * 3) := std_ulogic_vector(to_unsigned(l mod 8, 3));
      end loop;
      m := transfer(foreign_c, f, id => "1", user => "10", lane_users => sb, last => true);
      cm := to_canonical(foreign_c, layout_c, canonical_c, m);
      check("converted valid", is_valid(canonical_c, cm));
      check("converted last", is_last(canonical_c, cm));
      check("converted id", id(canonical_c, cm) = "1");
      check("converted user", user(canonical_c, cm) = "10");
      z := complex_sample(canonical_c, cm, 1, 1);
      check_q("converted re", c, z.re, f(4));
      check_q("converted im", c, z.im, f(8));
      check("converted lane sideband",
            lane_user(canonical_c, cm, lane_index(canonical_c, 1, 1, true)) = "000"
            and lane_user(canonical_c, cm, lane_index(canonical_c, 1, 0, false)) = "011");

      fm := from_canonical(canonical_c, layout_c, foreign_c, cm);
      for l in 1 to 8
      loop
        check_q("converted back", c, samples(foreign_c, fm)(l), f(l));
        check("converted back sideband", lane_user(foreign_c, fm, l) = lane_user(foreign_c, m, l));
      end loop;
      check("converted back user", user(foreign_c, fm) = "10");
    end procedure;

    procedure check_merge is
      constant c : q_config_t := sq(7, 0);
      constant in_c : q_stream_config_t := q_stream_config(
        format => c, channels => 2, samples_per_beat => 2, is_complex => true,
        lane_user => 2, user => 3, last => true);
      constant out_c : q_stream_config_t := q_stream_config(
        format => c, channels => 6, samples_per_beat => 2, is_complex => true,
        lane_user => 2, user => 3, last => true);
      constant one_c : q_stream_config_t := q_stream_config(
        format => c, channels => 1, samples_per_beat => 2, is_complex => true,
        lane_user => 2, user => 3, last => true);
      variable ins : master_vector(0 to 2);
      variable v : q_vector(0 to 7);
      variable sb : std_ulogic_vector(15 downto 0);
      variable m, one : master_t;
      variable z : q_complex_t;
      variable want : integer;
    begin
      -- Value 64 * input + 16 * channel + 4 * beat sample + part
      for i in ins'range
      loop
        for ch in 0 to 1
        loop
          for b in 0 to 1
          loop
            for k in 0 to 1
            loop
              v(lane_index(in_c, ch, b, k = 1)) := to_q(c, real(32 * i + 8 * ch + 2 * b + k - 64));
              sb(lane_index(in_c, ch, b, k = 1) * 2 + 1 downto lane_index(in_c, ch, b, k = 1) * 2)
                := std_ulogic_vector(to_unsigned((i + ch + b + k) mod 4, 2));
            end loop;
          end loop;
        end loop;
        ins(i) := transfer(in_c, v, user => std_ulogic_vector(to_unsigned(i + 1, 3)),
                           lane_users => sb, last => i = 0);
      end loop;

      m := merge_channels(in_c, ins, out_c);
      check("merged valid", is_valid(out_c, m));
      check("merged last", is_last(out_c, m));
      check("merged user", user(out_c, m) = "001");
      for i in ins'range
      loop
        for ch in 0 to 1
        loop
          for b in 0 to 1
          loop
            z := complex_sample(out_c, m, 2 * i + ch, b);
            want := 32 * i + 8 * ch + 2 * b - 64;
            check_q("merged re", c, z.re, to_q(c, real(want)));
            check_q("merged im", c, z.im, to_q(c, real(want + 1)));
            check("merged lane sideband",
                  lane_user(out_c, m, lane_index(out_c, 2 * i + ch, b, true))
                  = std_ulogic_vector(to_unsigned((i + ch + b + 1) mod 4, 2)));
          end loop;
        end loop;
      end loop;

      for i in ins'range
      loop
        ins(i) := transfer(in_c, v, valid => false);
      end loop;
      check("merged not valid", not is_valid(out_c, merge_channels(in_c, ins, out_c)));

      one := select_channels(out_c, m, one_c, 3);
      check("selected valid", is_valid(one_c, one));
      check("selected last", is_last(one_c, one));
      check("selected user", user(one_c, one) = "001");
      for b in 0 to 1
      loop
        z := complex_sample(one_c, one, 0, b);
        check_q("selected re", c, z.re, to_q(c, real(32 + 8 + 2 * b - 64)));
        check_q("selected im", c, z.im, to_q(c, real(32 + 8 + 2 * b - 63)));
        check("selected lane sideband", lane_user(one_c, one, lane_index(one_c, 0, b, false))
              = std_ulogic_vector(to_unsigned((2 + b) mod 4, 2)));
      end loop;
    end procedure;

  begin
    check_config;
    check_beats;
    check_single_lane;
    check_complex;
    check_canonical;
    check_layout;
    check_merge;

    log_info("All stream checks passed");
    terminate(0);
    wait;
  end process;

end;
