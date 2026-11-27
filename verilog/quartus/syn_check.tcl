# ============================================================
# syn_check.tcl -- Quartus synthesis / fit / timing check of the detector RTL
#
#   cd verilog/quartus
#   quartus_sh -t syn_check.tcl                 top = gsl_mm (default)
#   quartus_sh -t syn_check.tcl gsl_core        top = gsl_core
#   quartus_sh -t syn_check.tcl gsl_mm map     analysis & synthesis only (fast)
#
# Arguments: [top] [step]
#   top   gsl_mm | gsl_core | gcc_engine | s1fe_top
#   step  map | fit | all (default all = synthesis + fitter + timing analysis)
# The 100 kHz build is checked (s1fe_cfg.vh = s1fe_cfg_100k.vh, xcw_100k.hex).
#
# No board, pins or Platform Designer needed: every port except clk becomes a
# virtual pin, clk is constrained to 100 MHz (gsl_syn.sdc). The results answer:
# does the RTL synthesize in Quartus, does it fit the DE10-Standard's
# 5CSXFC6D6F31C6 (ALMs, M10K, DSP), and does it meet 100 MHz.
# The board project (Platform Designer, Nios V, SDRAM) is soc/board/.
#
# Tested flow: Quartus Prime Lite / Standard 24.1 (Cyclone V is in Lite).
# ============================================================
package require ::quartus::project
package require ::quartus::flow

set top  [expr {[llength $quartus(args)] > 0 ? [lindex $quartus(args) 0] : "gsl_mm"}]
set step [expr {[llength $quartus(args)] > 1 ? [lindex $quartus(args) 1] : "all"}]
set fs   100k

set here [file dirname [file normalize [info script]]]
cd $here
set V [file normalize [file join $here ..]]

# ---------------- RTL ----------------
set fft  {corr/fft_sdp_ram.v corr/fft_buf_bank.v corr/fft2048_twiddle_rom.v corr/fft2048_bfly.v corr/fft2048.v}
set corr [concat $fft {corr/xspec_unit.v corr/xspec.v corr/gcc_loader.v corr/peak_search.v corr/gcc_engine.v}]
set s1fe {detect/s1fe_top.v detect/s1_stream.v detect/s1_cand.v detect/s1_feat.v detect/s1_tail.v}
set core [concat {core/gsl_core.v core/evt_sched.v frontend/replay_src.v frontend/timebase.v
                  frontend/fe_cond.v frontend/mb_decim.v frontend/cap_ring.v} $s1fe $corr]
switch -- $top {
    gsl_mm     { set rtl [concat {soc/gsl_mm.v soc/gsl_mbox.v soc/gsl_replay_dma.v} $core]; set topfile soc/gsl_mm.v }
    gsl_core   { set rtl $core;  set topfile core/gsl_core.v }
    gcc_engine { set rtl $corr;  set topfile corr/gcc_engine.v }
    s1fe_top   { set rtl $s1fe;  set topfile detect/s1fe_top.v }
    default    { post_message -type error "unknown top '$top' (gsl_mm, gsl_core, gcc_engine, s1fe_top)"; qexit -error }
}

# ---------------- ROM files and s1fe configuration ----------------
# The RTL opens its ROMs by name ($readmemh): copy them into the project folder.
set roms [list frontend/fe_fdelay.hex frontend/decim63.hex corr/tw2048_re.hex corr/tw2048_im.hex \
              corr/rsqrt1024.hex corr/xcw_$fs.hex corr/taper256.hex detect/s1fe_bq_$fs.hex \
              detect/s1fe_ap.hex detect/s1fe_log.hex detect/s1fe_exp.hex]
