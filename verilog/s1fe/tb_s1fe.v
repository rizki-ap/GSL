`timescale 1ns/1ps
// ============================================================
//  tb_s1fe.v -- plays a recording (in.hex: one frame per line, 4 x s24)
//  through s1fe_top and logs every event / tail record (s1fe_rtl.txt) in the
//  format of s1fe_model.py --dump. run_s1fe.py compares the two.
// ============================================================
module tb_s1fe;
    parameter integer NF = 1000;          // frames in in.hex (override at run time with +nf=<n>)
    parameter integer NFMAX = 2000000;
    parameter integer FRAME_DIV = 800;    // clocks per frame (real time: 100 MHz / fs)
    parameter integer DRAIN = 300000;     // clocks after the last frame
    reg clk = 0, rst_n = 0;
    always #5 clk = ~clk;
    reg [95:0] frames [0:NFMAX-1];
    integer nf;
    reg x_valid = 0; reg [95:0] x_data = 0;

    wire ev_valid, ev_kind, ev_stop, tl_valid;
    wire [39:0] ev_idx, ev_idx_hf, ev_idx_lf, ev_sw_on, ev_mb_pk, ev_mb_on, tl_idx, tl_tail;
    wire signed [17:0] ev_snr_h, ev_snr_l, ev_crest, ev_hfx, ev_prom;
    wire [15:0] ev_rise; wire [1:0] ev_cls, ev_nrec, tl_cap;
    wire [7:0] cf_ovf, tl_drop, late; wire trig_lost, sbusy, fbusy;

    s1fe_top dut (.clk(clk), .rst_n(rst_n), .x_valid(x_valid), .x_data(x_data),
        .ev_valid(ev_valid), .ev_idx(ev_idx), .ev_kind(ev_kind), .ev_idx_hf(ev_idx_hf), .ev_idx_lf(ev_idx_lf),
        .ev_snr_h(ev_snr_h), .ev_snr_l(ev_snr_l), .ev_crest(ev_crest), .ev_rise(ev_rise), .ev_hfx(ev_hfx),
        .ev_prom(ev_prom), .ev_cls(ev_cls), .ev_sw_on(ev_sw_on), .ev_mb_pk(ev_mb_pk), .ev_mb_on(ev_mb_on),
        .ev_nrec(ev_nrec), .ev_stop(ev_stop), .tl_valid(tl_valid), .tl_idx(tl_idx), .tl_tail(tl_tail),
        .tl_cap(tl_cap), .cf_ovf_cnt(cf_ovf), .tl_drop_cnt(tl_drop), .cand_trig_lost(trig_lost),
        .stream_busy(sbusy), .feat_busy(fbusy), .late_cnt(late));

    integer f, i, overrun;
    initial begin
        if (!$value$plusargs("nf=%d", nf)) nf = NF;
        $readmemh("in.hex", frames, 0, nf - 1);
        f = $fopen("s1fe_rtl.txt", "w");
        overrun = 0;
        repeat (5) @(posedge clk); rst_n = 1;
        for (i = 0; i < nf; i = i + 1) begin
            @(posedge clk); x_valid <= 1; x_data <= frames[i];
            @(posedge clk); x_valid <= 0;
            repeat (FRAME_DIV - 2) @(posedge clk);
            if (sbusy) overrun = overrun + 1;
        end
        repeat (DRAIN) @(posedge clk);
        $fwrite(f, "ST overrun=%0d cf_ovf=%0d tl_drop=%0d trig_lost=%0d late=%0d feat_busy=%0d\n", overrun, cf_ovf, tl_drop, trig_lost, late, fbusy);
        $fclose(f);
        $finish;
    end
    always @(posedge clk) begin
        if (ev_valid)
            $fwrite(f, "EV %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d\n",
                ev_idx, ev_kind, ev_idx_hf, ev_idx_lf, ev_snr_h, ev_snr_l, ev_crest, ev_rise, ev_hfx, ev_prom,
                ev_cls, ev_sw_on, ev_mb_pk, ev_mb_on, ev_nrec, ev_stop);
        if (dut.c_valid)
            $fwrite(f, "CD %0d %0d %0d %0d %0d\n", dut.c_idx, dut.c_kind, dut.c_nh, dut.c_nl, dut.c_ne);
        if (tl_valid)
            $fwrite(f, "TL %0d %0d %0d\n", tl_idx, tl_tail, tl_cap);
    end
`ifdef S1FE_DBG
    always begin
        #20000000;
        if (dut.u_feat.st != 0)
            $display("t=%0t feat st=%0d sj=%0d sb=%0d sop=%0d sring=%0d hi=%0d AI=%0d ph=%0d rch=%0d mlo=%0d mhi=%0d", $time,
                dut.u_feat.st, dut.u_feat.sj, dut.u_feat.sb, dut.u_feat.sop, dut.u_feat.sring, dut.u_feat.hi,
                dut.u_feat.AI, dut.u_feat.ph, dut.u_feat.rch, dut.u_feat.mlo, dut.u_feat.mhi);
    end
`endif
endmodule
