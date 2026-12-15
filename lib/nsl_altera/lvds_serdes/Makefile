vhdl-sources += lvds_serdes.pkg.vhd
vhdl-sources += lvds_serdes_atoms.pkg.vhd

ifneq ($(filter altera,$(hwdep)),)
ifneq ($(filter A5E%,$(target_part)),)
vhdl-sources += lvds_serdes_pll.vhd
vhdl-sources += lvds_serdes_byte.vhd
quartus-sdc-sources += lvds_serdes.sdc
endif
endif

deps += nsl_io.diff
