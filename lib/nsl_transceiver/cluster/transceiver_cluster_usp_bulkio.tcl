# nsl_transceiver.cluster.transceiver_cluster_bulkio, UltraScale+ bulk IO
# backend.
#
# The bit clock and the divided clock of the SERDES of an instance come
# out of the BUFGCE_DIV pair "nsl_usp_bulkio_bit_bufg" /
# "nsl_usp_bulkio_div_bufg" (see transceiver_cluster_usp_bulkio.vhd),
# fed by the MMCM of the instance. The CLK to CLKDIV skew of the SERDES
# has a tight limit:
# - the nets of the pair share a clock delay group, for one clock root
#   and matched delays. Each instance gets its own group: Vivado ignores
#   a group whose clocks do not all come from the same MMCM;
# - the MMCM, the pair and the clock root of the pair go to the clock
#   region of the pins the instance drives. With a reference clock from
#   the global network, nothing ties the MMCM to the bank of the
#   instance, and an MMCM placed by another bank leaves long, unmatched
#   routes to the SERDES.
foreach div [get_cells -quiet -hierarchical -filter {NAME =~ *nsl_usp_bulkio_div_bufg}] {
    set separator [string last / $div]
    set scope [string range $div 0 [expr {$separator - 1}]]
    set prefix [expr {$separator < 0 ? "" : "$scope/"}]
    set bufgs [get_cells -quiet -hierarchical -filter "NAME == \"$div\" || NAME == \"${prefix}nsl_usp_bulkio_bit_bufg\""]
    set nets [get_nets -quiet -of_objects [get_pins -quiet -of_objects $bufgs -filter {REF_PIN_NAME == O}]]
    if {[llength $nets] == 0} {
        continue
    }
    set_property CLOCK_DELAY_GROUP "nsl_usp_bulkio_[regsub -all {[^A-Za-z0-9]} $scope _]" $nets

    set regions {}
    set outputs [get_cells -quiet -hierarchical -filter "NAME =~ ${prefix}* && REF_NAME =~ OBUF*"]
    foreach port [get_ports -quiet -of_objects [get_nets -quiet -of_objects [get_pins -quiet -of_objects $outputs -filter {DIRECTION == OUT}]]] {
        set pin [get_property PACKAGE_PIN $port]
        if {$pin ne ""} {
            lappend regions [get_clock_regions -quiet -of_objects [get_sites -quiet -of_objects [get_package_pins -quiet $pin]]]
        }
    }
    set regions [lsort -unique $regions]
    if {[llength $regions] != 1} {
        puts "nsl_usp_bulkio: $scope drives pins of clock regions {$regions}, clocking left unplaced"
        continue
    }
    set region [lindex $regions 0]
    set_property USER_CLOCK_ROOT $region $nets
    set_property CLOCK_REGION $region $bufgs
    set mmcms [get_cells -quiet -hierarchical -filter "NAME =~ ${prefix}* && REF_NAME =~ MMCM*"]
    set sites [get_sites -quiet -of_objects [get_clock_regions $region] -filter {SITE_TYPE =~ MMCM*}]
    if {[llength $mmcms] == 1 && [llength $sites] == 1} {
        set_property LOC [lindex $sites 0] $mmcms
    }
    puts "nsl_usp_bulkio: $scope clocked in $region"
}
