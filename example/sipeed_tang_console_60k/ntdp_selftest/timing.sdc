# Each domain gets its rate, and all of them are asynchronous: they
# only meet through the controller's synchronizers, two-word fifos and
# settled registers, the gatecap crossings, and the NTDP line, which
# the receiver samples asynchronously.
create_clock -name clock_tx -period 12.5 [get_nets {tx_clock_s}]
create_clock -name clock_usb -period 16.667 [get_nets {usb_clock_s}]
create_clock -name clock_rx_ref -period 40.0 [get_nets {rx_ref_clock_s}]
create_clock -name clock_rx -period 12.5 [get_nets {rx_clock_s}]
// Internal oscillator: 52.5 MHz nominal, loose tolerance.  Timed with
// margin.
create_clock -name clock_ctl -period 16.0 [get_nets {ctl_clock_s}]
create_clock -name clock_board -period 20.0 [get_nets {board_clock_s}]

set_clock_groups -asynchronous -group [get_clocks {clk_50 clock_board}] -group [get_clocks {clock_tx}] -group [get_clocks {clock_usb}] -group [get_clocks {clock_rx_ref}] -group [get_clocks {clock_rx}] -group [get_clocks {clock_ctl}]

