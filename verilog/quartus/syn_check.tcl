# ============================================================
# syn_check.tcl -- Quartus synthesis / fit / timing check of the detector RTL
#
#   cd verilog/quartus
#   quartus_sh -t syn_check.tcl                          top = gsl_mm, DE10-Standard (default)
#   quartus_sh -t syn_check.tcl gsl_core                 top = gsl_core, DE10-Standard
#   quartus_sh -t syn_check.tcl gsl_core de10nano        top = gsl_core, DE10-Nano
#   quartus_sh -t syn_check.tcl gsl_core de10nano 80mhz  ... with an 80 MHz clock constraint
#   quartus_sh -t syn_check.tcl gsl_mm map               analysis & synthesis only (fast)
#
# Arguments, in any order (each one optional):
#   top    gsl_mm | gsl_core | gcc_engine | s1fe_top        (default gsl_mm)
#   board  de10std | de10nano                               (default de10std)
#   step   map | fit | all                                  (default all = synthesis + fitter + timing)
#   clock  <N>mhz, e.g. 100mhz, 80mhz                       (default 100mhz)
#
#   board     device            speed grade   junction temperature (timing corners)
#   de10std   5CSXFC6D6F31C6    6 (C6)        0 .. 85 C   (commercial)
#   de10nano  5CSEBA6U23I7      7 (I7)        -40 .. 100 C (industrial)
#
# Revision (project) name: gsl_syn_<top>, plus _nano for the DE10-Nano and _<N>mhz for a clock
# other than 100 MHz, e.g. gsl_syn_gsl_core (DE10-Standard, 100 MHz, as before) and
# gsl_syn_gsl_core_nano. Each revision keeps its own reports in output_files/, so the boards
# can be compared afterwards:
#   quartus_sta -t timing_paths.tcl gsl_syn_gsl_core_nano   failing paths of one revision
#   quartus_sh  -t syn_compare.tcl gsl_core                 DE10-Standard vs DE10-Nano side by side
# The clock constraint is written to <revision>.sdc (gsl_syn.sdc is no longer used).
#
# The 100 kHz build is checked: 100 kHz input and correlation (xcw_100k.hex), s1fe at 50 kHz
# behind hb_dec2 (s1fe_cfg.vh = s1fe_cfg_50k.vh, s1fe_bq_50k.hex).
# No board, pins or Platform Designer needed: every port except clk becomes a
# virtual pin. The results answer: does the RTL synthesize in Quartus, does it fit
# the board's FPGA (ALMs, M10K, DSP), and does it meet the clock.
# The board project (Platform Designer, Nios V, SDRAM) is soc/board/ (DE10-Standard).
#
# Tested flow: Quartus Prime Lite / Standard 24.1 (Cyclone V is in Lite).
# ============================================================
package require ::quartus::project
package require ::quartus::flow

set top   gsl_mm
set step  all
set board de10std
set mhz   100
foreach a $quartus(args) {
    set a [string tolower $a]
    if {$a in {gsl_mm gsl_core gcc_engine s1fe_top}} { set top $a
    } elseif {$a in {map fit all}} { set step $a
    } elseif {$a in {de10std de10-standard standard}} { set board de10std
    } elseif {$a in {de10nano de10-nano nano}} { set board de10nano
    } elseif {[regexp {^([0-9]+(?:\.[0-9]+)?)\s*(?:mhz)?$} $a -> f] && $f >= 10 && $f <= 400} { set mhz $f
    } else {
        post_message -type error "unknown argument '$a' (top: gsl_mm gsl_core gcc_engine s1fe_top; board: de10std de10nano; step: map fit all; clock: e.g. 80mhz)"
        qexit -error
    }
}
switch -- $board {
    de10std  { set device 5CSXFC6D6F31C6; set tmin 0;   set tmax 85;  set bname "DE10-Standard" }
    de10nano { set device 5CSEBA6U23I7;   set tmin -40; set tmax 100; set bname "DE10-Nano" }
}
set fs   100k
set fs1  50k                          ;# s1fe sample rate (hb_dec2 output)

