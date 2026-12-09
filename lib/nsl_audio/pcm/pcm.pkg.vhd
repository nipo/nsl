library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_fixed_point;

-- Vocabulary of PCM audio: what a sample is, what a stream of frames
-- runs at, and how IEC 60958 channel status is cut into blocks.
--
-- A frame is one sample of every channel, taken at the same instant.
-- Channels are numbered in the order the layout names them, so a
-- stereo stream sends left as channel 0 and right as channel 1.
--
-- A sample is a nsl_fixed_point value.  A full scale sample covers
-- [-1, 1), whatever its count of bits: more bits only add precision.
-- A format with a higher MSB has headroom above full scale.
--
-- Alongside a sample a channel may carry sideband bits.  IEC 60958
-- puts three of them next to every sample: V, set when the sample is
-- not linear PCM, U for one bit of the user channel and C for one bit
-- of channel status.  Both U and C take a block of frames to say
-- anything, which is why a block is the unit a stream of these is cut
-- into.
--
-- Parity is not among them.  It guards one transport and is worked out
-- again by the next, so it never crosses a boundary.
--
-- The rate is not part of any of this.  A frame says nothing about
-- when it was taken, and a receiver comes to know the rate by
-- measuring it or by being told out of band -- an HDMI source states N
-- and CTS in a packet of its own, and may change them mid-stream.  So
-- a rate travels beside a stream as a value rather than inside it as a
-- type, and changing rate costs nothing.
package pcm is

  -- Frames a block of channel status takes.  IEC 60958 sends one bit
  -- of it per frame per channel, so this is how many frames it takes
  -- to say anything with U or C.
  constant block_frame_count_c: natural := 192;

  -- One bit per frame of a block, for one channel.  U and C arrive
  -- this way -- a bit at a time, saying nothing until a whole block of
  -- them is in hand.
  subtype block_bits_t is std_ulogic_vector(0 to block_frame_count_c-1);
  type block_bits_vector is array (natural range <>) of block_bits_t;

  constant block_bits_zero_c: block_bits_t := (others => '0');

  -- A rate, in frames a second.  Wide enough for anything a link
  -- carries.
  constant max_rate_width_c: natural := 20;
  subtype rate_t is unsigned(max_rate_width_c-1 downto 0);

  function to_rate(hz: natural) return rate_t;

  constant rate_32k_c: rate_t;
  constant rate_44k1_c: rate_t;
  constant rate_48k_c: rate_t;
  constant rate_88k2_c: rate_t;
  constant rate_96k_c: rate_t;
  constant rate_176k4_c: rate_t;
  constant rate_192k_c: rate_t;

  -- Whether a sample format is full scale, i.e. covers [-1, 1). Only
  -- full scale samples go on a wire. A format with a higher MSB has
  -- headroom, and must be brought back to full scale by a component
  -- choosing how to clip or compress.
  function is_full_scale(format: nsl_fixed_point.fixed_point.q_config_t) return boolean;

  -- Full scale format of a sample bits wide on a wire, rounding as
  -- format does: what a sample in format becomes on the wire, and
  -- what a wire sample is read as before turning it into format.
  function wire_format(format: nsl_fixed_point.fixed_point.q_config_t;
                       bits: positive) return nsl_fixed_point.fixed_point.q_config_t;

end package pcm;

package body pcm is

  function to_rate(hz: natural) return rate_t
  is
  begin
    assert hz < 2 ** max_rate_width_c
      report "Rate does not fit"
      severity failure;

    return to_unsigned(hz, max_rate_width_c);
  end function;

  function is_full_scale(format: nsl_fixed_point.fixed_point.q_config_t) return boolean
  is
  begin
    return format.is_signed and format.msb = 0;
  end function;

  function wire_format(format: nsl_fixed_point.fixed_point.q_config_t;
                       bits: positive) return nsl_fixed_point.fixed_point.q_config_t
  is
  begin
    return nsl_fixed_point.fixed_point.with_round(
      nsl_fixed_point.fixed_point.sq(0, 1 - bits), format.round);
  end function;

  constant rate_32k_c: rate_t := to_rate(32_000);
  constant rate_44k1_c: rate_t := to_rate(44_100);
  constant rate_48k_c: rate_t := to_rate(48_000);
  constant rate_88k2_c: rate_t := to_rate(88_200);
  constant rate_96k_c: rate_t := to_rate(96_000);
  constant rate_176k4_c: rate_t := to_rate(176_400);
  constant rate_192k_c: rate_t := to_rate(192_000);

end package body pcm;
