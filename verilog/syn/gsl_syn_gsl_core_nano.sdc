# gsl_syn_gsl_core_nano.sdc -- written by syn_check.tcl (DE10-Nano, 5CSEBA6U23I7): detector RTL alone, virtual pins
create_clock -name clk -period 10.000 [get_ports clk]
derive_clock_uncertainty
# rst_n is an asynchronous reset from a virtual pin: no I/O timing.
set_false_path -from [get_ports -nowarn rst_n]