set here [file dirname [file normalize [info script]]]
cd $here
set V [file normalize [file join $here ..]]

# ---------------- RTL ----------------
set fft  {corr/fft_sdp_ram.v corr/fft_buf_bank.v corr/fft2048_twiddle_rom.v corr/fft2048_bfly.v corr/fft2048.v}
set corr [concat $fft {corr/xspec_unit.v corr/xspec.v corr/gcc_loader.v corr/peak_search.v corr/gcc_engine.v}]
set s1fe {detect/s1fe_top.v detect/s1_stream.v detect/s1_cand.v detect/s1_feat.v detect/s1_tail.v}
set core [concat {core/gsl_core.v core/evt_sched.v frontend/replay_src.v frontend/timebase.v
                  frontend/fe_cond.v frontend/mb_decim.v frontend/cap_ring.v frontend/hb_dec2.v} $s1fe $corr]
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
              corr/rsqrt1024.hex corr/xcw_$fs.hex corr/taper256.hex detect/s1fe_bq_$fs1.hex \
              detect/s1fe_ap.hex detect/s1fe_log.hex detect/s1fe_exp.hex]
set missing {}
foreach f $roms {
    if {[file exists [file join $V $f]]} { file copy -force [file join $V $f] $here } else { lappend missing $f }
}
# s1fe includes detect/s1fe_cfg.vh (found next to the source first): it must be the 50 kHz one
if {[file exists [file join $V detect s1fe_cfg_$fs1.vh]]} {
    file copy -force [file join $V detect s1fe_cfg_$fs1.vh] [file join $V detect s1fe_cfg.vh]
} else { lappend missing detect/s1fe_cfg_$fs1.vh }
if {[llength $missing] > 0} {
    post_message -type error "missing: $missing -- generate the ROMs first (make roms in core/)"
    qexit -error
}

# ---------------- project ----------------
set rev gsl_syn_$top
if {$board eq "de10nano"} { append rev _nano }
if {$mhz != 100} { append rev _[string map {. p} $mhz]mhz }
set period [format %.3f [expr {1000.0 / $mhz}]]

# clock constraint of this revision
set fh [open $rev.sdc w]
puts $fh "# $rev.sdc -- written by syn_check.tcl ($bname, $device): detector RTL alone, virtual pins"
puts $fh "create_clock -name clk -period $period \[get_ports clk\]"
puts $fh "derive_clock_uncertainty"
puts $fh "# rst_n is an asynchronous reset from a virtual pin: no I/O timing."
puts $fh "set_false_path -from \[get_ports -nowarn rst_n\]"
close $fh

project_new $rev -overwrite
set_global_assignment -name FAMILY "Cyclone V"
set_global_assignment -name DEVICE $device
set_global_assignment -name TOP_LEVEL_ENTITY $top
set_global_assignment -name PROJECT_OUTPUT_DIRECTORY output_files
set_global_assignment -name SEARCH_PATH $here
set_global_assignment -name NUM_PARALLEL_PROCESSORS ALL
# s1_ram zero-fills 2^14 words in an initial loop; Quartus stops at 5000 iterations by default
set_global_assignment -name VERILOG_CONSTANT_LOOP_LIMIT 70000
set_global_assignment -name MIN_CORE_JUNCTION_TEMP $tmin
set_global_assignment -name MAX_CORE_JUNCTION_TEMP $tmax
set_global_assignment -name SDC_FILE $rev.sdc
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
post_message "top $top on $bname ($device, $tmin..$tmax C): $nvp ports as virtual pins, clk at $mhz MHz ($period ns), 100 kHz input, s1fe at 50 kHz"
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
puts "\n==================== $rev  ($bname, $device, $mhz MHz) ===================="
show_summary output_files/$rev.map.summary
show_summary output_files/$rev.fit.summary
show_summary output_files/$rev.sta.summary
show_fmax output_files/$rev.sta.rpt
project_close
if {!$ok} { qexit -error }
puts "syn_check: done. Full reports in verilog/quartus/output_files/ (or open $rev.qpf in Quartus)."
