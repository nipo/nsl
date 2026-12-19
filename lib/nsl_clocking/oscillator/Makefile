vhdl-sources += oscillator.pkg.vhd

ifneq ($(filter xc%,$(target_part)),)
ifneq ($(filter xc6slx%,$(target_part)),)
vhdl-sources += clock_internal_spartan6.vhd
endif
ifneq ($(filter xc7%,$(target_part)),)
vhdl-sources += clock_internal_7series.vhd
endif
else
ifneq ($(filter ghdl,$(tool))$(filter simulation,$(hwdep)),)
vhdl-sources += clock_internal_sim.vhd
endif
endif

ifeq ($(tool),efinity)
vhdl-sources += clock_internal_efinix.vhd
endif

ifneq ($(filter altera,$(hwdep)),)
ifneq ($(filter A5E%,$(target_part)),)
vhdl-sources += clock_internal_agilex5.vhd
endif
ifneq ($(filter 10CL%,$(target_part)),)
vhdl-sources += clock_internal_cyclone10lp.vhd
endif
endif

ifneq ($(filter lattice-machxo2,$(hwdep)),)
vhdl-sources += clock_internal_mxo2.vhd
deps += machxo2.components
endif

ifneq ($(filter gowin,$(hwdep)),)
vhdl-sources += clock_internal_gowin.vhd
deps += nsl_hwconfig.gowin_config
deps += gowin.components
endif

ifneq ($(filter lattice-ice40,$(hwdep)),)
vhdl-sources += clock_internal_ice40.vhd
deps += sb_ice.components
endif

ifneq ($(filter lattice-ecp5,$(hwdep)),)
ifeq ($(compiler),yosys)
vhdl-sources += clock_internal_ecp5_yosys.vhd
else
vhdl-sources += clock_internal_ecp5.vhd
endif
deps += sb_ice.components
endif
