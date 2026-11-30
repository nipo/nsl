library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

library nsl_hwconfig;

package pll_config_xcusp is

  -- Mirror of the nsl_hwconfig record, so that the backend does not
  -- have to name the family package.
  type constraints is
  record
    fmin, fmax : integer;
    pfd_min, pfd_max : integer;
    in_div_max : integer;
    in_factor_min, in_factor_max : integer;
    out_factor_max : integer;
    mode : string(1 to 3);
  end record;
  
  type pll_variant is (
    USP_MMCM,
    USP_PLL
    );

  -- Name of a variant, as pll_implementation_id() takes it.  Only
  -- the names the target family actually has are known
  function variant_is_known(name: string) return boolean;
  function variant_get(name : string) return pll_variant;
  function constraints_get(mode: pll_variant) return constraints;

  -- Opaque id a pll_config_t carries: 0 is the family's default
  -- block, anything else designates one variant.
  function variant_id(name: string) return natural;
  function variant_of_id(id: natural) return pll_variant;

end package;

package body pll_config_xcusp is

  function variant_is_known(name: string) return boolean
  is
  begin
    return name = "PLL" or name = "MMCM";
  end function;

  function variant_get(name : string) return pll_variant
  is
  begin
    if name = "MMCM" then
      return USP_MMCM;
    else
      return USP_PLL;
    end if;
  end function;
        
  function constraints_get(mode: pll_variant) return constraints
  is
    variable ret: nsl_hwconfig.ultrascaleplus_config.pll_constraints;
  begin
    if mode = USP_MMCM then
      ret := nsl_hwconfig.ultrascaleplus_config.pll_constraints_get(nsl_hwconfig.ultrascaleplus_config.MMCM);
    elsif mode = USP_PLL then
      ret := nsl_hwconfig.ultrascaleplus_config.pll_constraints_get(nsl_hwconfig.ultrascaleplus_config.PLL);
    else
      report "Unsupported mode" severity failure;
    end if;

    return constraints'(
      fmin => ret.fmin,
      fmax => ret.fmax,
      pfd_min => ret.pfd_min,
      pfd_max => ret.pfd_max,
      in_div_max => ret.in_div_max,
      in_factor_min => ret.in_factor_min,
      in_factor_max => ret.in_factor_max,
      out_factor_max => ret.out_factor_max,
      mode => ret.mode
      );
  end function;

  function variant_id(name: string) return natural
  is
  begin
    if name = "DEFAULT" then
      return 0;
    end if;
    return pll_variant'pos(variant_get(name)) + 1;
  end function;

  function variant_of_id(id: natural) return pll_variant
  is
  begin
    if id = 0 then
      return variant_get("DEFAULT");
    end if;
    return pll_variant'val(id - 1);
  end function;

end package body;
