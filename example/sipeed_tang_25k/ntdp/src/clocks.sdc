create_clock -name clk_tx -period 10 [get_nets {tx_clock_s}]
// Internal oscillator: 105 MHz nominal, loose tolerance. Time the
// fabric with margin.
create_clock -name clk_rx -period 8.5 [get_nets {rx_clock_s}]
set_clock_groups -asynchronous -group [get_clocks {clk_50}] -group [get_clocks {clk_tx}] -group [get_clocks {clk_rx}]
