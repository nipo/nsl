# Timing constraints of nsl_altera.lvds_serdes on Agilex 5.
#
# Raw atoms get no clocks from Quartus. For every lvds_serdes_pll
# instance <pll>, this script creates, from the clock reaching the
# reference input of the IOPLL:
#
# - <pll>|vco, <pll>|vco_periph: the VCO, at the bit rate;
# - <pll>|phy: the serializer clock, the VCO shifted by half a period;
# - <pll>|sync: the serializer load enable, the VCO divided by 16;
# - <pll>|fabric: the fabric clock, if enabled;
# - <pll>|core: the core clock, a quarter of the bit rate.
#
# For every lvds_serdes_byte instance <byte>, it creates the clocks of
# the fabric adaptor dividers, <byte>|c2p_div and <byte>|p2c_div, and
# sets the exceptions of the periphery transfers.
#
# The reference clock is the user's to declare, on the input port.
#
# Counter values are read from the atom netlist, so this script needs
# no parameter. It must be read after the clock of the reference input
# is created.

set ::nsl_lvds_serdes_fit_flow 0
if {$::TimeQuestInfo(nameofexecutable) == "quartus_fit"} {
    set ::nsl_lvds_serdes_fit_flow 1
}

# Strips the "library:" prefixes of a hierarchical instance name, as
# timing analysis names nodes.
proc nsl_lvds_serdes_tq_name {name} {
    set ret {}
    foreach level [split $name "|"] {
        set parts [split $level ":"]
        lappend ret [lindex $parts end]
    }
    return [join $ret "|"]
}

proc nsl_lvds_serdes_instances {entity} {
    set ret {}
    foreach inst [get_entity_instances -nowarn $entity] {
        lappend ret [nsl_lvds_serdes_tq_name $inst]
    }
    return $ret
}

# Clock driving a pin, as the name of the pin its edges come from.
proc nsl_lvds_serdes_clock_source {node} {
    set ret ""
    catch {get_node_info -name [get_edge_info -src [get_node_info -clock_edges $node]]} ret
    return $ret
}

proc nsl_lvds_serdes_atom_value {atom key} {
    set value [get_atom_node_info -key $key -node $atom]
    # Some counters come as binary strings
    if {[regexp {^[01]+$} $value] && [string length $value] > 8} {
        set value [expr "0b$value"]
    }
    return $value
}

proc nsl_lvds_serdes_false_path {from to} {
    if {[get_collection_size $from] > 0 && [get_collection_size $to] > 0} {
        set_false_path -from $from -to $to
    }
}

# Multicycle in the fitter, so that placement keeps the path short, and
# false path for signoff, as the IP does for the same transfers.
proc nsl_lvds_serdes_relaxed_path {start_end from to setup hold} {
    set from_regs [get_registers -nowarn $from]
    set to_regs [get_registers -nowarn $to]
    if {[get_collection_size $from_regs] == 0 || [get_collection_size $to_regs] == 0} {
        return
    }
    if {$::nsl_lvds_serdes_fit_flow} {
        set_multicycle_path -$start_end -from $from_regs -to $to_regs -setup $setup
        set_multicycle_path -$start_end -from $from_regs -to $to_regs -hold $hold
    } else {
        set_false_path -from $from_regs -to $to_regs
    }
}

# SDC files of a project share one Tcl scope: everything below runs in
# procedures, so that no variable leaks to the other files.

