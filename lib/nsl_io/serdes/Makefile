vhdl-sources += serdes.pkg.vhd

deps += nsl_data.text
deps += nsl_io.io

ifeq ($(hwdep),xilinx)
ifneq ($(filter xc7%,$(target_part)),)
vhdl-sources += serdes_ddr10_output_series7.vhd
vhdl-sources += serdes_ddr10_input_series7.vhd
vhdl-sources += serdes_output_series7.vhd
vhdl-sources += serdes_output_tristated_series7.vhd
vhdl-sources += serdes_input_series7.vhd
endif
# Note for Series-6: There is an embryo, but Series-6
# serdeses need IOCE signal driven from global buffers
# to create a strobe on parallel bus with a length of
# one serial cycle. This does not fit the API right now.
ifneq ($(filter xc6%,$(target_part)),)
vhdl-sources += serdes_sdr10_output_series6.vhd
vhdl-sources += serdes_sdr10_input_series6.vhd
# vhdl-sources += serdes_output_series6.vhd
# vhdl-sources += serdes_input_series6.vhd
endif
# UltraScale / UltraScale+ (one pattern per filter, see nsl_io/pad).
# Only the 10-bit DDR serdes: 1:8 primitives with a fabric gearbox.
ifneq ($(filter xcku%,$(target_part))$(filter xcvu%,$(target_part))$(filter xczu%,$(target_part))$(filter xcau%,$(target_part))$(filter xck2%,$(target_part)),)
vhdl-sources += serdes_ddr10_output_ultrascale.vhd
vhdl-sources += serdes_ddr10_input_ultrascale.vhd
deps += nsl_logic.gearbox
deps += nsl_memory.fifo
deps += nsl_clocking.async
endif
endif

ifeq ($(hwdep),gowin)
vhdl-sources += serdes_ddr10_output_gowin.vhd
ifneq ($(filter GW5%,$(target_part)),)
vhdl-sources += serdes_ddr10_input_gowin_gw5.vhd
else
vhdl-sources += serdes_ddr10_input_gowin.vhd
endif
vhdl-sources += serdes_output_gowin.vhd
vhdl-sources += serdes_output_tristated_gowin.vhd
vhdl-sources += serdes_input_gowin.vhd
vhdl-sources += serdes_blocks_gowin.vhd
endif

ifeq ($(hwdep),simulation)
vhdl-sources += serdes_ddr10_output_simulation.vhd
vhdl-sources += serdes_ddr10_input_simulation.vhd
vhdl-sources += serdes_sdr10_output_simulation.vhd
vhdl-sources += serdes_sdr10_input_simulation.vhd
vhdl-sources += serdes_output_simulation.vhd
vhdl-sources += serdes_output_tristated_simulation.vhd
vhdl-sources += serdes_input_simulation.vhd
endif
