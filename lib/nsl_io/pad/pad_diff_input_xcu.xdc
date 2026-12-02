# nsl_io.pad.pad_diff_input, UltraScale / UltraScale+ implementation.
#
# Internal differential termination for every instance built with
# diff_term => true.  Those instantiate their IBUFDS as
# "nsl_diff_term_ibufds" (see pad_diff_input_xcu.vhd); the ports are
# found by following the nets of the buffer's I / IB pins up to the top
# level, so the design does not need to name them.
#
# XDC only accepts a subset of Tcl: keep this a single command.
set_property -quiet DIFF_TERM_ADV TERM_100 [get_ports -quiet -of_objects [get_nets -quiet -segments -of_objects [get_pins -quiet -hierarchical -filter {NAME =~ *nsl_diff_term_ibufds/I*}]]]