set missing {}
foreach f $roms {
    if {[file exists [file join $V $f]]} { file copy -force [file join $V $f] $here } else { lappend missing $f }
}
# s1fe includes detect/s1fe_cfg.vh (found next to the source first): it must be the 100 kHz one
if {[file exists [file join $V detect s1fe_cfg_$fs.vh]]} {
    file copy -force [file join $V detect s1fe_cfg_$fs.vh] [file join $V detect s1fe_cfg.vh]
} else { lappend missing detect/s1fe_cfg_$fs.vh }
if {[llength $missing] > 0} {
    post_message -type error "missing: $missing -- generate the ROMs first (python msim/run_msim.py core, or make roms in core/)"
    qexit -error
}

# ---------------- project ----------------
set rev gsl_syn_$top
project_new $rev -overwrite
set_global_assignment -name FAMILY "Cyclone V"
set_global_assignment -name DEVICE 5CSXFC6D6F31C6
set_global_assignment -name TOP_LEVEL_ENTITY $top
set_global_assignment -name PROJECT_OUTPUT_DIRECTORY output_files
set_global_assignment -name SEARCH_PATH $here
set_global_assignment -name NUM_PARALLEL_PROCESSORS ALL
# s1_ram zero-fills 2^14 words in an initial loop; Quartus stops at 5000 iterations by default
set_global_assignment -name VERILOG_CONSTANT_LOOP_LIMIT 70000
set_global_assignment -name MIN_CORE_JUNCTION_TEMP 0
set_global_assignment -name MAX_CORE_JUNCTION_TEMP 85
set_global_assignment -name SDC_FILE gsl_syn.sdc
foreach f $rtl { set_global_assignment -name VERILOG_FILE [file join .. $f] }

# every port except clk -> virtual pin (parsed from the top-level port list)
set fh [open [file join $V $topfile] r]; set src [read $fh]; close $fh
set m0 [string first "module $top" $src]
set src [string range $src $m0 [string first ");" $src $m0]]       ;# the port list only
set nvp 0
foreach {all dir name} [regexp -all -inline -line \
        {^\s*(input|output)\s+(?:wire|reg)?\s*(?:signed)?\s*(?:\[[^\]]+\])?\s*(\w+)} $src] {
    if {$name eq "clk"} continue
    set_instance_assignment -name VIRTUAL_PIN ON -to $name
    set_instance_assignment -name VIRTUAL_PIN ON -to "${name}\[*\]"
    incr nvp
}
post_message "top $top: $nvp ports as virtual pins, clk at 100 MHz, 100 kHz build"
export_assignments

# ---------------- run ----------------
proc show_summary {f} {
    if {![file exists $f]} return
    set fh [open $f r]; puts [read $fh]; close $fh
}
proc show_fmax {rpt} {
    if {![file exists $rpt]} return
    set fh [open $rpt r]; set lines [split [read $fh] "\n"]; close $fh
    set on 0
    foreach l $lines {
        if {[string match "*Fmax Summary*" $l]} { set on 1; set n 0 }
        if {$on} { puts $l; incr n; if {$n > 12 || ($n > 3 && [string trim $l] eq "")} { set on 0 } }
    }
}
set ok 1
if {[catch {execute_module -tool map} r]} { post_message -type error "Analysis & Synthesis failed: see output_files/$rev.map.rpt"; set ok 0 }
if {$ok && $step ne "map"} {
    if {[catch {execute_module -tool fit} r]} { post_message -type error "Fitter failed: see output_files/$rev.fit.rpt"; set ok 0 }
    if {$ok && $step eq "all"} {
        if {[catch {execute_module -tool sta} r]} { post_message -type error "Timing Analyzer failed"; set ok 0 }
    }
}
puts "\n==================== $rev ===================="
show_summary output_files/$rev.map.summary
show_summary output_files/$rev.fit.summary
show_summary output_files/$rev.sta.summary
show_fmax output_files/$rev.sta.rpt
project_close
if {!$ok} { qexit -error }
puts "syn_check: done. Full reports in verilog/quartus/output_files/ (or open $rev.qpf in Quartus)."
