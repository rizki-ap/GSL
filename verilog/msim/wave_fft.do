# Waves for tb_fft2048 (FFT unit test)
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
set D /tb_fft2048/dut
aw /tb_fft2048/clk $D/fft_start $D/fft_inverse $D/fft_busy $D/fft_done $D/fft_err
aw -radix unsigned $D/fft_buf_sel $D/fft_bfp_exp $D/state $D/stage
aw $D/mem_active $D/mem_we0 $D/mem_we1
wave_finish
