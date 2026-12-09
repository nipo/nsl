library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_fixed_point, nsl_data, nsl_simulation;
use nsl_fixed_point.fixed_point.all;
use nsl_fixed_point.serialization.all;
use nsl_data.bytestream.all;
use nsl_data.endian.all;
use nsl_data.text.all;
use nsl_simulation.logging.all;
use nsl_simulation.control.all;

entity tb is
end tb;

architecture arch of tb is

  constant formats_c : q_config_vector := (
    sq(3, -2), uq(3, -2), sq(11, 0), uq(0, -8), sq(-1, -4), uq(3, 2)
    );

  type serial_vector is array (natural range <>) of q_serial_t;

  constant serials_c : serial_vector := (
    q_serial,
    q_serial(padding => Q_PAD_ZERO),
    q_serial(padding => Q_PAD_DONT_CARE),
    q_serial(alignment => Q_ALIGN_LEFT),
    q_serial(alignment => Q_ALIGN_LEFT, padding => Q_PAD_DONT_CARE),
    q_serial(endian => ENDIAN_BIG),
    q_serial(bytes => 3),
    q_serial(bytes => 3, alignment => Q_ALIGN_LEFT, endian => ENDIAN_BIG),
    q_serial(coding => Q_CODING_OFFSET_BINARY),
    q_serial(bytes => 3, alignment => Q_ALIGN_LEFT, coding => Q_CODING_OFFSET_BINARY)
    );

  function value(c: q_config_t; i: natural) return q_t is
  begin
    return from_suv(c, std_ulogic_vector(to_unsigned(i, width(c))));
  end function;

begin

  process
    procedure check_bytes(what: string; got, expected: byte_string) is
    begin
      if got'length /= expected'length or not std_match(got, expected) then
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

    procedure check_layout is
      constant c6 : q_config_t := sq(3, -2);
      constant v6 : q_t := to_q(c6, -1.25);
      constant c12 : q_config_t := sq(11, 0);
      constant v12 : q_t := to_q(c12, -2.0);
      constant u12 : q_config_t := uq(11, 0);
      constant w12 : q_t := to_q(u12, 4094.0);
    begin
      -- -1.25 in sq(3,-2) is 111011
      check_bytes("extend", to_bytes(c6, q_serial, v6), from_hex("fb"));
      check_bytes("zero", to_bytes(c6, q_serial(padding => Q_PAD_ZERO), v6), from_hex("3b"));
      check_bytes("dont care", to_bytes(c6, q_serial(padding => Q_PAD_DONT_CARE), v6),
                  byte_string'(0 => "--111011"));
      check_bytes("left", to_bytes(c6, q_serial(alignment => Q_ALIGN_LEFT), v6), from_hex("ec"));
      check_bytes("left dont care",
                  to_bytes(c6, q_serial(alignment => Q_ALIGN_LEFT, padding => Q_PAD_DONT_CARE), v6),
                  byte_string'(0 => "111011--"));

      -- -2 in sq(11,0) is fffe
      check_bytes("le", to_bytes(c12, q_serial, v12), from_hex("feff"));
      check_bytes("be", to_bytes(c12, q_serial(endian => ENDIAN_BIG), v12), from_hex("fffe"));
      check_bytes("zero le", to_bytes(c12, q_serial(padding => Q_PAD_ZERO), v12), from_hex("fe0f"));
      check_bytes("left le", to_bytes(c12, q_serial(alignment => Q_ALIGN_LEFT), v12), from_hex("e0ff"));
      check_bytes("4 bytes le", to_bytes(c12, q_serial(bytes => 4), v12), from_hex("feffffff"));
      check_bytes("4 bytes left be",
                  to_bytes(c12, q_serial(bytes => 4, alignment => Q_ALIGN_LEFT, endian => ENDIAN_BIG), v12),
                  from_hex("ffe00000"));

      -- Unsigned values are never sign extended
      check_bytes("unsigned extend", to_bytes(u12, q_serial, w12), from_hex("fe0f"));

      check_bytes("vector",
                  to_bytes(c12, q_serial, q_vector'(v12, to_q(c12, 1.0), to_q(c12, -2048.0))),
                  from_hex("feff010000f8"));

      check_bytes("wide",
                  to_bytes(sq(63, 0), q_serial(endian => ENDIAN_BIG), to_q(sq(63, 0), -(2.0 ** 40))),
                  from_hex("ffffff0000000000"));

      -- Offset binary: -2048 is 000, 0 is 800, -2 is 7fe, never sign
      -- extended
      check_bytes("offset", to_bytes(c12, q_serial(coding => Q_CODING_OFFSET_BINARY), v12),
                  from_hex("fe07"));
      check_bytes("offset vector",
                  to_bytes(c12, q_serial(coding => Q_CODING_OFFSET_BINARY),
                           q_vector'(to_q(c12, -2048.0), to_q(c12, 0.0), to_q(c12, 2047.0))),
                  from_hex("00000008ff0f"));
      check_bytes("offset left be",
                  to_bytes(c6, q_serial(bytes => 2, alignment => Q_ALIGN_LEFT, endian => ENDIAN_BIG,
                                        coding => Q_CODING_OFFSET_BINARY), v6),
                  from_hex("6c00"));
      check_q("offset read", c12,
              from_bytes(c12, q_serial(coding => Q_CODING_OFFSET_BINARY), from_hex("fef7")), v12);

      -- Padding is not read back
      check_q("padding ignored", c12, from_bytes(c12, q_serial, from_hex("fe5f")), v12);
      check_q("left padding ignored", c12,
              from_bytes(c12, q_serial(alignment => Q_ALIGN_LEFT), from_hex("ebff")), v12);
    end procedure;

    procedure check_roundtrip is
      variable c : q_config_t;
      variable s : q_serial_t;
      variable all_values : q_vector(0 to 15);
      variable back : q_vector(0 to 15);
    begin
      for f in formats_c'range
      loop
        c := formats_c(f);
        for k in serials_c'range
        loop
          s := serials_c(k);
          next when s.coding = Q_CODING_OFFSET_BINARY and not c.is_signed;
          for i in 0 to 2 ** width(c) - 1
          loop
            check_q("roundtrip " & to_string(c), c,
                    from_bytes(c, s, to_bytes(c, s, value(c, i))), value(c, i));
          end loop;

          for i in all_values'range
          loop
            all_values(i) := value(c, (i * 37) mod 2 ** width(c));
          end loop;
          back := vector_from_bytes(c, s, to_bytes(c, s, all_values));
          for i in all_values'range
          loop
            check_q("vector roundtrip " & to_string(c), c, back(i), all_values(i));
          end loop;
        end loop;
      end loop;
    end procedure;

  begin
    assert container_bytes(sq(7, 0), q_serial) = 1 severity failure;
    assert container_bytes(sq(8, 0), q_serial) = 2 severity failure;
    assert container_bytes(uq(-1, -24), q_serial) = 3 severity failure;
    assert container_bytes(sq(8, 0), q_serial(bytes => 4)) = 4 severity failure;

    check_layout;
    check_roundtrip;

    log_info("All serialization checks passed");
    terminate(0);
    wait;
  end process;

end;
