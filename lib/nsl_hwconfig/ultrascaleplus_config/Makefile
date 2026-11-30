ifeq ($(hwdep),xilinx)

ifneq ($(filter artixusp kintexusp virtexusp zynqusp,$(family)),)
vhdl-sources += ultrascaleplus_config.pkg.vhd

ifneq ($(filter artixusp,$(family)),)
vhdl-sources += ultrascaleplus_config_artix_$(subst -,,$(target_speed)).vhd
else ifneq ($(filter kintexusp,$(family)),)
vhdl-sources += ultrascaleplus_config_kintex_$(subst -,,$(target_speed)).vhd
else ifneq ($(filter virtexusp,$(family)),)
vhdl-sources += ultrascaleplus_config_virtex_$(subst -,,$(target_speed)).vhd
else ifneq ($(filter zynqusp,$(family)),)
vhdl-sources += ultrascaleplus_config_zynq_$(subst -,,$(target_speed)).vhd
endif

deps += nsl_math.arith
deps += nsl_data.text
deps += nsl_logic.bool
endif

endif
