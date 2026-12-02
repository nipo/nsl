library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_data, nsl_simulation, nsl_amba;
use nsl_data.bytestream.all;
use nsl_data.endian.all;
use nsl_data.prbs.all;
use nsl_data.crc.all;
use nsl_data.text.all;
use nsl_simulation.assertions.all;
use nsl_simulation.logging.all;

entity tb is
end tb;

architecture arch of tb is
begin

  b: process
    use nsl_amba.axi4_mm.all;
    constant ctxt: log_context := "AXI4 MM 4 burst";

    constant c: config_t := config(32, 32, max_length => 16);
    constant a: address_t := address(c, addr => x"00000000", len_m1 => x"3");
    variable t: transaction_t;
  begin
    log_info(ctxt, to_string(c));

    t := transaction(c, a);

    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "A0", address(c, t), x"00000000", FAILURE);
    assert_equal(ctxt, "V0", is_valid(c, t), true, FAILURE);
    assert_equal(ctxt, "L0", is_last(c, t), false, FAILURE);

    t := step(c, t);
    
    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "A1", address(c, t), x"00000004", FAILURE);
    assert_equal(ctxt, "V1", is_valid(c, t), true, FAILURE);
    assert_equal(ctxt, "L1", is_last(c, t), false, FAILURE);

    t := step(c, t);
    
    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "A2", address(c, t), x"00000008", FAILURE);
    assert_equal(ctxt, "V2", is_valid(c, t), true, FAILURE);
    assert_equal(ctxt, "L2", is_last(c, t), false, FAILURE);

    t := step(c, t);
    
    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "A3", address(c, t), x"0000000c", FAILURE);
    assert_equal(ctxt, "V3", is_valid(c, t), true, FAILURE);
    assert_equal(ctxt, "L3", is_last(c, t), true, FAILURE);

    t := step(c, t);

    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "End", is_valid(c, t), false, FAILURE);

    log_info(ctxt, "done");
    wait;
  end process;

  w: process
    use nsl_amba.axi4_mm.all;
    constant ctxt: log_context := "AXI4 MM 4 wrap burst";

    constant c: config_t := config(32, 32, max_length => 16, burst => true);
    constant a: address_t := address(c, addr => x"00000004", len_m1 => x"3", burst => BURST_WRAP);
    variable t: transaction_t;
  begin
    log_info(ctxt, to_string(c));

    t := transaction(c, a);

    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "A0", address(c, t), x"00000004", FAILURE);
    assert_equal(ctxt, "V0", is_valid(c, t), true, FAILURE);
    assert_equal(ctxt, "L0", is_last(c, t), false, FAILURE);

    t := step(c, t);
    
    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "A1", address(c, t), x"00000008", FAILURE);
    assert_equal(ctxt, "V1", is_valid(c, t), true, FAILURE);
    assert_equal(ctxt, "L1", is_last(c, t), false, FAILURE);

    t := step(c, t);
    
    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "A2", address(c, t), x"0000000c", FAILURE);
    assert_equal(ctxt, "V2", is_valid(c, t), true, FAILURE);
    assert_equal(ctxt, "L2", is_last(c, t), false, FAILURE);

    t := step(c, t);
    
    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "A3", address(c, t), x"00000000", FAILURE);
    assert_equal(ctxt, "V3", is_valid(c, t), true, FAILURE);
    assert_equal(ctxt, "L3", is_last(c, t), true, FAILURE);

    t := step(c, t);

    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "End", is_valid(c, t), false, FAILURE);

    log_info(ctxt, "done");
    wait;
  end process;

  w32: process
    use nsl_amba.axi4_mm.all;
    constant ctxt: log_context := "AXI4 MM 4 wrap32 burst";

    constant c: config_t := config(32, 64, max_length => 16, burst => true, size => true);
    constant a: address_t := address(c, addr => x"deadbee8", len_m1 => x"f", burst => BURST_WRAP, size_l2 => "010");
    variable t: transaction_t;
  begin
    log_info(ctxt, to_string(c));

    t := transaction(c, a);

    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "A0", address(c, t), x"deadbee8", FAILURE);
    assert_equal(ctxt, "V0", is_valid(c, t), true, FAILURE);
    assert_equal(ctxt, "L0", is_last(c, t), false, FAILURE);

    t := step(c, t);
    
    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "A1", address(c, t), x"deadbeec", FAILURE);
    assert_equal(ctxt, "V1", is_valid(c, t), true, FAILURE);
    assert_equal(ctxt, "L1", is_last(c, t), false, FAILURE);

    t := step(c, t);
    
    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "A2", address(c, t), x"deadbef0", FAILURE);
    assert_equal(ctxt, "V2", is_valid(c, t), true, FAILURE);
    assert_equal(ctxt, "L2", is_last(c, t), false, FAILURE);

    t := step(c, t);
    
    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "A3", address(c, t), x"deadbef4", FAILURE);
    assert_equal(ctxt, "V3", is_valid(c, t), true, FAILURE);
    assert_equal(ctxt, "L3", is_last(c, t), false, FAILURE);

    t := step(c, t);
    
    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "A4", address(c, t), x"deadbef8", FAILURE);
    assert_equal(ctxt, "V4", is_valid(c, t), true, FAILURE);
    assert_equal(ctxt, "L4", is_last(c, t), false, FAILURE);

    t := step(c, t);
    
    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "A5", address(c, t), x"deadbefc", FAILURE);
    assert_equal(ctxt, "V5", is_valid(c, t), true, FAILURE);
    assert_equal(ctxt, "L5", is_last(c, t), false, FAILURE);

    t := step(c, t);
    
    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "A6", address(c, t), x"deadbec0", FAILURE);
    assert_equal(ctxt, "V6", is_valid(c, t), true, FAILURE);
    assert_equal(ctxt, "L6", is_last(c, t), false, FAILURE);

    t := step(c, t);
    
    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "A7", address(c, t), x"deadbec4", FAILURE);
    assert_equal(ctxt, "V7", is_valid(c, t), true, FAILURE);
    assert_equal(ctxt, "L7", is_last(c, t), false, FAILURE);

    t := step(c, t);
    
    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "A8", address(c, t), x"deadbec8", FAILURE);
    assert_equal(ctxt, "V8", is_valid(c, t), true, FAILURE);
    assert_equal(ctxt, "L8", is_last(c, t), false, FAILURE);

    t := step(c, t);
    
    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "A9", address(c, t), x"deadbecc", FAILURE);
    assert_equal(ctxt, "V9", is_valid(c, t), true, FAILURE);
    assert_equal(ctxt, "L9", is_last(c, t), false, FAILURE);

    t := step(c, t);
    
    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "A10", address(c, t), x"deadbed0", FAILURE);
    assert_equal(ctxt, "V10", is_valid(c, t), true, FAILURE);
    assert_equal(ctxt, "L10", is_last(c, t), false, FAILURE);

    t := step(c, t);
    
    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "A11", address(c, t), x"deadbed4", FAILURE);
    assert_equal(ctxt, "V11", is_valid(c, t), true, FAILURE);
    assert_equal(ctxt, "L11", is_last(c, t), false, FAILURE);

    t := step(c, t);
    
    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "A12", address(c, t), x"deadbed8", FAILURE);
    assert_equal(ctxt, "V12", is_valid(c, t), true, FAILURE);
    assert_equal(ctxt, "L12", is_last(c, t), false, FAILURE);

    t := step(c, t);
    
    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "A13", address(c, t), x"deadbedc", FAILURE);
    assert_equal(ctxt, "V13", is_valid(c, t), true, FAILURE);
    assert_equal(ctxt, "L13", is_last(c, t), false, FAILURE);

    t := step(c, t);
    
    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "A14", address(c, t), x"deadbee0", FAILURE);
    assert_equal(ctxt, "V14", is_valid(c, t), true, FAILURE);
    assert_equal(ctxt, "L14", is_last(c, t), false, FAILURE);

    t := step(c, t);
    
    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "A15", address(c, t), x"deadbee4", FAILURE);
    assert_equal(ctxt, "V15", is_valid(c, t), true, FAILURE);
    assert_equal(ctxt, "L15", is_last(c, t), true, FAILURE);

    t := step(c, t);

    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "End", is_valid(c, t), false, FAILURE);

    log_info(ctxt, "done");
    wait;
  end process;

  w16: process
    use nsl_amba.axi4_mm.all;
    constant ctxt: log_context := "AXI4 MM 2 wrap32 burst";

    constant c: config_t := config(32, 64, max_length => 16, burst => true, size => true);
    constant a: address_t := address(c, addr => x"deadbee8", len_m1 => x"f", burst => BURST_WRAP, size_l2 => "001");
    variable t: transaction_t;
  begin
    log_info(ctxt, to_string(c));

    t := transaction(c, a);

    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "A0", address(c, t), x"deadbee8", FAILURE);
    assert_equal(ctxt, "V0", is_valid(c, t), true, FAILURE);
    assert_equal(ctxt, "L0", is_last(c, t), false, FAILURE);

    t := step(c, t);
    
    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "A1", address(c, t), x"deadbeea", FAILURE);
    assert_equal(ctxt, "V1", is_valid(c, t), true, FAILURE);
    assert_equal(ctxt, "L1", is_last(c, t), false, FAILURE);

    t := step(c, t);
    
    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "A2", address(c, t), x"deadbeec", FAILURE);
    assert_equal(ctxt, "V2", is_valid(c, t), true, FAILURE);
    assert_equal(ctxt, "L2", is_last(c, t), false, FAILURE);

    t := step(c, t);
    
    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "A3", address(c, t), x"deadbeee", FAILURE);
    assert_equal(ctxt, "V3", is_valid(c, t), true, FAILURE);
    assert_equal(ctxt, "L3", is_last(c, t), false, FAILURE);

    t := step(c, t);
    
    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "A4", address(c, t), x"deadbef0", FAILURE);
    assert_equal(ctxt, "V4", is_valid(c, t), true, FAILURE);
    assert_equal(ctxt, "L4", is_last(c, t), false, FAILURE);

    t := step(c, t);
    
    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "A5", address(c, t), x"deadbef2", FAILURE);
    assert_equal(ctxt, "V5", is_valid(c, t), true, FAILURE);
    assert_equal(ctxt, "L5", is_last(c, t), false, FAILURE);

    t := step(c, t);
    
    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "A6", address(c, t), x"deadbef4", FAILURE);
    assert_equal(ctxt, "V6", is_valid(c, t), true, FAILURE);
    assert_equal(ctxt, "L6", is_last(c, t), false, FAILURE);

    t := step(c, t);
    
    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "A7", address(c, t), x"deadbef6", FAILURE);
    assert_equal(ctxt, "V7", is_valid(c, t), true, FAILURE);
    assert_equal(ctxt, "L7", is_last(c, t), false, FAILURE);

    t := step(c, t);
    
    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "A8", address(c, t), x"deadbef8", FAILURE);
    assert_equal(ctxt, "V8", is_valid(c, t), true, FAILURE);
    assert_equal(ctxt, "L8", is_last(c, t), false, FAILURE);

    t := step(c, t);
    
    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "A9", address(c, t), x"deadbefa", FAILURE);
    assert_equal(ctxt, "V9", is_valid(c, t), true, FAILURE);
    assert_equal(ctxt, "L9", is_last(c, t), false, FAILURE);

    t := step(c, t);
    
    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "A10", address(c, t), x"deadbefc", FAILURE);
    assert_equal(ctxt, "V10", is_valid(c, t), true, FAILURE);
    assert_equal(ctxt, "L10", is_last(c, t), false, FAILURE);

    t := step(c, t);
    
    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "A11", address(c, t), x"deadbefe", FAILURE);
    assert_equal(ctxt, "V11", is_valid(c, t), true, FAILURE);
    assert_equal(ctxt, "L11", is_last(c, t), false, FAILURE);

    t := step(c, t);
    
    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "A12", address(c, t), x"deadbee0", FAILURE);
    assert_equal(ctxt, "V12", is_valid(c, t), true, FAILURE);
    assert_equal(ctxt, "L12", is_last(c, t), false, FAILURE);

    t := step(c, t);
    
    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "A13", address(c, t), x"deadbee2", FAILURE);
    assert_equal(ctxt, "V13", is_valid(c, t), true, FAILURE);
    assert_equal(ctxt, "L13", is_last(c, t), false, FAILURE);

    t := step(c, t);
    
    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "A14", address(c, t), x"deadbee4", FAILURE);
    assert_equal(ctxt, "V14", is_valid(c, t), true, FAILURE);
    assert_equal(ctxt, "L14", is_last(c, t), false, FAILURE);

    t := step(c, t);
    
    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "A15", address(c, t), x"deadbee6", FAILURE);
    assert_equal(ctxt, "V15", is_valid(c, t), true, FAILURE);
    assert_equal(ctxt, "L15", is_last(c, t), true, FAILURE);

    t := step(c, t);

    log_info(ctxt, to_string(c, t));

    assert_equal(ctxt, "End", is_valid(c, t), false, FAILURE);

    log_info(ctxt, "done");
    wait;
  end process;

  address_serializer: process
    use nsl_amba.axi4_mm.all;
    procedure address_serializer_torture(cfg: config_t; loops: integer)
    is
      variable serin_v, serout_v, ser_incr_v, ser_wrap_v, ser_inval_v: std_ulogic_vector(address_vector_length(cfg)-1 downto 0);
      variable state_v : prbs_state(30 downto 0) := x"deadbee"&"111";
      variable incr_pos, wrap_pos : integer := -1;
      variable has_burst: boolean := false;
    begin
      -- Serialize all-zero vectors where burst is incr and wrap, this
      -- should expose the position of these two bits in encoded vector,
      -- in a way we can skip when the PRBS gives us an invalid value
      -- where burst = "11".
      ser_incr_v := vector_pack(cfg, address(cfg, burst => BURST_INCR, valid => false, size_l2 => "000"));
      ser_wrap_v := vector_pack(cfg, address(cfg, burst => BURST_WRAP, valid => false, size_l2 => "000"));

      for i in ser_incr_v'range
      loop
        if ser_incr_v(i) = '1' then incr_pos := i; has_burst := true; end if;
        if ser_wrap_v(i) = '1' then wrap_pos := i; end if;
      end loop;

      if has_burst then
        ser_inval_v := (others => '-');
        ser_inval_v(incr_pos) := '1';
        ser_inval_v(wrap_pos) := '1';
      else
        ser_inval_v := (others => '0');
      end if;

