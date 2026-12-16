# nsl_transceiver.cluster.transceiver_cluster_bulkio, UltraScale+ bulk IO
# backend.
#
# The bit clock and the divided clock of the SERDES come out of the
# BUFGCE_DIV pair "nsl_usp_bulkio_bit_bufg" / "nsl_usp_bulkio_div_bufg"
# (see transceiver_cluster_usp_bulkio.vhd). Their nets share a clock
# delay group, so they get one clock root and matched delays: otherwise
# the CLK to CLKDIV skew of the SERDES exceeds its limit.
#
# XDC only accepts a subset of Tcl: keep this a single command.
set_property -quiet CLOCK_DELAY_GROUP nsl_usp_bulkio_serdes [get_nets -quiet -of_objects [get_pins -quiet -hierarchical -filter {NAME =~ *nsl_usp_bulkio_*_bufg/O}]]
