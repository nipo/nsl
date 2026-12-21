vhdl-sources += cluster.pkg.vhd

deps += nsl_transceiver.lane
deps += nsl_transceiver.target
deps += nsl_io.diff
deps += nsl_amba.apb
deps += nsl_math.int_ext

# Vendor-independent building blocks. None of these reaches a vendor
# primitive: the aligner and the gearbox are plain logic, the reset
# sequencers express a vendor's documented reset order as a state
# machine, and the configuration packages are its divider tables and
# field encodings. They are compiled on every target, simulation
# included, so a testbench can exercise them without the primitive
# they end up driving.
vhdl-sources += transceiver_utils.pkg.vhd
vhdl-sources += transceiver_sideband.pkg.vhd
vhdl-sources += lane_aligner.vhd
vhdl-sources += lane_gearbox.vhd
vhdl-sources += transceiver_config_gtpe2.vhd
vhdl-sources += gtpe2_pll_reset_fsm.vhd
vhdl-sources += gtpe2_reset_fsm.vhd
vhdl-sources += transceiver_config_gthe4.vhd
vhdl-sources += gthe4_pll_reset_fsm.vhd
vhdl-sources += gthe4_reset_fsm.vhd
vhdl-sources += transceiver_config_gtxe2.vhd
vhdl-sources += gtxe2_reset_fsm.vhd
deps += nsl_logic.gearbox
# The pattern generator and checker are vendor-neutral: a backend
# whose primitive has one hands the job over, and one whose primitive
# has none builds it here.
deps += nsl_transceiver.prbs

# Behavioural backend. It reaches no primitive at all: it models a
# transceiver quad, so a testbench can exercise the portable
# contract without a vendor simulation library.
ifeq ($(hwdep),simulation)
vhdl-sources += transceiver_cluster_simulation.vhd
deps += nsl_line_coding.ibm_8b10b
endif

ifeq ($(hwdep),gowin)
ifneq ($(filter GW5%,$(target_part)),)
# The UPAR bridge is not instantiated by the cluster for now, it is
# kept for runtime CSR access.
vhdl-sources += apb_upar_bridge_gw5a.vhd
vhdl-sources += transceiver_cluster_gw5a.vhd
deps += gowin.components
deps += nsl_clocking.distribution
deps += nsl_data.endian
endif
endif

# Series 7 parts with GTX quads, as their part names start.
gtxe2_parts := xc7z030% xc7z035% xc7z045% xc7z100% xc7k% xq7z030% xq7z045% xq7z100% xq7k%

# Artix and Kintex UltraScale+ parts with GTH quads, as their part
# names start; the others have GTY ones. The parts of the Zynq
# UltraScale+ family go by their family.
gthe4_parts := xcau7p% xcau10p% xcau15p% xcku9p% xcku11p% xcku13p% xcku15p%

ifeq ($(hwdep),xilinx)

deps += nsl_data.bytestream
deps += nsl_clocking.distribution
deps += nsl_clocking.async
deps += nsl_clocking.interdomain
deps += nsl_synthesis.assertion

# The GTHE4, GTPE2 and GTXE2 files below reach their channel primitive through
# "library unisim", which Vivado resolves on its own. Every other
# Xilinx primitive in NSL is declared locally with a BOX_TYPE
# attribute instead, so no lib/unisim preparation is needed; these
# three files are the exception and still have to be converted. Until
# they are, they cannot be analysed outside Vivado, which is why
# everything testable has been kept out of them.

ifneq ($(filter zynqusp%,$(family))$(filter $(gthe4_parts),$(target_part)),)
vhdl-sources += transceiver_cluster_gthe4.vhd
endif

ifneq ($(filter artix7%,$(family)),)
vhdl-sources += transceiver_cluster_gtpe2.vhd
endif

# The GTX quads of the series 7 parts that have them.
ifneq ($(filter $(gtxe2_parts),$(target_part)),)
vhdl-sources += transceiver_cluster_gtxe2.vhd
deps += nsl_amba.apb
endif

# The bulk IO backend only needs the I/O SERDES every Series 7 family
# has.
ifneq ($(filter artix7% kintex7% virtex7% zynq7% spartan7%,$(family)),)
vhdl-sources += transceiver_cluster_series7_bulkio.vhd
deps += nsl_clocking.pll
deps += nsl_io.pad
deps += nsl_io.serdes
deps += nsl_io.delay
deps += nsl_line_coding.ibm_8b10b
endif

# Ultrscale+ bulkIO option
ifneq ($(filter zynqusp% kintexusp% virtexusp% artixusp%,$(family)),)
vhdl-sources += transceiver_cluster_usp_bulkio.vhd
xilinx-constraints-tcl-sources += transceiver_cluster_usp_bulkio.tcl
deps += nsl_clocking.pll
deps += nsl_io.pad
deps += nsl_io.serdes
deps += nsl_io.delay
deps += nsl_line_coding.ibm_8b10b
endif

endif

# Agilex 5 bulk IO backend, on the HSIO LVDS SERDES
ifneq ($(filter altera,$(hwdep)),)
ifneq ($(filter A5E%,$(target_part)),)
vhdl-sources += transceiver_cluster_agilex5_bulkio.vhd
quartus-sdc-sources += transceiver_cluster_agilex5_bulkio.sdc
deps += nsl_altera.lvds_serdes
deps += nsl_clocking.async
deps += nsl_io.delay
deps += nsl_line_coding.ibm_8b10b
deps += nsl_memory.fifo
deps += nsl_synthesis.assertion
endif
endif
