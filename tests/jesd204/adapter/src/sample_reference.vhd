library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_jesd204;
use nsl_jesd204.jesd204.all;

package sample_reference is

  -- Sample at time t of a channel, or part of one. Channel 0 counts.
  function reference(cfg : config_t; channel, t : natural) return std_ulogic_vector;
  function reference_control(cfg : config_t; channel, t : natural) return std_ulogic_vector;

end package;

package body sample_reference is

  function reference(cfg : config_t; channel, t : natural) return std_ulogic_vector
  is
    constant range_c : natural := 2 ** cfg.sample_width;
  begin
    return std_ulogic_vector(to_unsigned(
      ((t mod range_c) * (2 * channel + 1) + channel * 77) mod range_c,
      cfg.sample_width));
  end function;

  function reference_control(cfg : config_t; channel, t : natural) return std_ulogic_vector
  is
  begin
    return std_ulogic_vector(to_unsigned(((t mod 2**cfg.sample_width) / 3 + channel) mod 2**cfg.control_width,
                                         cfg.control_width));
  end function;

end package body;
