# Waves for tb_gsl_mm (gsl_mm: CSR, mailbox, replay DMA)
# aw: add a wave; a missing signal is reported, not fatal
proc aw {args} {
    if {[catch {add wave {*}$args} msg]} { echo "wave: skipped ($msg)" }
}
proc wave_finish {} {
    catch {configure wave -namecolwidth 220}
    catch {configure wave -valuecolwidth 90}
    catch {configure wave -timelineunits us}
    catch {wave zoom full}
}
set T /tb_gsl_mm
set D $T/dut
aw $T/clk $T/rst_n
aw -divider "Avalon-MM slave (processor)"
aw $T/avs_read $T/avs_write
aw -radix unsigned $T/avs_address
aw -radix hex $T/avs_writedata $T/avs_readdata
aw $T/avs_readdatavalid $T/irq
aw -divider "Avalon-MM master (replay DMA -> SDRAM)"
aw $T/avm_read $T/avm_waitrequest
aw -radix hex $T/avm_address
aw $T/avm_readdatavalid
aw -divider "inside"
aw -radix unsigned $D/u_mbox/st
aw $D/u_core/sch_busy $D/u_core/eng_busy
aw $D/u_core/ev_valid $D/u_core/res_valid
wave_finish
