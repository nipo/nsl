# nsl_transceiver.cluster.transceiver_cluster_bulkio, UltraScale+ bulk IO
# backend.
#
# The bit clock and the divided clock of the SERDES of an instance come
# out of the BUFGCE_DIV pair "nsl_usp_bulkio_bit_bufg" /
# "nsl_usp_bulkio_div_bufg" (see transceiver_cluster_usp_bulkio.vhd).
# Their nets share a clock delay group, so they get one clock root and
# matched delays: otherwise the CLK to CLKDIV skew of the SERDES exceeds
# its limit. Each instance gets its own group: Vivado ignores a group
# whose clocks do not all come from the same MMCM.
foreach div [get_cells -quiet -hierarchical -filter {NAME =~ *nsl_usp_bulkio_div_bufg}] {
    set separator [string last / $div]
    set scope [string range $div 0 [expr {$separator - 1}]]
    set bit [expr {$separator < 0 ? "nsl_usp_bulkio_bit_bufg" : "$scope/nsl_usp_bulkio_bit_bufg"}]
    set bufgs [get_cells -quiet -hierarchical -filter "NAME == \"$div\" || NAME == \"$bit\""]
    set nets [get_nets -quiet -of_objects [get_pins -quiet -of_objects $bufgs -filter {REF_PIN_NAME == O}]]
    if {[llength $nets] > 0} {
        set_property CLOCK_DELAY_GROUP "nsl_usp_bulkio_[regsub -all {[^A-Za-z0-9]} $scope _]" $nets
    }
}
