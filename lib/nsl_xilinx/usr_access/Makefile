vhdl-sources += usr_access.pkg.vhd

ifneq ($(filter xilinx,$(hwdep)),)
vhdl-sources += usr_access_reader_xilinx.vhd
else
vhdl-sources += usr_access_reader_simulation.vhd
endif
