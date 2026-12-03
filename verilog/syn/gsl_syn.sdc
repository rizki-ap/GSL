# gsl_syn.sdc -- constraints for syn_check.tcl (detector RTL alone, virtual pins)
# 100 MHz system clock, as on the DE10-Standard board build (PLL outclk0).
create_clock -name clk -period 10.000 [get_ports clk]
derive_clock_uncertainty
# rst_n is an asynchronous reset from a virtual pin: no I/O timing.
set_false_path -from [get_ports -nowarn rst_n]
