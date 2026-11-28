library ieee;
use ieee.std_logic_1164.all;

-- Series 7 GTX transceiver backend body for nsl_transceiver.target,
-- for the parts that have GTX quads. Names recognised:
--
-- - "gtrefclk0", "gtrefclk1": the reference clocks of the quad;
-- - "gtnorthrefclk0", "gtnorthrefclk1": those of the quad above;
-- - "gtsouthrefclk0", "gtsouthrefclk1": those of the quad below;
-- - "stableclk": a free running fabric clock, independent of the
--   transceivers, timing the reset sequences and clocking the
--   configuration bus;
-- - "refclk0": the reference clock of the bulk IO backend, which
--   these parts have as well.
--
-- See UG476 for the clock routing of a quad.

package body target is

  function clock_id(name : string) return integer is
  begin
    if name = "gtrefclk0" then
      return 0;
    elsif name = "gtrefclk1" then
      return 1;
    elsif name = "gtnorthrefclk0" then
      return 2;
    elsif name = "gtnorthrefclk1" then
      return 3;
    elsif name = "gtsouthrefclk0" then
      return 4;
    elsif name = "gtsouthrefclk1" then
      return 5;
    elsif name = "stableclk" then
      return 6;
    elsif name = "refclk0" then
      return 7;
    else
      assert false
        report "nsl_transceiver.target.clock_id/gtxe2: unknown clock source name '"
             & name & "'"
        severity failure;
      return -1;
    end if;
  end function;

end package body target;
