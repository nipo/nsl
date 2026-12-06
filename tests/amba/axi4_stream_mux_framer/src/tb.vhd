library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_data, nsl_amba, nsl_simulation;
use nsl_data.bytestream.all;
use nsl_amba.axi4_stream.all;
use nsl_amba.stream_mux.all;

-- Chunk framing alone, two ways.
--
-- A framer and a deframer back to back, on pseudo-random frames whose
-- bytes set user at random, with random stalls on both ends: the link is
-- checked frame by frame against the wire format, the channel byte by
-- byte against what was sent.
--
-- A deframer alone, fed with link frames it must drop (other channels,
-- credit, reserved headers, headers without a body) between ones it must
-- take.
entity tb is
end entity;

architecture sim of tb is

  constant frames_c : natural := 300;
  constant max_payload_c : natural := 16;

  signal clock_s, reset_n_s : std_ulogic;
  signal done_s : std_ulogic_vector(0 to 2);
  signal input_s, link_s, output_s : bus_t;
  signal crafted_s, decoded_s : bus_t;

  function mix(a, b : natural) return natural
  is
    variable x : unsigned(31 downto 0);
  begin
    x := to_unsigned(a, 32) xor rotate_left(to_unsigned(b + 16#5bd1#, 32), 16);
    x := resize(x * to_unsigned(16#045d9f3b#, 32), 32);
    x := x xor shift_right(x, 16);
    x := resize(x * to_unsigned(16#045d9f3b#, 32), 32);
    x := x xor shift_right(x, 16);
    return to_integer(x(30 downto 0));
  end function;

  function frame_len(f : natural) return positive is
  begin
    if f mod 10 = 0 then
      return 1;
    end if;
    return 1 + mix(f, 1) mod 70;
  end function;

  function data_at(f, i : natural) return byte is
  begin
    return std_ulogic_vector(to_unsigned(mix(f * 1000 + i, 2) mod 256, 8));
  end function;

  function user_at(f, i : natural) return std_ulogic is
  begin
    if mix(f * 1000 + i, 3) mod 9 = 0 then
      return '1';
    end if;
    return '0';
  end function;

  function stall(seed, salt : natural) return boolean is
  begin
    return mix(seed, salt) mod 4 = 0;
  end function;

begin

  source: process
    variable n : natural := 0;
  begin
    input_s.m <= transfer_defaults(channel_config_c);
    done_s(0) <= '0';
    wait until reset_n_s = '1';
    wait until falling_edge(clock_s);
    for f in 0 to frames_c - 1
    loop
      for i in 0 to frame_len(f) - 1
      loop
        while stall(n, 10) loop
          n := n + 1;
          wait until falling_edge(clock_s);
        end loop;
        n := n + 1;
        send(channel_config_c, clock_s, input_s.s, input_s.m,
             bytes => (0 => data_at(f, i)),
             user => (0 => user_at(f, i)),
             last => i = frame_len(f) - 1);
      end loop;
    end loop;
    done_s(0) <= '1';
    wait;
  end process;

  framer: nsl_amba.stream_mux.axi4_stream_mux_framer
    generic map(
      max_payload_c => max_payload_c,
      depth_c => 32
      )
    port map(
      clock_i => clock_s,
      reset_n_i => reset_n_s,
      in_i => input_s.m,
      in_o => input_s.s,
      out_o => link_s.m,
      out_i => link_s.s
      );

  -- The link, against the wire format and the stream it carries.
  link_check: process
    variable f, i : natural := 0;
    variable pos : natural := 0;
    variable prefixed, l : boolean := false;
    variable b : byte;
  begin
    wait until reset_n_s = '1';
    loop
      wait until rising_edge(clock_s);
      if is_valid(link_config_c, link_s.m)
        and is_ready(link_config_c, link_s.s) then
        b := bytes(link_config_c, link_s.m)(0);
        if pos = 0 and not prefixed and b = STREAM_MUX_USER_FIRST_C then
          prefixed := true;
          assert not is_last(link_config_c, link_s.m)
            report "link frame ends after a prefix" severity failure;
        elsif pos = 0 then
          assert b(7) = '0' and b(5 downto 0) = "000000"
            report "bad data header" severity failure;
          assert not is_last(link_config_c, link_s.m)
            report "link frame ends after its header" severity failure;
          l := b(6) = '1';
          pos := 1;
        else
          assert b = data_at(f, i)
            report "link carries a wrong byte" severity failure;
          if pos = 1 then
            assert prefixed = (user_at(f, i) = '1')
              report "user-on-first does not match user" severity failure;
          else
            assert user_at(f, i) = '0'
              report "a byte with user is not first in its chunk"
              severity failure;
          end if;
          assert pos <= max_payload_c
            report "chunk over max_payload_c" severity failure;
          i := i + 1;
          if is_last(link_config_c, link_s.m) then
            assert l = (i = frame_len(f))
              report "L does not match the end of the frame"
              severity failure;
            if l then
              f := f + 1;
              i := 0;
            end if;
            pos := 0;
            prefixed := false;
          else
            assert i < frame_len(f)
              report "chunk runs past the end of the frame"
              severity failure;
            pos := pos + 1;
          end if;
        end if;
      end if;
    end loop;
  end process;

  deframer: nsl_amba.stream_mux.axi4_stream_mux_deframer
    port map(
      clock_i => clock_s,
      reset_n_i => reset_n_s,
      in_i => link_s.m,
      in_o => link_s.s,
      out_o => output_s.m,
      out_i => output_s.s
      );

  sink: process
    variable beat : master_t;
    variable n : natural := 0;
  begin
    output_s.s <= accept(channel_config_c, false);
    done_s(1) <= '0';
    wait until reset_n_s = '1';
    wait until falling_edge(clock_s);
    for f in 0 to frames_c - 1
    loop
      for i in 0 to frame_len(f) - 1
      loop
        while stall(n, 20) loop
          n := n + 1;
          wait until falling_edge(clock_s);
        end loop;
        n := n + 1;
        receive(channel_config_c, clock_s, output_s.m, output_s.s, beat);
        assert bytes(channel_config_c, beat)(0) = data_at(f, i)
          report "frame " & integer'image(f) & " byte " & integer'image(i)
            & " corrupted"
          severity failure;
        assert user(channel_config_c, beat)(0) = user_at(f, i)
          report "frame " & integer'image(f) & " byte " & integer'image(i)
            & " user wrong"
          severity failure;
        assert is_last(channel_config_c, beat) = (i = frame_len(f) - 1)
          report "frame " & integer'image(f) & " byte " & integer'image(i)
            & " last wrong"
          severity failure;
      end loop;
    end loop;
    done_s(1) <= '1';
    wait;
  end process;

  crafted: process
    procedure frame(data : byte_string) is
    begin
      packet_send(link_config_c, clock_s, crafted_s.s, crafted_s.m, data);
    end procedure;
  begin
    crafted_s.m <= transfer_defaults(link_config_c);
    wait until reset_n_s = '1';
    wait until falling_edge(clock_s);
    frame(from_hex("05aabb"));       -- data for channel 5
    frame(from_hex("81000000ff"));   -- credit
    frame(from_hex("fe"));           -- sync
    frame(from_hex("40"));           -- header alone
    frame(from_hex("e0"));           -- prefix alone
    frame(from_hex("e041"));         -- prefix and header alone
    frame(from_hex("e0e04011"));     -- prefix twice
    frame(from_hex("e00022"));       -- user on first, not last
    frame(from_hex("004455"));       -- more of the frame
    frame(from_hex("4066"));         -- its end
    frame(from_hex("e04077"));       -- a frame of one byte with user
    wait;
  end process;

  deframer_alone: nsl_amba.stream_mux.axi4_stream_mux_deframer
    port map(
      clock_i => clock_s,
      reset_n_i => reset_n_s,
      in_i => crafted_s.m,
      in_o => crafted_s.s,
      out_o => decoded_s.m,
      out_i => decoded_s.s
      );

  decoded: process
    type expect_t is record
      data : byte;
      user : std_ulogic;
      last : boolean;
    end record;
    type expect_vector is array(natural range <>) of expect_t;
    constant expect_c : expect_vector := (
      (x"22", '1', false), (x"44", '0', false), (x"55", '0', false),
      (x"66", '0', true), (x"77", '1', true));
    variable beat : master_t;
  begin
    decoded_s.s <= accept(channel_config_c, false);
    done_s(2) <= '0';
    wait until reset_n_s = '1';
    wait until falling_edge(clock_s);
    for i in expect_c'range
    loop
      receive(channel_config_c, clock_s, decoded_s.m, decoded_s.s, beat);
      assert bytes(channel_config_c, beat)(0) = expect_c(i).data
        and user(channel_config_c, beat)(0) = expect_c(i).user
        and is_last(channel_config_c, beat) = expect_c(i).last
        report "crafted beat " & integer'image(i) & " wrong: " & to_string(channel_config_c, beat)
        severity failure;
    end loop;
    done_s(2) <= '1';
    wait;
  end process;

  watchdog: process
  begin
    wait for 5 ms;
    assert false report "timeout" severity failure;
    wait;
  end process;

  simdrv: nsl_simulation.driver.simulation_driver
    generic map(
      clock_count => 1,
      reset_count => 1,
      done_count => done_s'length
      )
    port map(
      clock_period(0) => 10 ns,
      reset_duration => (others => 32 ns),
      clock_o(0) => clock_s,
      reset_n_o(0) => reset_n_s,
      done_i => done_s
      );

end architecture;
