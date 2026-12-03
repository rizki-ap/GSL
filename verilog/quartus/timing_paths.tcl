# ============================================================
# timing_paths.tcl -- where the failing setup paths of a syn_check.tcl build are
#
#   cd verilog/quartus
#   quartus_sta -t timing_paths.tcl                     revision gsl_syn_gsl_core (DE10-Standard)
#   quartus_sta -t timing_paths.tcl gsl_syn_gsl_mm
#   quartus_sta -t timing_paths.tcl gsl_syn_gsl_core_nano         (DE10-Nano build)
#   quartus_sta -t timing_paths.tcl gsl_syn_gsl_core_nano_80mhz   (DE10-Nano, 80 MHz)
#
# Run it after syn_check.tcl has finished the full flow (fit + sta).
# Writes into output_files/:
#   <rev>_blocks.txt      failing endpoints grouped by block (from -> to), worst first
#   <rev>_worst30.rpt     the 30 worst paths, one line each
#   <rev>_worst5_full.rpt the 5 worst paths, every cell and net on the path
# ============================================================
set rev [expr {[llength $quartus(args)] > 0 ? [lindex $quartus(args) 0] : "gsl_syn_gsl_core"}]
set here [file dirname [file normalize [info script]]]
cd $here

project_open $rev
create_timing_netlist
read_sdc
update_timing_netlist

report_timing -setup -npaths 30 -detail summary   -file output_files/${rev}_worst30.rpt
report_timing -setup -npaths 5  -detail full_path -file output_files/${rev}_worst5_full.rpt

# block of a node: its instance path without the entity names and the register name,
# e.g. "s1fe_top:u_s1|s1_feat:u_feat|mba[39]" -> "u_s1/u_feat"
proc blk {name} {
    set parts [split $name "|"]
    set out {}
    foreach p [lrange $parts 0 end-1] {
        set i [string first ":" $p]
        if {$i >= 0} { set p [string range $p [expr {$i + 1}] end] }
        if {[string match "*auto_generated*" $p] || [string match "*_rtl_*" $p]} break
        lappend out $p
    }
    if {[llength $out] == 0} { return "(top)" }
    return [join [lrange $out 0 2] "/"]
}

set paths [get_timing_paths -setup -npaths 50000 -nworst 1 -less_than_slack 0.0]
array set worst {}; array set count {}; array set levels {}; array set example {}
set n 0
foreach_in_collection p $paths {
    incr n
    set s  [get_path_info $p -slack]
    set fr [get_node_info -name [get_path_info $p -from]]
    set to [get_node_info -name [get_path_info $p -to]]
    set lv "?"
    catch { set lv [get_path_info $p -num_logic_levels] }
    set key "[blk $fr]  ->  [blk $to]"
    if {![info exists worst($key)] || $s < $worst($key)} {
        set worst($key) $s; set levels($key) $lv; set example($key) "$fr  ->  $to"
    }
    incr count($key)
}

set rows {}
foreach k [array names worst] { lappend rows [list $worst($k) $count($k) $levels($k) $k $example($k)] }
set rows [lsort -real -index 0 $rows]

set fh [open output_files/${rev}_blocks.txt w]
puts $fh "Failing setup endpoints of $rev at the SDC clock, grouped by block (from -> to)."
puts $fh "$n failing endpoints in total.  slack in ns; levels = logic levels of the worst path."
puts $fh ""
puts $fh [format "%9s %7s %6s  %s" slack endpts levels "block (from -> to)"]
foreach r $rows {
    puts $fh [format "%9.3f %7d %6s  %s" [lindex $r 0] [lindex $r 1] [lindex $r 2] [lindex $r 3]]
    puts $fh [format "%24s worst: %s" "" [lindex $r 4]]
}
close $fh
post_message "wrote output_files/${rev}_blocks.txt, ${rev}_worst30.rpt, ${rev}_worst5_full.rpt ($n failing endpoints)"

delete_timing_netlist
project_close
