`timescale 1ns/1ps
// ============================================================
// gsl_mm — gsl_core with its processor interface (v2, s1fe + xcorr)
//
//  Avalon-MM slave (32-bit, word address, 64 KB window, fixed read
//  latency 2, no waitrequest), Avalon-MM read master for replay (32-bit,
//  pipelined), level interrupt. Register map and message format:
//  c1_interface.md.
//
//    0x0000 - 0x00FF  control, status, counters, processor jobs
//    0x0100 - 0x017B  configuration (31 values, core_cfg.txt order)
//    0x8000 - 0xFFFF  mailbox ring (8192 words, read-only)
// ============================================================
module gsl_mm #(
    parameter FRAME_DIV  = 1000,
    parameter SW_RAW     = 13,
    parameter FD_INIT    = "fe_fdelay.hex",
    parameter DEC_INIT   = "decim63.hex",
    parameter TW_INIT_RE = "tw2048_re.hex",
    parameter TW_INIT_IM = "tw2048_im.hex",
    parameter RSQRT_INIT = "rsqrt1024.hex",
    parameter XCW_INIT   = "xcw_100k.hex",
    parameter TAPER_INIT = "taper256.hex",
    parameter [31:0] VERSION = 32'h2026_1116
)(
    input  wire          clk,
    input  wire          rst_n,

    // Avalon-MM slave (processor)
    input  wire [13:0]   avs_address,          // word address
    input  wire          avs_read,
    input  wire          avs_write,
    input  wire [31:0]   avs_writedata,
    output reg  [31:0]   avs_readdata,
    output reg           avs_readdatavalid,

    // Avalon-MM read master (replay from SDRAM)
    output wire [31:0]   avm_address,
    output wire          avm_read,
    input  wire          avm_waitrequest,
    input  wire [31:0]   avm_readdata,
    input  wire          avm_readdatavalid,

    output wire          irq,

    // live ADC frames (Milestone D)
    input  wire          adc_valid,
    input  wire [63:0]   adc_data
);
    localparam integer NCFG = 31;

    // ---------------- control registers ----------------
    reg        c_run, c_src, c_irq_en, c_loop;
    reg [3:0]  srst_cnt;                       // soft reset in progress
    wire       clr = (srst_cnt != 4'd0);
    reg        core_rst_n;
    reg [31:0] rp_base, rp_nframes;
    reg [12:0] mb_rd;                          // processor's mailbox read pointer
    // processor job
    reg        hj_req, hj_type;
    reg [1:0]  hj_band;
    reg [15:0] hj_tag;
    reg [31:0] hj_start;
    reg [11:0] hj_len;
    reg [6:0]  hj_maxlag;
    reg [23:0] hj_tstep;
    wire       hj_ack;

    // ---------------- configuration (31 values) ----------------
    reg [31:0] cfg [0:NCFG-1];

    function integer cw;                       // field width
        input integer k;
        begin
            case (k)
                0, 1, 2, 3, 4, 5, 6, 7: cw = 16;
                8, 9, 10, 11:           cw = 9;
                12, 13:                 cw = 1;
                14, 15:                 cw = 2;
                16, 17, 20, 21:         cw = 12;
                18, 22:                 cw = 7;
                19, 23:                 cw = 24;
                24:                     cw = 5;
                25, 26, 28, 29:         cw = 11;
                default:                cw = 7;          // 27, 30 floors
            endcase
        end
    endfunction

    function csigned;                          // fe_offset, fe_dtrim
        input integer k;
        csigned = (k >= 4 && k < 12);
    endfunction

    function [31:0] cdef;                      // det_config [tdoa] at 100 kHz, PILAR-V
        input integer k;
        begin
            case (k)
                0, 1, 2, 3: cdef = 16384;
                12: cdef = 1;      13: cdef = 1;      14: cdef = 3;      15: cdef = 3;
                16: cdef = 150;    17: cdef = 450;    18: cdef = 114;    19: cdef = 373657;
                20: cdef = 100;    21: cdef = 700;    22: cdef = 23;     23: cdef = 240017;
                24: cdef = 16;     26: cdef = 1024;   29: cdef = 1024;
                default: cdef = 0;
            endcase
        end
    endfunction

    function [31:0] cmask;
        input integer k;
        integer w;
        begin
            w = cw(k);
            cmask = (w >= 32) ? 32'hFFFF_FFFF : ((32'd1 << w) - 32'd1);
        end
    endfunction

    function [31:0] cread;                     // sign-extend signed fields
        input integer k;
        input [31:0] v;
        integer w;
        begin
            w = cw(k);
            if (csigned(k) && v[w-1]) cread = v | ~cmask(k);
            else                      cread = v;
        end
    endfunction

    // ---------------- core ----------------
    wire        rp_wr_en;
    wire [63:0] rp_wr_data;
    wire [10:0] rp_level;
    wire        rp_underflow;
    wire        x_valid, y_valid;
    wire [71:0] x_data, y_data;
    wire [63:0] x_ts, y_ts, ev_ts, tl_ts;
    wire [31:0] y_idx;
    wire        ev_valid, ev_kind, ev_stop, tl_valid;
    wire [15:0] ev_id;
    wire [31:0] ev_d_idx, ev_d_lf, ev_d_swon, ev_d_mbpk, ev_d_mbon, tl_d_tail;
    wire [1:0]  ev_cls, ev_nrec, tl_cap;
    wire [17:0] ev_snr_h, ev_snr_l, ev_crest, ev_hfx, ev_prom;
    wire [15:0] ev_rise;
    wire        job_valid, job_type, job_host, late_valid, late_type, late_host;
    wire [1:0]  job_band, late_band, res_band;
    wire [15:0] job_id, late_id, res_id, late_cnt, ovf_cnt;
    wire [12:0] job_start;
    wire        res_valid, res_type, res_host, res_err, lw_we, core_busy;
    wire [47:0] res_lag;
    wire [107:0] res_pk, res_side, lw_data;
    wire [9:0]  res_exp_z;
    wire [14:0] res_exp_r;
    wire [35:0] res_sh;
    wire [6:0]  res_maxlag;
    wire [4:0]  res_lwext;
    wire [8:0]  lw_idx;
    wire [7:0]  s1_cf_ovf, s1_tl_drop, s1_late;
    wire        s1_trig_lost;

    wire dma_done, dma_primed;
    wire replay_done = c_src && dma_done && (rp_level == 11'd0);
    wire core_run    = c_run && (c_src ? (dma_primed && !replay_done) : 1'b1);

    gsl_core #(
        .FRAME_DIV(FRAME_DIV), .SW_RAW(SW_RAW), .FD_INIT(FD_INIT), .DEC_INIT(DEC_INIT),
        .TW_INIT_RE(TW_INIT_RE), .TW_INIT_IM(TW_INIT_IM), .RSQRT_INIT(RSQRT_INIT),
        .XCW_INIT(XCW_INIT), .TAPER_INIT(TAPER_INIT)
    ) u_core (
        .clk(clk), .rst_n(core_rst_n), .run(core_run), .src_sel(c_src),
        .rp_wr_en(rp_wr_en), .rp_wr_data(rp_wr_data), .rp_level(rp_level), .rp_underflow(rp_underflow),
        .adc_valid(adc_valid), .adc_data(adc_data),
        .cfg_fe_gain({cfg[3][15:0], cfg[2][15:0], cfg[1][15:0], cfg[0][15:0]}),
        .cfg_fe_offset({cfg[7][15:0], cfg[6][15:0], cfg[5][15:0], cfg[4][15:0]}),
        .cfg_fe_dtrim({cfg[11][8:0], cfg[10][8:0], cfg[9][8:0], cfg[8][8:0]}),
        .cfg_fe_dcblk_en(cfg[12][0]), .cfg_mode(cfg[13][0]), .cfg_job_en(cfg[14][1:0]),
        .cfg_mb_bands(cfg[15][1:0]),
        .cfg_sw_pre(cfg[16][11:0]), .cfg_sw_len(cfg[17][11:0]), .cfg_sw_maxlag(cfg[18][6:0]),
        .cfg_sw_tstep(cfg[19][23:0]),
        .cfg_mb_pre(cfg[20][11:0]), .cfg_mb_len(cfg[21][11:0]), .cfg_mb_maxlag(cfg[22][6:0]),
        .cfg_mb_tstep(cfg[23][23:0]), .cfg_lwext(cfg[24][4:0]),
        .cfg_sw_band_lo(cfg[25][10:0]), .cfg_sw_band_hi(cfg[26][10:0]), .cfg_sw_floor(cfg[27][6:0]),
        .cfg_mb_band_lo(cfg[28][10:0]), .cfg_mb_band_hi(cfg[29][10:0]), .cfg_mb_floor(cfg[30][6:0]),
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
        .res_exp_z(res_exp_z), .res_exp_r(res_exp_r), .res_sh(res_sh), .res_maxlag(res_maxlag),
        .res_lwext(res_lwext), .res_err(res_err),
        .lw_we(lw_we), .lw_idx(lw_idx), .lw_data(lw_data),
        .busy(core_busy), .s1_cf_ovf(s1_cf_ovf), .s1_tl_drop(s1_tl_drop),
        .s1_trig_lost(s1_trig_lost), .s1_late(s1_late)
    );

    // ---------------- replay DMA ----------------
    wire [31:0] rp_pos, rp_loops;
    gsl_replay_dma u_dma (
        .clk(clk), .rst_n(rst_n), .clr(clr),
        .enable(c_run && c_src), .loop(c_loop), .base(rp_base), .nframes(rp_nframes),
        .avm_address(avm_address), .avm_read(avm_read), .avm_waitrequest(avm_waitrequest),
        .avm_readdata(avm_readdata), .avm_readdatavalid(avm_readdatavalid),
        .fifo_level(rp_level), .fifo_we(rp_wr_en), .fifo_wdata(rp_wr_data),
        .pos(rp_pos), .loops(rp_loops), .done(dma_done), .primed(dma_primed)
    );

    // ---------------- mailbox ----------------
    function [31:0] sx18;
        input [17:0] v;
        sx18 = {{14{v[17]}}, v};
    endfunction

    wire [479:0] ev_w = {32'd0,                                   // 15 reserved
                         {16'd0, ev_rise},                        // 14
                         sx18(ev_prom), sx18(ev_hfx),             // 13, 12
                         sx18(ev_crest), sx18(ev_snr_l), sx18(ev_snr_h),   // 11, 10, 9
                         ev_d_mbon, ev_d_mbpk, ev_d_swon, ev_d_lf, ev_d_idx,  // 8 .. 4
                         {19'd0, ev_stop, 2'd0, ev_nrec, 3'd0, ev_kind, 2'd0, ev_cls},  // 3
                         ev_ts[63:32], ev_ts[31:0]};               // 2, 1
    wire [127:0] tl_w = {{30'd0, tl_cap}, tl_d_tail, tl_ts[63:32], tl_ts[31:0]};
    wire [31:0]  job_w  = {job_type, job_host, job_band, 15'd0, job_start};
    wire [31:0]  late_w = {late_type, late_host, late_band, 28'd0};
    wire [31:0]  res_w1 = {res_type, res_err, res_host, res_band, 6'd0, res_lwext, 9'd0, res_maxlag};

    wire [31:0] mb_rdata;
    wire [12:0] mb_wr, mb_level;
    wire [31:0] mb_drops;
    wire        mb_drop_sticky;
    gsl_mbox #(.AW(13)) u_mbox (
        .clk(clk), .rst_n(rst_n), .clr(clr),
        .ev_v(ev_valid), .ev_id(ev_id), .ev_w(ev_w),
        .tl_v(tl_valid), .tl_w(tl_w),
        .job_v(job_valid), .job_id(job_id), .job_w(job_w),
        .late_v(late_valid), .late_id(late_id), .late_w(late_w),
        .res_v(res_valid), .res_id(res_id), .res_w1(res_w1), .res_maxlag(res_maxlag),
        .res_lwext(res_lwext), .res_lag(res_lag), .res_pk(res_pk), .res_side(res_side),
        .res_exp_z(res_exp_z), .res_exp_r(res_exp_r), .res_sh(res_sh),
        .lw_we(lw_we), .lw_idx(lw_idx), .lw_data(lw_data),
        .rd_addr(avs_address[12:0]), .rd_data(mb_rdata), .rd_ptr(mb_rd),
        .wr_ptr(mb_wr), .level(mb_level), .drop_cnt(mb_drops), .drop_sticky(mb_drop_sticky)
    );

    assign irq = c_irq_en && (mb_level != 13'd0);

    // ---------------- status and counters ----------------
    reg [63:0] ts_cur;
    reg [31:0] ts_hi_l;
    reg [15:0] n_ev, n_tl;
    reg [31:0] n_res;
    reg        s_uf, s_drop, s_err;
    reg        uf_d;
    reg [31:0] drops_d;

    // ---------------- Avalon slave ----------------
    reg        rd1;
    reg [13:0] a1;
    wire [7:0] w1 = a1[7:0];

    integer k;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            c_run <= 1'b0; c_src <= 1'b1; c_irq_en <= 1'b0; c_loop <= 1'b0;
            srst_cnt <= 4'd0; core_rst_n <= 1'b0;
            rp_base <= 32'd0; rp_nframes <= 32'd0; mb_rd <= 13'd0;
            hj_req <= 1'b0; hj_type <= 1'b0; hj_band <= 2'd0; hj_tag <= 16'd0;
            hj_start <= 32'd0; hj_len <= 12'd0; hj_maxlag <= 7'd0; hj_tstep <= 24'd0;
            for (k = 0; k < NCFG; k = k + 1) cfg[k] <= cdef(k);
            ts_cur <= 64'd0; ts_hi_l <= 32'd0; n_ev <= 16'd0; n_tl <= 16'd0; n_res <= 32'd0;
            s_uf <= 1'b0; s_drop <= 1'b0; s_err <= 1'b0; uf_d <= 1'b0; drops_d <= 32'd0;
            rd1 <= 1'b0; avs_readdatavalid <= 1'b0; avs_readdata <= 32'd0;
        end else begin
            core_rst_n <= !clr;
            if (srst_cnt != 4'd0) srst_cnt <= srst_cnt - 1'b1;
            if (hj_ack || clr) hj_req <= 1'b0;

            // ---- status ----
            if (x_valid) ts_cur <= x_ts;
            uf_d    <= rp_underflow;
            drops_d <= mb_drops;
            if (clr) begin
                n_ev <= 16'd0; n_tl <= 16'd0; n_res <= 32'd0; mb_rd <= 13'd0;
                s_uf <= 1'b0; s_drop <= 1'b0; s_err <= 1'b0;
            end else begin
                if (ev_valid)  n_ev  <= n_ev + 1'b1;
                if (tl_valid)  n_tl  <= n_tl + 1'b1;
                if (res_valid) n_res <= n_res + 1'b1;
                if (rp_underflow && !uf_d)  s_uf   <= 1'b1;
                if (mb_drops != drops_d)    s_drop <= 1'b1;
                if (res_valid && res_err)   s_err  <= 1'b1;
            end

            // ---- writes ----
            if (avs_write && !avs_address[13]) begin
                if (avs_address[7:6] == 2'b01) begin           // 0x100 + 4k
                    for (k = 0; k < NCFG; k = k + 1)
                        if (avs_address[5:0] == k) cfg[k] <= avs_writedata & cmask(k);
                end else case (avs_address[7:0])
                    8'd2: begin
                        c_run <= avs_writedata[0]; c_src <= avs_writedata[1];
                        c_irq_en <= avs_writedata[3]; c_loop <= avs_writedata[4];
                        if (avs_writedata[2]) srst_cnt <= 4'd8;
                    end
                    8'd3: begin                                  // W1C
                        if (avs_writedata[0]) s_uf   <= 1'b0;
                        if (avs_writedata[3]) s_drop <= 1'b0;
                        if (avs_writedata[4]) s_err  <= 1'b0;
                    end
                    8'd13: mb_rd      <= avs_writedata[12:0];
                    8'd16: rp_base    <= {avs_writedata[31:3], 3'b000};
                    8'd17: rp_nframes <= avs_writedata;
                    8'd24: if (!hj_req) begin                    // HJ_CTRL: submit
                        hj_type <= avs_writedata[0];
                        hj_band <= avs_writedata[2:1];
                        hj_tag  <= avs_writedata[31:16];
                        hj_req  <= 1'b1;
                    end
                    8'd25: hj_start <= avs_writedata;
                    8'd26: begin hj_len <= avs_writedata[11:0]; hj_maxlag <= avs_writedata[22:16]; end
                    8'd27: hj_tstep <= avs_writedata[23:0];
                    default: ;
                endcase
            end

            // ---- reads: latency 2 ----
            rd1 <= avs_read;
            a1  <= avs_address;
            avs_readdatavalid <= rd1;
            if (rd1) begin
                if (a1[13])
                    avs_readdata <= mb_rdata;
                else if (w1[7:6] == 2'b01) begin
                    avs_readdata <= 32'd0;
                    for (k = 0; k < NCFG; k = k + 1)
                        if (w1[5:0] == k) avs_readdata <= cread(k, cfg[k]);
                end else case (w1)
                    8'd0:  avs_readdata <= 32'h4753_4C32;           // "GSL2"
                    8'd1:  avs_readdata <= VERSION;
                    8'd2:  avs_readdata <= {27'd0, c_loop, c_irq_en, clr, c_src, c_run};
                    8'd3:  avs_readdata <= {24'd0, hj_req, replay_done, core_busy, s_err, s_drop,
                                            s1_cf_ovf != 8'd0, s1_late != 8'd0, s_uf};
                    8'd4:  begin avs_readdata <= ts_cur[31:0]; ts_hi_l <= ts_cur[63:32]; end
                    8'd5:  avs_readdata <= ts_hi_l;
                    8'd6:  avs_readdata <= {16'd0, late_cnt};
                    8'd7:  avs_readdata <= {16'd0, ovf_cnt};
                    8'd8:  avs_readdata <= mb_drops;
                    8'd9:  avs_readdata <= {n_tl, n_ev};
                    8'd10: avs_readdata <= n_res;
                    8'd11: avs_readdata <= {s1_late, s1_tl_drop, s1_cf_ovf, 7'd0, s1_trig_lost};
                    8'd12: avs_readdata <= {19'd0, mb_wr};
                    8'd13: avs_readdata <= {19'd0, mb_rd};
                    8'd14: avs_readdata <= {19'd0, mb_level};
                    8'd16: avs_readdata <= rp_base;
                    8'd17: avs_readdata <= rp_nframes;
                    8'd18: avs_readdata <= rp_pos;
                    8'd19: avs_readdata <= rp_loops;
                    8'd20: avs_readdata <= {21'd0, rp_level};
                    8'd24: avs_readdata <= {hj_tag, 13'd0, hj_band, hj_type} | {15'd0, hj_req, 16'd0};
                    8'd25: avs_readdata <= hj_start;
                    8'd26: avs_readdata <= {9'd0, hj_maxlag, 4'd0, hj_len};
                    8'd27: avs_readdata <= {8'd0, hj_tstep};
                    default: avs_readdata <= 32'd0;
                endcase
            end
        end
    end
endmodule
