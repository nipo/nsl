library nsl_data;
use nsl_data.text.all;

package body ultrascaleplus_config is

  function pll_constraints_get(mode: pll_variant) return pll_constraints
  is
  begin
    if mode = PLL then
      return pll_constraints'(
        fmin => 750000000,
        fmax => 1500000000,
        pfd_min => 70000000,
        pfd_max => 667500000,
        in_div_max => 15,
        in_factor_min => 2,
        in_factor_max => 21,
        out_factor_max => 128,
        mode => "PLL");
    else
      return pll_constraints'(
        fmin => 800000000,
        fmax => 1600000000,
        pfd_min => 10000000,
        pfd_max => 500000000,
        in_div_max => 106,
        in_factor_min => 2,
        in_factor_max => 128,
        out_factor_max => 128,
        mode => "MCM");
    end if;
  end function;

end package body;
