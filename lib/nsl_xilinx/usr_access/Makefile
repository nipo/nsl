vhdl-sources += usr_access.pkg.vhd

ifneq ($(filter xilinx,$(hwdep)),)
vhdl-sources += usr_access_reader_xilinx.vhd
xilinx-xdc-sources += usr_access_reader_xilinx.xdc
else
vhdl-sources += usr_access_reader_simulation.vhd
endif
