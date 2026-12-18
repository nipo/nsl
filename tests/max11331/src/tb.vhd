library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_bnoc, nsl_adi, nsl_spi, nsl_io, nsl_simulation, nsl_data;
use nsl_adi.max11331.all;
use nsl_data.bytestream.all;
use nsl_simulation.logging.all;

-- MAX11331 poller sharing a framed transactor with a second master
-- through a framed arbiter. The ADC model keeps DOUT driven after a
-- frame until SCK falls again, the second slave drives MISO while
-- selected: a missing release corrupts the second master reads.
--
-- Samples must come in channel order with the values of the model,
-- each one announced by sampled_o, frames must start every period
-- cycles when the bus is free, and polling must stop while disabled
-- or with no channel enabled.
entity tb is
end tb;

architecture arch of tb is

  constant period_c : natural := 120;

  signal clock_s, reset_n_s : std_ulogic;
  signal done_s : std_ulogic_vector(0 to 0);

  signal poller_cmd_s, poller_rsp_s : nsl_bnoc.framed.framed_bus;
  signal host_cmd_s, host_rsp_s : nsl_bnoc.framed.framed_bus;
  signal cmd_s, rsp_s : nsl_bnoc.framed.framed_bus;
  signal sck_s, mosi_s, miso_s : std_logic;
  signal cs_n_o_s : nsl_io.io.opendrain_vector(0 to 3);
  signal mosi_o_s : nsl_io.io.tristated;

  signal enable_s : std_ulogic := '1';
  signal channels_s : std_ulogic_vector(0 to channel_count_c-1);
  signal period_s : unsigned(15 downto 0);
  signal sampled_s : std_ulogic;
  signal sample_s : sample_t;

  -- Monitor results
  signal samples_s, sampled_count_s : natural := 0;
  signal interval_s : natural := 0;

  function model_value(channel : natural) return unsigned
  is
  begin
    return to_unsigned(channel * 16#111#, 12) xor x"0a5";
  end function;

  function next_set(cur : natural; mask : std_ulogic_vector) return natural
  is
    variable c : natural := cur;
  begin
    for i in 0 to channel_count_c-1
    loop
      c := (c + 1) mod channel_count_c;
      if mask(c) = '1' then
        return c;
      end if;
    end loop;
    return cur;
  end function;

begin

  poller: nsl_adi.max11331.max11331_framed_poller
    generic map(
      slave_no_c => 0,
      release_slave_no_c => 3,
      -- 60 MHz clock, 15 MHz SCK
      divisor_c => sck_divisor(60.0e6, 15.0e6)
      )
    port map(
      reset_n_i => reset_n_s,
      clock_i => clock_s,
      enable_i => enable_s,
      channels_i => channels_s,
      period_i => period_s,
      cmd_o => poller_cmd_s.req,
      cmd_i => poller_cmd_s.ack,
      rsp_i => poller_rsp_s.req,
      rsp_o => poller_rsp_s.ack,
      sampled_o => sampled_s,
      sample_o => sample_s
      );

  arbiter: nsl_bnoc.framed.framed_arbitrer
    generic map(
      source_count => 2
      )
    port map(
      p_resetn => reset_n_s,
      p_clk => clock_s,
      p_cmd_val(0) => poller_cmd_s.req,
      p_cmd_val(1) => host_cmd_s.req,
      p_cmd_ack(0) => poller_cmd_s.ack,
      p_cmd_ack(1) => host_cmd_s.ack,
      p_rsp_val(0) => poller_rsp_s.req,
      p_rsp_val(1) => host_rsp_s.req,
      p_rsp_ack(0) => poller_rsp_s.ack,
      p_rsp_ack(1) => host_rsp_s.ack,
      p_target_cmd_val => cmd_s.req,
      p_target_cmd_ack => cmd_s.ack,
      p_target_rsp_val => rsp_s.req,
      p_target_rsp_ack => rsp_s.ack
      );

  transactor: nsl_spi.transactor.spi_framed_transactor
    generic map(
      slave_count_c => 4
      )
    port map(
      clock_i => clock_s,
      reset_n_i => reset_n_s,
      sck_o => sck_s,
      cs_n_o => cs_n_o_s,
      mosi_o => mosi_o_s,
      miso_i => miso_s,
      cmd_i => cmd_s.req,
      cmd_o => cmd_s.ack,
      rsp_o => rsp_s.req,
      rsp_i => rsp_s.ack
      );

  mosi_s <= mosi_o_s.v when mosi_o_s.en = '1' else 'Z';

  -- MAX11331 model, SPI mode 3, manual mode with channel id: CS fall
  -- converts the channel requested by the previous frame, DOUT changes
  -- on SCK falls, DIN is sampled on SCK rises. DOUT is driven from
  -- power-up until the first frame and after each frame until the
  -- next SCK fall.
  adc_model: process
    variable req, result : std_ulogic_vector(15 downto 0);
    variable pending : natural := 0;
    variable bits : natural;
  begin
    miso_s <= '0';
    wait until reset_n_s = '1';
    loop
      wait until cs_n_o_s(0).drain_n = '0';
      assert sck_s = '1'
        report "SCK not idle high at select" severity failure;
      result := std_ulogic_vector(to_unsigned(pending, 4)) & std_ulogic_vector(model_value(pending));
      bits := 0;
      loop
        wait until falling_edge(sck_s) or cs_n_o_s(0).drain_n = '1';
        exit when cs_n_o_s(0).drain_n = '1';
        if bits < 16 then
          miso_s <= result(15 - bits);
        else
          miso_s <= '0';
        end if;
        wait until rising_edge(sck_s) or cs_n_o_s(0).drain_n = '1';
        exit when cs_n_o_s(0).drain_n = '1';
        req := req(14 downto 0) & mosi_s;
        bits := bits + 1;
      end loop;
      assert bits = 16
        report "MAX11331 frame of " & integer'image(bits) & " bits"
        severity failure;
      assert req(15 downto 11) = "00001" and req(6 downto 0) = "0000100"
        report "Not a manual request with channel id: " & nsl_data.text.to_hex_string(req)
        severity failure;
      pending := to_integer(unsigned(req(10 downto 7)));
      wait until falling_edge(sck_s);
      miso_s <= 'Z';
    end loop;
  end process;

  other_model: miso_s <= '1' when cs_n_o_s(1).drain_n = '0' else 'Z';

  monitor: process
    variable last_channel : integer := -1;
    variable last_sampled : natural := 0;
    variable cycle : natural := 0;
    variable pending_sampled : boolean := false;
    variable mask : std_ulogic_vector(channels_s'range) := (others => '0');
    variable mask_changed : boolean := false;
  begin
    wait until rising_edge(clock_s);
    cycle := cycle + 1;

    if channels_s /= mask then
      mask := channels_s;
      last_channel := -1;
      mask_changed := true;
    end if;
    if enable_s = '0' then
      last_channel := -1;
    end if;

    if sampled_s = '1' then
      assert not pending_sampled
        report "Two samplings without a sample" severity failure;
      pending_sampled := true;
      interval_s <= cycle - last_sampled;
      last_sampled := cycle;
      sampled_count_s <= sampled_count_s + 1;
    end if;

    if sample_s.strobe = '1' then
      assert pending_sampled
        report "Sample without sampling" severity failure;
      pending_sampled := false;
      assert sample_s.value = model_value(to_integer(sample_s.channel))
        report "Channel " & integer'image(to_integer(sample_s.channel))
        & " reads " & nsl_data.text.to_hex_string(std_ulogic_vector(sample_s.value))
        severity failure;
      assert mask_changed or channels_s(to_integer(sample_s.channel)) = '1'
        report "Disabled channel " & integer'image(to_integer(sample_s.channel))
        severity failure;
      if last_channel >= 0 then
        assert to_integer(sample_s.channel) = next_set(last_channel, channels_s)
          report "Channel " & integer'image(to_integer(sample_s.channel))
          & " after " & integer'image(last_channel)
          severity failure;
      end if;
      last_channel := to_integer(sample_s.channel);
      mask_changed := false;
      samples_s <= samples_s + 1;
    end if;
  end process;

  stimulus: process
    variable rsp : byte_string(0 to 15);
    variable rsp_len : natural;
    variable start : natural;

    procedure wait_samples(count : natural) is
      variable target : natural;
    begin
      target := samples_s + count;
      while samples_s < target
      loop
        wait until rising_edge(clock_s);
      end loop;
    end procedure;

    procedure check_interval(min, max : natural; what : string) is
    begin
      for i in 1 to 8
      loop
        wait until rising_edge(clock_s) and sampled_s = '1';
        wait until rising_edge(clock_s);
        assert interval_s >= min and interval_s <= max
          report what & ": sampling interval of " & integer'image(interval_s) & " cycles"
          severity failure;
      end loop;
      log_info(what & ": sampling every " & integer'image(interval_s) & " cycles");
    end procedure;

    -- Host frame: reads two bytes from slave 1, which drives ones
    procedure host_frame is
      constant frame_c : byte_string := nsl_spi.transactor.spi_div(3)
                                        & nsl_spi.transactor.spi_select(1, mode => 0)
                                        & nsl_spi.transactor.spi_shift(from_hex("0000"), true)
                                        & from_hex("07");
      variable sent : natural := 0;
      variable done : boolean := false;
    begin
      rsp_len := 0;
      host_rsp_s.ack.ready <= '1';
      while not done
      loop
        if sent <= frame_c'right then
          host_cmd_s.req.valid <= '1';
          host_cmd_s.req.data <= frame_c(sent);
          if sent = frame_c'right then
            host_cmd_s.req.last <= '1';
          else
            host_cmd_s.req.last <= '0';
          end if;
        else
          host_cmd_s.req.valid <= '0';
        end if;
        wait until rising_edge(clock_s);
        if host_cmd_s.req.valid = '1' and host_cmd_s.ack.ready = '1' then
          sent := sent + 1;
        end if;
        if host_rsp_s.req.valid = '1' then
          rsp(rsp_len) := host_rsp_s.req.data;
          rsp_len := rsp_len + 1;
          done := host_rsp_s.req.last = '1';
        end if;
      end loop;
      host_cmd_s.req.valid <= '0';
      host_rsp_s.ack.ready <= '0';

      assert rsp_len = 7
        report "Host response of " & integer'image(rsp_len) & " bytes"
        severity failure;
      assert rsp(4) = x"ff" and rsp(5) = x"ff"
        report "Host read " & nsl_data.text.to_hex_string(rsp(4 to 5))
        severity failure;
    end procedure;

  begin
    done_s <= "0";
    host_cmd_s.req.valid <= '0';
    host_rsp_s.ack.ready <= '0';
    channels_s <= (0 => '1', 2 => '1', 5 => '1', 15 => '1', others => '0');
    period_s <= to_unsigned(period_c, period_s'length);
    wait until reset_n_s = '1';

    wait_samples(10);
    check_interval(period_c, period_c, "Paced");

    for i in 1 to 4
    loop
      host_frame;
      wait for 300 ns;
    end loop;
    wait_samples(8);
    log_info("Host frames interleave with polling");

    enable_s <= '0';
    wait for 5 us;
    start := samples_s;
    wait for 20 us;
    assert samples_s = start
      report "Polling while disabled" severity failure;
    enable_s <= '1';
    wait_samples(8);
    log_info("Polling holds while disabled");

    channels_s <= (7 => '1', others => '0');
    period_s <= (others => '0');
    wait_samples(4);
    check_interval(1, period_c, "Back to back");

    channels_s <= (others => '0');
    wait for 5 us;
    start := sampled_count_s;
    wait for 20 us;
    assert sampled_count_s = start
      report "Polling with no channel" severity failure;
    log_info("No channel, no frame");

    done_s <= "1";
    wait;
  end process;

  watchdog: process
  begin
    wait for 2 ms;
    assert false report "Timeout" severity failure;
    wait;
  end process;

  driver: nsl_simulation.driver.simulation_driver
    generic map(
      clock_count => 1,
      reset_count => 1,
      done_count => 1
      )
    port map(
      clock_period(0) => 16667 ps,
      reset_duration(0) => 50 ns,
      reset_n_o(0) => reset_n_s,
      clock_o(0) => clock_s,
      done_i => done_s
      );

end architecture;
