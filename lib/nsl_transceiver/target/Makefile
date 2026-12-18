vhdl-sources += target.pkg.vhd

# The simulation body recognises every name the real targets do, so
# a design written for any of them simulates unchanged.
ifeq ($(hwdep),simulation)
vhdl-sources += target_simulation.vhd
endif

ifeq ($(hwdep),gowin)
ifneq ($(filter GW5%,$(target_part)),)
vhdl-sources += target_gw5a.vhd
endif
endif

ifeq ($(hwdep),xilinx)

ifneq ($(filter artix7%,$(family)),)
vhdl-sources += target_gtpe2.vhd
endif

# Series 7 parts with GTX quads, as their part names start: their
# body knows the clocks of the quads as well as the one of the bulk IO
# backend.
gtxe2_parts := xc7z030% xc7z035% xc7z045% xc7z100% xc7k% xq7z030% xq7z045% xq7z100% xq7k%

# UltraScale+ parts with GTH transceiver quads.
gthe4_parts := xcau7p% xaau7p% xcau10p% xaau10p% xcau15p% xaau15p% xcku9p% xcku11p% xcku13p% xcku15p% xqku15p% xczu3t% xczu4% xczu5% xczu6% xczu7% xczu9% xczu11% xczu15% xczu17% xczu19% xcsu45p% xcsu60p% xcsu65p% xcsu150p% xcsu200p%

ifneq ($(filter $(gtxe2_parts),$(target_part)),)
vhdl-sources += target_gtxe2.vhd
else
# Series 7 families without a transceiver cluster: only the bulk IO
# backend, and its single reference clock.
ifneq ($(filter kintex7% virtex7% zynq7% spartan7%,$(family)),)
vhdl-sources += target_series7_serdes.vhd
endif
endif

# Other UltraScale+ parts: only the bulk IO backend, and its single
# reference clock.
ifneq ($(filter $(gthe4_parts),$(target_part)),)
vhdl-sources += target_gthe4.vhd
else
ifneq ($(filter artixusp kintexusp virtexusp zynqusp,$(family)),)
vhdl-sources += target_usp_serdes.vhd
endif
endif

endif

# Agilex 5: only the bulk IO backend, and its single reference clock.
ifneq ($(filter altera,$(hwdep)),)
ifneq ($(filter A5E%,$(target_part)),)
vhdl-sources += target_agilex5_serdes.vhd
endif
endif
