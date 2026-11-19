// ============================================================
//  tb_gsl_core.v  -- gsl_core testbench
//
//  Plays a 4-channel recording through gsl_core (FRAME_DIV clocks per
//  sample) and logs everything for  core_check.py check.
//
//  Plusargs (written by core_check.py prepare):
//    +stim=<file>     hex, one 64-bit frame per line {ch0..ch3} s16
//    +nframes=<n>     number of frames in the file
//    +cfg=<file>      31 integers, order in core_model.py (CFG_KEYS)
//    +hj=<file>       optional processor jobs, one per line:
//                     frame type band tag start len maxlag tstep
//                     (requested once <frame> frames have been replayed)
//    +out=<prefix>    output files <prefix>_x.txt, _y.txt, _ev.txt
//  Parameter FRAME_DIV: 1000 = real time @ 100 MHz at 100 kHz. s1fe needs
//  about 620 cycles per frame, so FRAME_DIV >= 700.
// ============================================================
`timescale 1ns/1ps

module tb_gsl_core;
    parameter FRAME_DIV = 1000;
    localparam integer MAXF = 1048576;             // 10.5 s of audio
    localparam integer MAXH = 16;

    reg clk = 1'b0;
    always #5 clk = ~clk;
    reg rst_n = 1'b0;

    // ---------------- stimulus ----------------
    reg  [63:0] stim [0:MAXF-1];
    integer     nframes, wp;
    reg         run = 1'b0, rp_wr_en = 1'b0;
    reg  [63:0] rp_wr_data = 64'd0;
    wire [10:0] rp_level;
    wire        rp_underflow;

    // ---------------- configuration ----------------
    reg [63:0] fe_gain, fe_offset;
    reg [35:0] fe_dtrim;
    reg        fe_dcblk_en, mode;
    reg [1:0]  job_en, mb_bands;
    reg [11:0] sw_pre, sw_len, mb_pre, mb_len;
    reg [6:0]  sw_maxlag, mb_maxlag, sw_floor, mb_floor;
    reg [23:0] sw_tstep, mb_tstep;
    reg [4:0]  lwext;
    reg [10:0] sw_band_lo, sw_band_hi, mb_band_lo, mb_band_hi;

    // ---------------- processor jobs ----------------
    integer    hj_fr [0:MAXH-1], hj_v [0:MAXH-1][0:6];
    integer    hf, h0, h1, h2, h3, h4, h5, h6;
    integer    nhj, hk;
    reg        hj_req = 1'b0, hj_type = 1'b0;
    reg [1:0]  hj_band = 2'd0;
    reg [15:0] hj_tag = 16'd0;
    reg [31:0] hj_start = 32'd0;
    reg [11:0] hj_len = 12'd0;
    reg [6:0]  hj_maxlag = 7'd0;
    reg [23:0] hj_tstep = 24'd0;
    wire       hj_ack;

    // ---------------- DUT ----------------
    wire         x_valid, y_valid;
    wire [71:0]  x_data, y_data;
    wire [63:0]  x_ts, y_ts, ev_ts, tl_ts;
    wire [31:0]  y_idx;
    wire         ev_valid, ev_kind, ev_stop, tl_valid;
    wire [15:0]  ev_id;
    wire [31:0]  ev_d_idx, ev_d_lf, ev_d_swon, ev_d_mbpk, ev_d_mbon, tl_d_tail;
    wire [1:0]   ev_cls, ev_nrec, tl_cap;
    wire [17:0]  ev_snr_h, ev_snr_l, ev_crest, ev_hfx, ev_prom;
    wire [15:0]  ev_rise;
    wire         job_valid, job_type, job_host, late_valid, late_type, late_host;
    wire [1:0]   job_band, late_band;
    wire [15:0]  job_id, late_id, late_cnt, ovf_cnt;
    wire [12:0]  job_start;
    wire         res_valid, res_type, res_host, res_err, lw_we, busy;
    wire [1:0]   res_band;
    wire [15:0]  res_id;
    wire [47:0]  res_lag;
    wire [107:0] res_pk, res_side, lw_data;
    wire [9:0]   res_exp_z;
    wire [14:0]  res_exp_r;
    wire [35:0]  res_sh;
    wire [8:0]   lw_idx;
    wire [7:0]   s1_cf_ovf, s1_tl_drop, s1_late;
    wire         s1_trig_lost;

    gsl_core #(.FRAME_DIV(FRAME_DIV)) dut (
        .clk(clk), .rst_n(rst_n),
        .run(run), .src_sel(1'b1), .rp_wr_en(rp_wr_en), .rp_wr_data(rp_wr_data),
        .rp_level(rp_level), .rp_underflow(rp_underflow), .adc_valid(1'b0), .adc_data(64'd0),
        .cfg_fe_gain(fe_gain), .cfg_fe_offset(fe_offset), .cfg_fe_dtrim(fe_dtrim),
        .cfg_fe_dcblk_en(fe_dcblk_en), .cfg_mode(mode), .cfg_job_en(job_en), .cfg_mb_bands(mb_bands),
        .cfg_sw_pre(sw_pre), .cfg_sw_len(sw_len), .cfg_sw_maxlag(sw_maxlag), .cfg_sw_tstep(sw_tstep),
        .cfg_mb_pre(mb_pre), .cfg_mb_len(mb_len), .cfg_mb_maxlag(mb_maxlag), .cfg_mb_tstep(mb_tstep),
        .cfg_lwext(lwext),
        .cfg_sw_band_lo(sw_band_lo), .cfg_sw_band_hi(sw_band_hi), .cfg_sw_floor(sw_floor),
        .cfg_mb_band_lo(mb_band_lo), .cfg_mb_band_hi(mb_band_hi), .cfg_mb_floor(mb_floor),
        .hj_req(hj_req), .hj_ack(hj_ack), .hj_type(hj_type), .hj_band(hj_band), .hj_tag(hj_tag),
        .hj_start(hj_start), .hj_len(hj_len), .hj_maxlag(hj_maxlag), .hj_tstep(hj_tstep),
        .x_valid(x_valid), .x_data(x_data), .x_ts(x_ts),
        .y_valid(y_valid), .y_data(y_data), .y_ts(y_ts), .y_idx(y_idx),
        .ev_valid(ev_valid), .ev_id(ev_id), .ev_ts(ev_ts), .ev_d_idx(ev_d_idx), .ev_d_lf(ev_d_lf),
        .ev_d_swon(ev_d_swon), .ev_d_mbpk(ev_d_mbpk), .ev_d_mbon(ev_d_mbon), .ev_kind(ev_kind),
        .ev_cls(ev_cls), .ev_nrec(ev_nrec), .ev_stop(ev_stop), .ev_snr_h(ev_snr_h),
        .ev_snr_l(ev_snr_l), .ev_crest(ev_crest), .ev_rise(ev_rise), .ev_hfx(ev_hfx),
        .ev_prom(ev_prom), .tl_valid(tl_valid), .tl_ts(tl_ts), .tl_d_tail(tl_d_tail), .tl_cap(tl_cap),
        .job_valid(job_valid), .job_type(job_type), .job_band(job_band), .job_host(job_host),
        .job_id(job_id), .job_start(job_start),
        .late_valid(late_valid), .late_id(late_id), .late_type(late_type), .late_band(late_band),
        .late_host(late_host), .late_cnt(late_cnt), .ovf_cnt(ovf_cnt),
        .res_valid(res_valid), .res_type(res_type), .res_band(res_band), .res_host(res_host),
        .res_id(res_id), .res_lag(res_lag), .res_pk(res_pk), .res_side(res_side),
        .res_exp_z(res_exp_z), .res_exp_r(res_exp_r), .res_sh(res_sh), .res_err(res_err),
        .lw_we(lw_we), .lw_idx(lw_idx), .lw_data(lw_data),
        .busy(busy), .s1_cf_ovf(s1_cf_ovf), .s1_tl_drop(s1_tl_drop), .s1_trig_lost(s1_trig_lost),
        .s1_late(s1_late)
    );

    // ---------------- helpers ----------------
    function integer s18; input [17:0] v; s18 = $signed(v); endfunction
    function integer s8;  input [7:0]  v; s8  = $signed(v); endfunction
    function integer s32; input [31:0] v; s32 = $signed(v); endfunction

    // ---------------- logging ----------------
    integer fx, fy, fe;
    integer n_ev, n_tl, n_res, n_err;
    reg [15:0] cur_id;
    reg        cur_host;
    reg [1:0]  cur_band;
    integer j;

    always @(posedge clk) if (rst_n) begin
        if (x_valid)
            $fdisplay(fx, "%0d %0d %0d %0d %0d", $signed(x_ts),
                      s18(x_data[71:54]), s18(x_data[53:36]), s18(x_data[35:18]), s18(x_data[17:0]));
        if (y_valid)
            $fdisplay(fy, "%0d %0d %0d %0d %0d %0d", $signed(y_ts), y_idx,
                      s18(y_data[71:54]), s18(y_data[53:36]), s18(y_data[35:18]), s18(y_data[17:0]));
        if (ev_valid) begin
            n_ev = n_ev + 1;
            $fdisplay(fe, "V %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d",
                      ev_id, $signed(ev_ts), s32(ev_d_idx), s32(ev_d_lf), s32(ev_d_swon),
                      s32(ev_d_mbpk), s32(ev_d_mbon), ev_kind, ev_cls, ev_nrec, ev_stop,
                      s18(ev_snr_h), s18(ev_snr_l), s18(ev_crest), ev_rise, s18(ev_hfx), s18(ev_prom));
        end
        if (tl_valid) begin
            n_tl = n_tl + 1;
            $fdisplay(fe, "T %0d %0d %0d", $signed(tl_ts), s32(tl_d_tail), tl_cap);
        end
        if (job_valid) begin
            cur_id = job_id; cur_host = job_host; cur_band = job_band;
            $fdisplay(fe, "J %0d %0d %0d %0d %0d", job_id, job_host, job_band, job_type, job_start);
        end
        if (late_valid)
            $fdisplay(fe, "X %0d %0d %0d %0d", late_id, late_host, late_band, late_type);
        if (lw_we) begin
            $fwrite(fe, "L %0d %0d %0d %0d", cur_id, cur_host, cur_band, lw_idx);
            for (j = 0; j < 6; j = j + 1) $fwrite(fe, " %0d", s18(lw_data[18*j +: 18]));
            $fwrite(fe, "\n");
        end
        if (res_valid) begin
            n_res = n_res + 1;
            if (res_err) n_err = n_err + 1;
            $fwrite(fe, "R %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d", res_id, res_host, res_band,
                    res_type, res_err, res_exp_z[4:0], res_exp_z[9:5],
                    res_exp_r[4:0], res_exp_r[9:5], res_exp_r[14:10]);
            for (j = 0; j < 6; j = j + 1) $fwrite(fe, " %0d", s8(res_lag[8*j +: 8]));
            for (j = 0; j < 6; j = j + 1) $fwrite(fe, " %0d", s18(res_pk[18*j +: 18]));
            for (j = 0; j < 6; j = j + 1) $fwrite(fe, " %0d", res_side[18*j +: 18]);
            for (j = 0; j < 6; j = j + 1) $fwrite(fe, " %0d", res_sh[6*j +: 6]);
            $fwrite(fe, "\n");
        end
    end

    // ---------------- main ----------------
    reg [8*256:1] stim_file, cfg_file, hj_file, out_pfx, fname;
    integer cf, r, k, v, idle;
    integer cfgv [0:30];
    reg [63:0] cycles;

    always @(posedge clk) cycles <= cycles + 64'd1;

    // processor job requests: one at a time, held until hj_ack
    always @(posedge clk) if (hj_req && hj_ack) hj_req <= 1'b0;

    initial begin
        cycles = 0;
        n_ev = 0; n_tl = 0; n_res = 0; n_err = 0; cur_id = 0; cur_host = 0; cur_band = 0;
        if (!$value$plusargs("stim=%s", stim_file)) stim_file = "core_stim.hex";
        if (!$value$plusargs("nframes=%d", nframes)) nframes = 0;
        if (!$value$plusargs("cfg=%s", cfg_file))   cfg_file  = "core_cfg.txt";
        if (!$value$plusargs("out=%s", out_pfx))    out_pfx   = "core_out";
        nhj = 0;
        if ($value$plusargs("hj=%s", hj_file)) begin
            cf = $fopen(hj_file, "r");
            if (cf != 0) begin
                while (!$feof(cf) && nhj < MAXH) begin
                    r = $fscanf(cf, "%d %d %d %d %d %d %d %d\n", hf, h0, h1, h2, h3, h4, h5, h6);
                    if (r == 8) begin      // scalars first: some simulators cannot $fscanf into 2-D arrays
                        hj_fr[nhj] = hf; hj_v[nhj][0] = h0; hj_v[nhj][1] = h1; hj_v[nhj][2] = h2;
                        hj_v[nhj][3] = h3; hj_v[nhj][4] = h4; hj_v[nhj][5] = h5; hj_v[nhj][6] = h6;
                        nhj = nhj + 1;
                    end
                end
                $fclose(cf);
            end
        end

        $readmemh(stim_file, stim, 0, nframes - 1);
        cf = $fopen(cfg_file, "r");
        if (cf == 0) begin $display("FATAL: cannot open cfg %0s", cfg_file); $finish; end
        for (k = 0; k < 31; k = k + 1) r = $fscanf(cf, "%d", cfgv[k]);
        $fclose(cf);
        for (k = 0; k < 4; k = k + 1) begin
            v = cfgv[k];     fe_gain  [16*k +: 16] = v[15:0];
            v = cfgv[4+k];   fe_offset[16*k +: 16] = v[15:0];
            v = cfgv[8+k];   fe_dtrim [9*k  +: 9]  = v[8:0];
        end
        fe_dcblk_en = cfgv[12]; mode = cfgv[13]; job_en = cfgv[14]; mb_bands = cfgv[15];
        sw_pre = cfgv[16]; sw_len = cfgv[17]; sw_maxlag = cfgv[18]; sw_tstep = cfgv[19];
        mb_pre = cfgv[20]; mb_len = cfgv[21]; mb_maxlag = cfgv[22]; mb_tstep = cfgv[23];
        lwext = cfgv[24];
        sw_band_lo = cfgv[25]; sw_band_hi = cfgv[26]; sw_floor = cfgv[27];
        mb_band_lo = cfgv[28]; mb_band_hi = cfgv[29]; mb_floor = cfgv[30];

        $sformat(fname, "%0s_x.txt",  out_pfx); fx = $fopen(fname, "w");
        $sformat(fname, "%0s_y.txt",  out_pfx); fy = $fopen(fname, "w");
        $sformat(fname, "%0s_ev.txt", out_pfx); fe = $fopen(fname, "w");

        $display(" gsl_core: %0d frames, FRAME_DIV %0d, %0d processor jobs", nframes, FRAME_DIV, nhj);

        repeat (5) @(negedge clk);
        rst_n = 1'b1;
        repeat (5) @(negedge clk);

        // feed the replay FIFO; start the cadence once it is primed
        wp = 0; hk = 0;
        while (wp < nframes || rp_level != 0) begin
            @(negedge clk);
            rp_wr_en = 1'b0;
            if (wp < nframes && rp_level < 11'd1000) begin
                rp_wr_en   = 1'b1;
                rp_wr_data = stim[wp];
                wp = wp + 1;
            end
            if (!run && (rp_level >= 11'd256 || wp == nframes)) run = 1'b1;
            if (hk < nhj && !hj_req && (wp - rp_level) >= hj_fr[hk]) begin
                hj_type = hj_v[hk][0]; hj_band = hj_v[hk][1]; hj_tag = hj_v[hk][2];
                hj_start = hj_v[hk][3]; hj_len = hj_v[hk][4]; hj_maxlag = hj_v[hk][5];
                hj_tstep = hj_v[hk][6];
                hj_req = 1'b1;
                hk = hk + 1;
            end
        end
        @(negedge clk);
        rp_wr_en = 1'b0;
        run = 1'b0;

        // drain: let the scheduler / engine finish (s1fe may hold candidates
        // whose 48 ms of data never arrive; they are not waited for)
        idle = 0;
        while (idle < 20000) begin
            @(negedge clk);
            idle = (dut.sch_busy || dut.eng_busy || hj_req) ? 0 : idle + 1;
        end

        $fdisplay(fe, "E %0d %0d %0d %0d %0d %0d %0d %0d %0d", rp_underflow, late_cnt, ovf_cnt,
                  s1_cf_ovf, s1_tl_drop, s1_trig_lost, s1_late, nframes, cycles);
        $fclose(fx); $fclose(fy); $fclose(fe);
        $display("  events %0d, tails %0d, results %0d (res_err %0d), late %0d, overflow %0d, underflow %0d, s1 late %0d",
                 n_ev, n_tl, n_res, n_err, late_cnt, ovf_cnt, rp_underflow, s1_late);
        $display("  simulated %0d cycles", cycles);
        $finish;
    end
endmodule