--      log_info(to_string(cfg), "Inval vector: " & to_string(ser_inval_v));

      for i in 0 to loops-1
      loop
        serin_v := prbs_bit_string(state_v, prbs31, serin_v'length);

        if std_match(serin_v, ser_inval_v) then
          -- Ensure invalid burst value is not used.
          serin_v(incr_pos) := '0';
        end if;

        serout_v := vector_pack(cfg, address_vector_unpack(cfg, serin_v));
        if serin_v /= serout_v then
          log_info("Hint: "&to_string(serin_v xor serout_v)&" "&to_string(cfg, address_vector_unpack(cfg, serin_v xor serout_v)));
        end if;
        assert_equal(to_string(cfg)&" A", serin_v, serout_v, failure);

        state_v := prbs_forward(state_v, prbs31, serin_v'length);
      end loop;

      log_info(to_string(cfg) & " address torture OK");
    end procedure;

    procedure write_data_serializer_torture(cfg: config_t; loops: integer)
    is
      variable serin_v, serout_v: std_ulogic_vector(write_data_vector_length(cfg)-1 downto 0);
      variable state_v : prbs_state(30 downto 0) := x"deadbee"&"111";
    begin
      for i in 0 to loops-1
      loop
        serin_v := prbs_bit_string(state_v, prbs31, serin_v'length);
        serout_v := vector_pack(cfg, write_data_vector_unpack(cfg, serin_v));
        if serin_v /= serout_v then
          log_info("Hint: "&to_string(serin_v xor serout_v)&" "&to_string(cfg, write_data_vector_unpack(cfg, serin_v xor serout_v)));
        end if;
        assert_equal(to_string(cfg)&" W", serin_v, serout_v, failure);

        state_v := prbs_forward(state_v, prbs31, serin_v'length);
      end loop;

      log_info(to_string(cfg) & " write data torture OK");
    end procedure;

    procedure write_response_serializer_torture(cfg: config_t; loops: integer)
    is
      variable serin_v, serout_v: std_ulogic_vector(write_response_vector_length(cfg)-1 downto 0);
      variable state_v : prbs_state(30 downto 0) := x"deadbee"&"111";
    begin
      for i in 0 to loops-1
      loop
        serin_v := prbs_bit_string(state_v, prbs31, serin_v'length);
        serout_v := vector_pack(cfg, write_response_vector_unpack(cfg, serin_v));
        if serin_v /= serout_v then
          log_info("Hint: "&to_string(serin_v xor serout_v)&" "&to_string(cfg, write_response_vector_unpack(cfg, serin_v xor serout_v)));
        end if;
        assert_equal(to_string(cfg)&" B", serin_v, serout_v, failure);

        state_v := prbs_forward(state_v, prbs31, serin_v'length);
      end loop;

      log_info(to_string(cfg) & " write response torture OK");
    end procedure;

    procedure read_data_serializer_torture(cfg: config_t; loops: integer)
    is
      variable serin_v, serout_v: std_ulogic_vector(read_data_vector_length(cfg)-1 downto 0);
      variable state_v : prbs_state(30 downto 0) := x"deadbee"&"111";
    begin
      for i in 0 to loops-1
      loop
        serin_v := prbs_bit_string(state_v, prbs31, serin_v'length);
        serout_v := vector_pack(cfg, read_data_vector_unpack(cfg, serin_v));
        if serin_v /= serout_v then
          log_info("Hint: "&to_string(serin_v xor serout_v)&" "&to_string(cfg, read_data_vector_unpack(cfg, serin_v xor serout_v)));
        end if;
        assert_equal(to_string(cfg)&" R", serin_v, serout_v, failure);

        state_v := prbs_forward(state_v, prbs31, serin_v'length);
      end loop;

      log_info(to_string(cfg) & " read data torture OK");
    end procedure;

    procedure serializer_torture(cfg: config_t; loops: integer)
    is
    begin
      address_serializer_torture(cfg, loops);
      write_data_serializer_torture(cfg, loops);
      write_response_serializer_torture(cfg, loops);
      read_data_serializer_torture(cfg, loops);
    end procedure;
  begin
    serializer_torture(config(40, 32, max_length => 16, cache => true), 128);
    serializer_torture(config(16, 32, max_length => 16, id_width => 2, user_width => 3, burst => true), 128);
    serializer_torture(config(16, 32, max_length => 16, region => true, user_width => 3), 128);
    serializer_torture(config(16, 32, qos => true, lock => true, user_width => 3, burst => true), 128);
    serializer_torture(config(16, 64, size => true, max_length => 128, user_width => 3, burst => true), 128);

    wait;
  end process;

  user_default: process
    use nsl_amba.axi4_mm.all;
    constant ctxt: log_context := "AXI4 MM user default";

    constant none_c: config_t := config(32, 32, user_width => 4);
    constant both_c: config_t := config(32, 32, user_width => 8, user_default => x"e0");
    constant implied_c: config_t := config(32, 32, user_default => "101");
  begin
    assert_equal(ctxt, "none width", none_c.user_width, 4, FAILURE);
    assert_equal(ctxt, "both width", both_c.user_width, 8, FAILURE);
    assert_equal(ctxt, "implied width", implied_c.user_width, 3, FAILURE);

    assert_equal(ctxt, "none aw", user(none_c, address_defaults(none_c)), "----", FAILURE);
    assert_equal(ctxt, "both aw", user(both_c, address_defaults(both_c)), x"e0", FAILURE);
    assert_equal(ctxt, "both ar", user(both_c, address(both_c, addr => x"00001000")), x"e0", FAILURE);
    assert_equal(ctxt, "both override", user(both_c, address(both_c, user => x"12")), x"12", FAILURE);
    assert_equal(ctxt, "both w", user(both_c, write_data_defaults(both_c)), x"e0", FAILURE);
    assert_equal(ctxt, "both b", user(both_c, write_response_defaults(both_c)), x"e0", FAILURE);
    assert_equal(ctxt, "both r", user(both_c, read_data_defaults(both_c)), x"e0", FAILURE);
    assert_equal(ctxt, "implied aw", user(implied_c, address_defaults(implied_c)), "101", FAILURE);

    log_info(ctxt, "OK");
    wait;
  end process;
  
end;
