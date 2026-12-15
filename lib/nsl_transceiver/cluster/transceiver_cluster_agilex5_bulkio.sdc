# Timing constraints of the Agilex 5 bulk IO transceiver_cluster.
#
# The core clock of the SERDES and the word clock come from the same
# PLL, but the cluster only moves data between them through dual-clock
# FIFOs and synchronizers. They are timed as asynchronous.
#
# Needs the clocks of nsl_altera.lvds_serdes, its constraints must be
# read before these ones.

foreach nsl_cluster_inst [get_entity_instances -nowarn transceiver_cluster_bulkio] {
    set nsl_cluster_levels {}
    foreach level [split $nsl_cluster_inst "|"] {
        lappend nsl_cluster_levels [lindex [split $level ":"] end]
    }
    set nsl_cluster [join $nsl_cluster_levels "|"]

    set nsl_cluster_core [get_clocks -nowarn "${nsl_cluster}|pll|core"]
    set nsl_cluster_word [get_clocks -nowarn "${nsl_cluster}|pll|fabric"]
    if {[get_collection_size $nsl_cluster_core] == 0 || [get_collection_size $nsl_cluster_word] == 0} {
        post_message -type critical_warning "transceiver_cluster: no SERDES clocks for $nsl_cluster"
        continue
    }
    set_clock_groups -asynchronous -group $nsl_cluster_core -group $nsl_cluster_word
}
