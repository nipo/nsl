# nsl_xilinx.usr_access.usr_access_reader, Xilinx implementation.
#
# USR_ACCESSE2 times its DATA outputs from CCLK, a pin of the primitive
# only timing analysis sees, which nothing else constrains: the path to
# the register sampling DATA would be unconstrained, and check_timing
# reports CCLK as a clock pin without clock. DATA is constant once the
# device is configured: give CCLK a clock, asynchronous to the others.
#
# XDC only accepts a subset of Tcl: no variables.
create_clock -name nsl_usr_access_cclk -period 20.000 [get_pins -quiet -filter {REF_PIN_NAME == CCLK} -of_objects [get_cells -quiet -hierarchical -filter {REF_NAME == USR_ACCESSE2}]]
set_clock_groups -asynchronous -group [get_clocks nsl_usr_access_cclk]
