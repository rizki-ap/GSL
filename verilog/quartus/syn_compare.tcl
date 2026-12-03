# ============================================================
# syn_compare.tcl -- DE10-Standard vs DE10-Nano: syn_check.tcl results side by side
#
#   cd verilog/quartus
#   quartus_sh -t syn_check.tcl gsl_core              DE10-Standard build  (gsl_syn_gsl_core)
#   quartus_sh -t syn_check.tcl gsl_core de10nano     DE10-Nano build      (gsl_syn_gsl_core_nano)
#   quartus_sh -t syn_compare.tcl gsl_core            compare the two
#   quartus_sh -t syn_compare.tcl gsl_core 80mhz      compare the two 80 MHz builds
#   quartus_sh -t syn_compare.tcl gsl_syn_gsl_core gsl_syn_gsl_core_nano_80mhz   any two revisions
#
# Reads output_files/<rev>.fit.summary, .sta.summary, .sta.rpt (Fmax summary) and .fit.rpt
# (resources by entity) of both revisions. Writes output_files/<top>_board_compare.txt
# (or compare_<revA>_vs_<revB>.txt) and prints it. Runs in plain tclsh too.
# ============================================================
if {[info exists quartus(args)]} { set args $quartus(args) } else { set args $argv }
set here [file dirname [file normalize [info script]]]
cd $here

set clk ""
set names {}
foreach a $args {
    if {[regexp -nocase {^([0-9]+(?:\.[0-9]+)?)\s*mhz$} $a -> f]} {
        if {$f != 100} { set clk _[string map {. p} $f]mhz }
    } else { lappend names $a }
}
if {[llength $names] == 2} {
    lassign $names revA revB
    set out output_files/compare_${revA}_vs_${revB}.txt
} else {
    set top [expr {[llength $names] ? [lindex $names 0] : "gsl_core"}]
    set revA gsl_syn_${top}${clk}
    set revB gsl_syn_${top}_nano${clk}
    set out output_files/${top}${clk}_board_compare.txt
}

proc slurp {f} {
    if {![file exists $f]} { return "" }
    set fh [open $f r]; set t [read $fh]; close $fh; return $t
}

# clock period of a revision (from its .sdc; the old DE10-Standard runs used gsl_syn.sdc, 10 ns)
proc period_of {rev} {
    foreach f [list $rev.sdc gsl_syn.sdc] {
        if {[regexp {create_clock[^\n]*-period\s+([0-9.]+)} [slurp $f] -> p]} { return $p }
    }
    return 10.0
}

# fit.summary "Key : value" lines
proc fit_info {rev} {
    set d [dict create]
    foreach l [split [slurp output_files/$rev.fit.summary] "\n"] {
        if {[regexp {^\s*([^:]+?)\s*:\s*(.*)$} $l -> k v]} { dict set d $k $v }
    }
    return $d
}

