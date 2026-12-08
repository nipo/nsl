vhdl-sources += delay.pkg.vhd
vhdl-sources += input_delay_aligner.vhd
vhdl-sources += input_delay_aligner_slow.vhd
vhdl-sources += input_bus_delay_fixed.vhd
vhdl-sources += output_bus_delay_fixed.vhd
deps += nsl_math.arith
deps += nsl_math.int_ext

ifeq ($(hwdep),simulation)
vhdl-sources += input_delay_fixed_simulation.vhd
vhdl-sources += output_delay_fixed_symmetrical.vhd
vhdl-sources += delay_reference_simulation.vhd
vhdl-sources += input_delay_variable_simulation.vhd
vhdl-sources += input_delay_variable_simulation_sdr.vhd
vhdl-sources += output_delay_variable_symmetrical.vhd
endif

ifeq ($(hwdep),xilinx)
ifneq ($(filter xc6%,$(target_part)),)
vhdl-sources += input_delay_fixed_xc6.vhd
vhdl-sources += output_delay_fixed_xc6.vhd
vhdl-sources += input_delay_variable_xc6.vhd
vhdl-sources += input_delay_variable_xc6_sdr.vhd
vhdl-sources += output_delay_variable_xc6.vhd
deps += nsl_hwconfig.xc6_config
else
ifneq ($(filter xc7%,$(target_part)),)
vhdl-sources += input_delay_fixed_xc7.vhd
vhdl-sources += output_delay_fixed_xc7.vhd
vhdl-sources += input_delay_variable_xc7.vhd
vhdl-sources += delay_reference_xc7.vhd
vhdl-sources += output_delay_variable_xc7.vhd
endif
endif
# UltraScale / UltraScale+ (one pattern per filter, see nsl_io/pad).
# Variable input delay in COUNT mode, no IDELAYCTRL. Fixed delays in
# TIME mode, which need delay_reference in the bank.
ifneq ($(filter xcku%,$(target_part))$(filter xcvu%,$(target_part))$(filter xczu%,$(target_part))$(filter xcau%,$(target_part))$(filter xck2%,$(target_part)),)
vhdl-sources += input_delay_variable_xcu.vhd
vhdl-sources += input_delay_fixed_xcu.vhd
vhdl-sources += output_delay_fixed_xcu.vhd
vhdl-sources += delay_reference_xcu.vhd
deps += nsl_clocking.async
deps += nsl_clocking.interdomain
endif
deps += nsl_data.text
endif

ifeq ($(hwdep),gowin)
ifneq ($(filter GW5%,$(target_part)),)
vhdl-sources += input_delay_fixed_gowin_gw5.vhd
vhdl-sources += input_delay_variable_gowin_gw5.vhd
vhdl-sources += delay_reference_gowin.vhd
else
vhdl-sources += input_delay_fixed_gowin.vhd
endif
vhdl-sources += output_delay_fixed_symmetrical.vhd
deps += nsl_hwconfig.gowin_config
endif
