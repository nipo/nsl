library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_io;
use nsl_io.diff.all;

-- UltraScale / UltraScale+ differential input.
--
-- UltraScale has no dedicated global-clock input buffer (IBUFGDS is only
-- a retarget of IBUFDS), so is_clock does not change the primitive: clock
-- routing is done by the BUFG the caller puts behind this pad.
--
-- On UltraScale HP banks the internal termination is not set through the
-- primitive's DIFF_TERM attribute but with the DIFF_TERM_ADV property of
-- the ports.  This library sets it: when diff_term is true, the buffer is
-- instantiated as "nsl_diff_term_ibufds", and pad_diff_input_xcu.xdc,
-- shipped along with this file, puts DIFF_TERM_ADV TERM_100 on the ports
-- that drive any cell of that name.  The design constraints do not have
-- to repeat it.
--
-- When diff_term is false, nothing is set and the ports keep Vivado's
-- default (TERM_NONE).  Pass false for pairs that are terminated outside
-- the FPGA, or that sit in a bank where internal termination is not
-- allowed (HD banks, or LVDS in an HP bank whose VCCO is not 1.8 V,
-- UG571).
--
-- Vivado also reads a module parameter named DIFF_TERM as the I/O
-- property: with true, it reports Constraints 18-5254 ("DIFF_TERM is not
-- supported in UltraScale devices. Automatically translating DIFF_TERM of
-- TRUE to DIFF_TERM_ADV=TERM_100").  That translation agrees with the
-- constraint set here, so the warning is harmless.
entity pad_diff_input is
  generic(
    diff_term : boolean := true;
    is_clock  : boolean := false;
    invert    : boolean := false
    );
  port(
    p_diff : in diff_pair;
    p_se   : out std_ulogic
    );
end entity;

architecture rtl of pad_diff_input is

  attribute BOX_TYPE : string;

  -- UG974: on UltraScale, IOSTANDARD, DIFF_TERM, IBUF_LOW_PWR are port
  -- properties (XDC), not primitive attributes. Declare no generics so
  -- synthesis does not attach them to the cell.
  component IBUFDS
    port (
      O : out std_ulogic;
      I : in std_ulogic;
      IB : in std_ulogic
      );
  end component;
  attribute BOX_TYPE of
    IBUFDS : component is "PRIMITIVE";

  signal s_se : std_ulogic;

begin

  -- The instance name is what pad_diff_input_xcu.xdc looks for: keep
  -- the two in step.
  terminated: if diff_term
  generate
    nsl_diff_term_ibufds : ibufds
      port map(
        i  => p_diff.p,
        ib => p_diff.n,
        o  => s_se
        );
  end generate;

  unterminated: if not diff_term
  generate
    diff_input : ibufds
      port map(
        i  => p_diff.p,
        ib => p_diff.n,
        o  => s_se
        );
  end generate;

  p_se <= s_se when not invert else (not s_se);

end architecture;
