# Waves for tb_gsl_core (fe_cond + s1fe + evt_sched + gcc_engine)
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
set T /tb_gsl_core
set D $T/dut
aw $T/clk $T/rst_n $T/run
aw -radix unsigned $T/rp_level
aw -divider "streams"
aw $T/x_valid
aw -radix decimal $T/x_ts
aw -radix hex $T/x_data
aw $T/y_valid
aw -divider "Stage-1 events (cls: 1 SW, 2 MB?)"
aw $T/ev_valid
aw -radix unsigned $T/ev_id $T/ev_cls $T/ev_kind
aw -radix decimal $T/ev_ts
aw $T/tl_valid
aw -divider "scheduler / engine"
aw $D/sch_busy $D/eng_busy
aw $T/job_valid
aw -radix unsigned $T/job_id $T/job_type $T/job_band $T/job_host
aw $T/hj_req $T/hj_ack
aw -radix unsigned $D/u_eng/state
aw $T/late_valid
aw -divider "results"
aw $T/res_valid $T/res_err
aw -radix decimal $T/res_lag
aw $T/lw_we
wave_finish