# sta.summary -> list of {corner check slack tns}
proc sta_info {rev} {
    set rows {}
    set type ""; set slack ""
    foreach l [split [slurp output_files/$rev.sta.summary] "\n"] {
        if {[regexp {^Type\s*:\s*(.*)$} $l -> type]} { set slack ""; continue }
        if {[regexp {^Slack\s*:\s*(\S+)} $l -> slack]} continue
        if {[regexp {^TNS\s*:\s*(\S+)} $l -> tns] && $type ne ""} {
            # "Slow 1100mV 85C Model Setup 'clk'" -> corner "Slow 1100mV 85C", check "Setup"
            if {[regexp {^(.*?)\s+Model\s+(.*?)\s+'} $type -> corner check]} {
                lappend rows [list $corner $check $slack $tns]
            }
            set type ""
        }
    }
    return $rows
}

# Fmax summary tables of sta.rpt -> list of {corner fmax restricted}
proc fmax_info {rev} {
    set rows {}
    set corner ""
    foreach l [split [slurp output_files/$rev.sta.rpt] "\n"] {
        if {[regexp {;\s*(.*?)\s+Model Fmax Summary\s*;} $l -> corner]} continue
        if {$corner ne "" && [regexp {^;\s*([0-9.]+)\s*MHz\s*;\s*([0-9.]+)\s*MHz\s*;\s*clk} $l -> f r]} {
            lappend rows [list $corner $f $r]; set corner ""
        }
    }
    return $rows
}

# fit.rpt "Resource Utilization by Entity": node -> {ALMs M10K DSP} for the top levels
proc ent_info {rev} {
    set t [slurp output_files/$rev.fit.rpt]
    set i [string first "; Fitter Resource Utilization by Entity" $t]
    if {$i < 0} { return {} }
    set rows {}
    set n 0
    foreach l [lrange [split [string range $t $i end] "\n"] 4 end] {
        if {[string match "+*" $l]} break
        set c [split $l ";"]
        if {[llength $c] < 14} continue
        set node [lindex $c 1]
        regexp {^(\s*)} $node -> ind
        set depth [expr {([string length $ind] - 1) / 3}]
        if {$depth > 3} continue
        set name [string trim $node]
        if {[string match "*altsyncram*" $name] || [string match "*auto_generated*" $name]
            || [string match "*altshift_taps*" $name] || [string match "*shift_taps*" $name]} continue
        regsub {^\|} $name "" name; regsub {\|$} $name "" name
        regsub {^[^:]*:} $name "" inst
        if {$depth == 0} { set inst $name }
        set alm [lindex [string trim [lindex $c 2]] 0]
        set m10k [string trim [lindex $c 11]]
        set dsp [string trim [lindex $c 12]]
        lappend rows [list $depth $inst $alm $m10k $dsp]
    }
    return $rows
}

proc worst {rows check} {
    set w ""
    foreach r $rows {
        lassign $r corner chk s
        if {$chk eq $check && ($w eq "" || $s < [lindex $w 1])} { set w [list $corner $s] }
    }
    return $w
}

set lines {}
proc out {s} { global lines; lappend lines $s }

set ok 1
foreach r [list $revA $revB] {
    if {![file exists output_files/$r.fit.summary]} {
        puts "missing output_files/$r.fit.summary -- run syn_check.tcl for $r first"; set ok 0
    }
}
if {!$ok} { exit 1 }

set FA [fit_info $revA]; set FB [fit_info $revB]
set SA [sta_info $revA]; set SB [sta_info $revB]
set PA [period_of $revA]; set PB [period_of $revB]

out "Implementation comparison: $revA  vs  $revB"
out "(syn_check.tcl results; detector RTL alone, ports as virtual pins)"
out ""
set fmt "%-34s | %-30s | %-30s"
out [format $fmt "" $revA $revB]
out [string repeat - 100]
proc g {d k} { if {[dict exists $d $k]} { return [dict get $d $k] } ; return "-" }
foreach {lab key} {
    "Device"                 "Device"
    "Fitter status"          "Fitter Status"
    "ALMs"                   "Logic utilization (in ALMs)"
    "Registers"              "Total registers"
    "Block memory bits"      "Total block memory bits"
    "M10K blocks"            "Total RAM Blocks"
    "DSP blocks"             "Total DSP Blocks"
} {
    set a [g $FA $key]; set b [g $FB $key]
    if {$key eq "Fitter Status"} { regsub { - .*} $a "" a; regsub { - .*} $b "" b }
    out [format $fmt $lab $a $b]
}
out [format $fmt "Clock constraint" "[format %.1f [expr {1000.0/$PA}]] MHz ($PA ns)" "[format %.1f [expr {1000.0/$PB}]] MHz ($PB ns)"]
foreach chk {Setup Hold} {
    set wa [worst $SA $chk]; set wb [worst $SB $chk]
    set ta [expr {$wa eq "" ? "-" : "[lindex $wa 1] ns ([lindex $wa 0])"}]
    set tb [expr {$wb eq "" ? "-" : "[lindex $wb 1] ns ([lindex $wb 0])"}]
    out [format $fmt "Worst $chk slack" $ta $tb]
}
set wa [worst $SA Setup]; set wb [worst $SB Setup]
set fa [expr {$wa eq "" ? "-" : [format "%.1f MHz" [expr {1000.0 / ($PA - [lindex $wa 1])}]]}]
set fb [expr {$wb eq "" ? "-" : [format "%.1f MHz" [expr {1000.0 / ($PB - [lindex $wb 1])}]]}]
out [format $fmt "Fmax (period - worst setup slack)" $fa $fb]
out [format $fmt "Clock meets constraint" \
        [expr {$wa eq "" ? "-" : ([lindex $wa 1] >= 0 ? "yes" : "NO")}] \
        [expr {$wb eq "" ? "-" : ([lindex $wb 1] >= 0 ? "yes" : "NO")}]]

out ""
out "Timing corners (slack ns / TNS ns)"
out [string repeat - 100]
foreach {rev rows} [list $revA $SA $revB $SB] {
    out "$rev:"
    foreach r $rows {
        lassign $r corner chk s tns
        if {$chk in {Setup Hold}} { out [format "    %-24s %-6s %8s  %10s" $corner $chk $s $tns] }
    }
}
set MA [fmax_info $revA]; set MB [fmax_info $revB]
if {[llength $MA] || [llength $MB]} {
    out ""
    out "Fmax summary (Timing Analyzer, per slow corner)"
    out [string repeat - 100]
    foreach {rev rows} [list $revA $MA $revB $MB] {
        foreach r $rows { out [format "    %-26s %-24s %s MHz (restricted %s MHz)" $rev [lindex $r 0] [lindex $r 1] [lindex $r 2]] }
    }
}

set EA [ent_info $revA]; set EB [ent_info $revB]
if {[llength $EA] && [llength $EB]} {
    out ""
    out "Resources by block (ALMs needed / M10K / DSP)"
    out [string repeat - 100]
    out [format "%-40s | %-26s | %-26s" "block" $revA $revB]
    set dB [dict create]
    foreach r $EB { dict set dB "[lindex $r 0]/[lindex $r 1]" $r }
    foreach r $EA {
        lassign $r depth inst alm m10k dsp
        set k "$depth/$inst"
        set b [expr {[dict exists $dB $k] ? [dict get $dB $k] : {- - - - -}}]
        out [format "%-40s | %9s %5s %4s       | %9s %5s %4s" "[string repeat {  } $depth]$inst" \
                $alm $m10k $dsp [lindex $b 2] [lindex $b 3] [lindex $b 4]]
    }
}

set fh [open $out w]; puts $fh [join $lines "\n"]; close $fh
puts [join $lines "\n"]
puts "\nwritten: $out"
