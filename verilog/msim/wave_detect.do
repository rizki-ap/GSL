# Waves for tb_s1fe (Stage-1 front end)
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
set T /tb_s1fe
set D $T/dut
aw $T/clk $T/rst_n $T/x_valid
aw -radix hex $T/x_data
aw -divider "candidates / features"
aw $D/c_valid
aw -radix unsigned $D/c_idx $D/c_kind
aw -radix unsigned $D/u_feat/st
aw $T/sbusy $T/fbusy
aw -divider "events (cls: 1 SW, 2 MB?)"
aw $T/ev_valid
aw -radix unsigned $T/ev_idx $T/ev_cls $T/ev_kind
aw -radix decimal $T/ev_snr_h $T/ev_snr_l $T/ev_crest
aw -radix unsigned $T/ev_rise $T/ev_sw_on $T/ev_mb_on
aw $T/tl_valid
aw -radix unsigned $T/tl_idx $T/tl_tail
wave_finish
