library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

library nsl_bnoc;

-- Analog Devices (formerly Maxim) MAX11329 to MAX11332, 8 or 16
-- channel SAR ADCs with an SPI interface. Only MAX11331 (16 channels,
-- 12 bits) is described, MAX11332 (10 bits) returns the same frames
-- with the code left aligned in 12 bits.
--
-- The device works in SPI mode 3. Each 16-bit frame writes a register
-- and returns a conversion result. The CS falling edge samples the
-- input converted during the frame, the channel converted being the
-- one requested by the previous ADC mode control write (manual mode).
--
-- DOUT is driven from power-up until the first frame, and after each
-- frame until SCK falls again, whatever CS: on a shared bus, each
-- frame must be followed by an SCK falling edge with no device
-- selected.
package max11331 is

  constant channel_count_c : natural := 16;

  type sample_t is record
    -- Channel of the result, as reported by the device
    channel : unsigned(3 downto 0);
    -- Straight binary code (unipolar, single ended defaults)
    value : unsigned(11 downto 0);
    -- Asserted for a cycle when a sample is reported
    strobe : std_ulogic;
  end record;

  constant sample_none_c : sample_t := (
    channel => (others => '0'),
    value => (others => '0'),
    strobe => '0'
    );

  -- Transactor divisor for the fastest SCK at or below sck_hz, from
  -- the transactor clock (SCK = clock_hz / (2 * divisor)). The device
  -- accepts up to 48 MHz, board level shifters usually less.
  function sck_divisor(clock_hz : real; sck_hz : real := 48.0e6)
    return natural;

  -- Converts the enabled channels of a MAX11331 in turn through an
  -- nsl_spi framed transactor, possibly shared with other devices
  -- behind a framed arbiter.
  --
  -- Every conversion is a self-contained command frame: clock divisor,
  -- select (mode 3), ADC mode control write in manual mode requesting
  -- the next channel with its channel id, then a single SCK fall on
  -- release_slave_no_c to release DOUT, and unselect. An arbiter may
  -- give the bus to another master between two frames.
  --
  -- A frame starts at most every period_i cycles, as soon as the bus
  -- is free, so samples are not strictly periodic: sampled_o pulses
  -- when the transactor acknowledges the selection of the device,
  -- a fixed few cycles before CS falls and samples the input. The
  -- sample taken this way is reported by sample_o at the end of the
  -- same frame, its channel is the one the device tells.
  --
  -- The poller never configures the device and relies on its reset
  -- defaults (unipolar, single ended, internal reference unless
  -- configured otherwise). Another master on the bus may configure it,
  -- holding the poller with enable_i meanwhile; a frame in progress is
  -- always completed. The first frame after enable_i rises returns the
  -- result of a request the poller did not make, it is not reported.
  component max11331_framed_poller is
    generic(
      -- Chip select of the device on the transactor
      slave_no_c : natural range 0 to 6;
      -- Chip select wired to no device, selected for the DOUT release
      -- SCK fall. It must be below the slave count of the transactor
      -- for it to take the SPI mode.
      release_slave_no_c : natural range 0 to 6;
      -- SCK = clock_i / (2 * divisor_c), see sck_divisor()
      divisor_c : natural range 1 to 128
      );
    port(
      reset_n_i : in std_ulogic;
      clock_i   : in std_ulogic;

      enable_i : in std_ulogic := '1';
      -- Channels converted, in increasing order. No frame is sent
      -- while it is all zeros. The frame following a change returns
      -- the channel requested before it.
      channels_i : in std_ulogic_vector(0 to channel_count_c-1);
      -- Minimum clock cycles between frame starts, 0 for back to back
      -- frames.
      period_i : in unsigned;

      cmd_o : out nsl_bnoc.framed.framed_req;
      cmd_i : in  nsl_bnoc.framed.framed_ack;
      rsp_i : in  nsl_bnoc.framed.framed_req;
      rsp_o : out nsl_bnoc.framed.framed_ack;

      sampled_o : out std_ulogic;
      sample_o : out sample_t
      );
  end component;

end package max11331;

package body max11331 is

  function sck_divisor(clock_hz : real; sck_hz : real := 48.0e6)
    return natural
  is
    constant ratio : real := clock_hz / sck_hz / 2.0;
  begin
    if ratio <= 1.0 then
      return 1;
    end if;
    assert ratio <= 128.0
      report "SCK cannot be that slow" severity failure;
    return integer(ceil(ratio));
  end function;

end package body max11331;
