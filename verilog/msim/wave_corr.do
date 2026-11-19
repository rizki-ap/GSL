# Waves for tb_gcc_engine (correlation engine unit test)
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
set T /tb_gcc_engine
set D $T/dut
aw -divider "job"
aw $T/clk $T/rst_n $D/job_valid $D/job_ready
aw -radix unsigned $D/job_id $D/job_type $D/job_band $D/job_start $D/job_len $D/job_maxlag
aw -divider "sequencer (0 idle 1 load 2/3 fft 4 xspec 5-7 ifft 8 peak 9 done)"
aw -radix unsigned $D/state
aw $D/ld_busy $D/fft_busy $D/xp_busy $D/ps_busy
aw -radix unsigned $D/fft_bfp_exp $D/ez0 $D/ez1
aw -divider "result"
aw $D/res_valid $D/res_err
aw -radix decimal $D/res_lag
aw $D/lw_we
aw -radix unsigned $D/lw_idx
wave_finish