proc nsl_lvds_serdes_constrain_plls {} {
    load_package atoms
    catch {read_atom_netlist}

    set nsl_lvds_serdes_pll_atoms {}
    foreach_in_collection atom [get_atom_nodes -type IOPLL] {
        lappend nsl_lvds_serdes_pll_atoms [list [get_atom_node_info -key NAME -node $atom] $atom]
    }

    foreach pll [nsl_lvds_serdes_instances lvds_serdes_pll] {
        set iopll "${pll}|pll"
        set atom ""
        foreach entry $nsl_lvds_serdes_pll_atoms {
            if {[lindex $entry 0] eq $iopll} {
                set atom [lindex $entry 1]
            }
        }
        if {$atom eq ""} {
            post_message -type critical_warning "lvds_serdes: no IOPLL atom for $pll"
            continue
        }

        set m [nsl_lvds_serdes_atom_value $atom FB_CLK_M_DIV]
        set n [nsl_lvds_serdes_atom_value $atom REF_CLK_N_DIV]
        set ref "${iopll}|ref_clk0"
        set src [nsl_lvds_serdes_clock_source $ref]
        if {$src eq ""} {
            post_message -type critical_warning "lvds_serdes: no clock on the reference of $pll"
            continue
        }

        # Clock names are the same in every tool run, so a previous read
        # of this script may have created them already.
        foreach clk {ref vco vco_periph phy sync fabric core} {
            if {[get_collection_size [get_clocks -nowarn "${pll}|$clk"]] > 0} {
                remove_clock "${pll}|$clk"
            }
        }

        create_generated_clock -name "${pll}|ref" -source $src $ref
        create_generated_clock -name "${pll}|vco" -source $ref \
            -multiply_by $m -divide_by $n "${iopll}|vco_clk[0]"
        create_generated_clock -name "${pll}|vco_periph" -source $ref \
            -multiply_by $m -divide_by $n "${iopll}|vco_clk_periph"
        create_generated_clock -name "${pll}|phy" -source $ref \
            -multiply_by $m -divide_by $n -phase 180 "${iopll}|out_clk_periph0"
        create_generated_clock -name "${pll}|sync" -source $ref \
            -multiply_by $m -divide_by [expr {$n * 16}] -phase [expr {180.0 / 16}] \
            "${iopll}|out_clk_periph1"

        if {[get_collection_size [get_pins -nowarn "${iopll}|out_clk[2]"]] > 0} {
            set c [nsl_lvds_serdes_atom_value $atom OUT_CLK_2_C_DIV]
            create_generated_clock -name "${pll}|fabric" -source $ref \
                -multiply_by $m -divide_by [expr {$n * $c}] "${iopll}|out_clk[2]"
        }

        create_generated_clock -name "${pll}|core" \
            -source "${pll}|clkgen|i_vco8ph[0]" -master_clock "${pll}|vco" \
            -divide_by 4 "${pll}|clkgen|o_core_clk_out"

        # The reset of the IOPLL is asynchronous
        foreach_in_collection node [get_nodes -nowarn "${iopll}|reset"] {
            set_false_path -through [get_node_info -name $node]
        }

        # The lock output is asynchronous, its users resynchronize it
        set lock_regs [get_registers -nowarn "${iopll}~pll_ctrl_reg"]
        if {[get_collection_size $lock_regs] > 0} {
            set_false_path -from $lock_regs
        }

        if {[get_collection_size [get_nodes -nowarn "${iopll}~out_clk_periph0_reg"]] > 0} {
            disable_min_pulse_width "${iopll}~out_clk_periph0_reg"
        }
    }

}

proc nsl_lvds_serdes_constrain_bytes {} {
    foreach byte [nsl_lvds_serdes_instances lvds_serdes_byte] {
        set c2p "${byte}|c2p_inst"
        set p2c "${byte}|p2c_inst"
        set pa "${byte}|pa_inst"

        foreach {side inst} [list c2p $c2p p2c $p2c] {
            set div "${inst}~div_reg"
            if {[get_collection_size [get_registers -nowarn $div]] == 0} {
                continue
            }
            set source [nsl_lvds_serdes_clock_source $div]
            set master ""
            foreach_in_collection clk [get_clocks -nowarn -of_objects [get_registers $div]] {
                set name [get_clock_info -name $clk]
                if {[string match "*|phy" $name]} {
                    set master $name
                }
            }
            if {[get_collection_size [get_clocks -nowarn "${byte}|${side}_div"]] > 0} {
                remove_clock "${byte}|${side}_div"
            }
            if {$master eq ""} {
                create_generated_clock -name "${byte}|${side}_div" -source $source \
                    -divide_by 4 -phase -45 $div
            } else {
                create_generated_clock -name "${byte}|${side}_div" -source $source \
                    -master_clock $master -divide_by 4 -phase -45 $div
            }

            # Fabric adaptor resynchronization is handled by the hardware
            foreach fa {lane_periph_fa_reg lane_fa_reg} {
                nsl_lvds_serdes_false_path [get_pins -nowarn "*|pll|out_clk_periph*"] \
                    [get_registers -nowarn "${inst}~$fa"]
            }
        }

        nsl_lvds_serdes_false_path [get_pins -nowarn "*|pll|vco_clk*"] \
            [get_registers -nowarn "${p2c}~lane_periph_fa_reg"]
        nsl_lvds_serdes_false_path [get_registers -nowarn "${c2p}~lane_periph_fa_reg"] \
            [get_registers -nowarn "${pa}~pa_hr_reg"]

        # Receivers: parallel data into the fabric adaptor, control from
        # the core, status to the core.
        set deser "${byte}|pairs[*].rx.deser~lvds*reg*"
        nsl_lvds_serdes_false_path [get_registers -nowarn $deser] \
            [get_registers -nowarn "${p2c}~lane_periph_fa_reg"]
        foreach ctrl {bitslip_s bitslip_reset_s dpa_reset_s fifo_reset_s} {
            nsl_lvds_serdes_relaxed_path end "${byte}|pairs[*].rx.$ctrl" $deser 3 2
        }
        # Status outputs are asynchronous to the core clock, their users
        # resynchronize them.
        foreach status {o_lock o_bslipmax} {
            set pins [get_pins -nowarn "${byte}|pairs[*].rx.deser|$status"]
            if {[get_collection_size $pins] > 0} {
                set_false_path -through $pins
            }
        }
    }
}

nsl_lvds_serdes_constrain_plls
nsl_lvds_serdes_constrain_bytes
