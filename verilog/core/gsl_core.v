`timescale 1ns/1ps

// ============================================================
//  gsl_core.v  -- detection + correlation core
//
//   replay_src -> timebase -> fe_cond -+-> sw_ring (cap_ring, 2^SW_RAW) ------+
//                                      +-> hb_dec2 -> s1fe (50 kHz) ------+   |
//                                      +-> mb_decim -> mb_ring (4096) ----|---+
//                                                    evt_sched <----------+   |
//                                                        +-> gcc_engine <-----+
//
//  s1fe is the Python Stage-1 classifier (gs_det_events.py, method = classify);
//  gcc_engine computes the Stage-2 TDOAs (gs_det_tdoa.py, method = xcorr by
//  default, gcc_phat selectable). Shot assembly (SW / MB pairing, bursts,
//  band choice, MB retries) runs on the processor.
//
//  s1fe runs at 50 kHz (s1fe_cfg.vh = s1fe_cfg_50k.vh): hb_dec2 halves the
//  100 kHz x stream (|x| < 2^15, s18) into the s24 input format (x << 8 at DC).
//  s1fe needs half the ring memory at 50 kHz; the correlation engine still
//  uses the 100 kHz SW ring and the 20 kHz MB ring.
//  Time base: an s1fe index i is z sample i, centred on x sample 2i, x samples
//  counted from the first one after reset. The core converts every s1fe time
//  to the x_ts (100 kHz) domain: ts = x_ts(first x) + 2 i; differences and the
//  rise time are doubled too, so all outputs keep 100 kHz units.
//
//  Outputs: event and tail records (with event ids), dispatched / late jobs,
//  engine results + lag windows, x / y streams for verification.
//  Configuration is on ports; gsl_mm drives them from its CSR.
// ============================================================
module gsl_core #(
    parameter FRAME_DIV  = 1000,
    parameter SW_RAW     = 13,
    parameter FD_INIT    = "fe_fdelay.hex",
    parameter DEC_INIT   = "decim63.hex",
    parameter TW_INIT_RE = "tw2048_re.hex",
    parameter TW_INIT_IM = "tw2048_im.hex",
    parameter RSQRT_INIT = "rsqrt1024.hex",
    parameter XCW_INIT   = "xcw_100k.hex",
    parameter TAPER_INIT = "taper256.hex"
)(
    input  wire          clk,
    input  wire          rst_n,

    // ---- source ----
    input  wire          run,
    input  wire          src_sel,
    input  wire          rp_wr_en,
    input  wire [63:0]   rp_wr_data,
    output wire [10:0]   rp_level,
    output wire          rp_underflow,
    input  wire          adc_valid,
    input  wire [63:0]   adc_data,

    // ---- configuration ----
    input  wire [63:0]   cfg_fe_gain,
    input  wire [63:0]   cfg_fe_offset,
    input  wire [35:0]   cfg_fe_dtrim,
    input  wire          cfg_fe_dcblk_en,
    input  wire          cfg_mode,           // 0 PHAT, 1 XCORR
    input  wire [1:0]    cfg_job_en,         // bit 0 SW jobs, bit 1 MB jobs
    input  wire [1:0]    cfg_mb_bands,       // bit 0 band A, bit 1 band B
    input  wire [11:0]   cfg_sw_pre,
    input  wire [11:0]   cfg_sw_len,
    input  wire [6:0]    cfg_sw_maxlag,
    input  wire [23:0]   cfg_sw_tstep,
    input  wire [11:0]   cfg_mb_pre,
    input  wire [11:0]   cfg_mb_len,
    input  wire [6:0]    cfg_mb_maxlag,
    input  wire [23:0]   cfg_mb_tstep,
    input  wire [4:0]    cfg_lwext,
    input  wire [10:0]   cfg_sw_band_lo,
    input  wire [10:0]   cfg_sw_band_hi,
    input  wire [6:0]    cfg_sw_floor,
    input  wire [10:0]   cfg_mb_band_lo,
    input  wire [10:0]   cfg_mb_band_hi,
    input  wire [6:0]    cfg_mb_floor,

    // ---- processor jobs ----
    input  wire          hj_req,
    output wire          hj_ack,
    input  wire          hj_type,
    input  wire [1:0]    hj_band,
    input  wire [15:0]   hj_tag,
    input  wire [31:0]   hj_start,
    input  wire [11:0]   hj_len,
    input  wire [6:0]    hj_maxlag,
    input  wire [23:0]   hj_tstep,

    // ---- streams (verification / debug) ----
    output wire          x_valid,
    output wire [71:0]   x_data,
    output wire [63:0]   x_ts,
    output wire          y_valid,
    output wire [71:0]   y_data,
    output wire [63:0]   y_ts,
    output wire [31:0]   y_idx,

    // ---- event records (s1fe) ----
    output wire          ev_valid,
    output wire [15:0]   ev_id,
    output wire [63:0]   ev_ts,              // SW-band peak (idx_hf), x_ts domain
    output wire [31:0]   ev_d_idx,           // candidate index - idx_hf
    output wire [31:0]   ev_d_lf,            // MB-band peak - idx_hf
    output wire [31:0]   ev_d_swon,          // SW onset - idx_hf
    output wire [31:0]   ev_d_mbpk,          // MB peak - idx_hf
    output wire [31:0]   ev_d_mbon,          // MB onset - idx_hf
    output wire          ev_kind,
    output wire [1:0]    ev_cls,
    output wire [1:0]    ev_nrec,
    output wire          ev_stop,
    output wire [17:0]   ev_snr_h,
    output wire [17:0]   ev_snr_l,
    output wire [17:0]   ev_crest,
    output wire [15:0]   ev_rise,
    output wire [17:0]   ev_hfx,
    output wire [17:0]   ev_prom,
    output wire          tl_valid,
    output wire [63:0]   tl_ts,              // idx_hf of the SW
    output wire [31:0]   tl_d_tail,          // tail end - idx_hf
    output wire [1:0]    tl_cap,

    // ---- scheduling ----
    output wire          job_valid,
    output wire          job_type,
    output wire [1:0]    job_band,
    output wire          job_host,
    output wire [15:0]   job_id,
    output wire [12:0]   job_start,
    output wire          late_valid,
    output wire [15:0]   late_id,
    output wire          late_type,
    output wire [1:0]    late_band,
    output wire          late_host,
    output wire [15:0]   late_cnt,
    output wire [15:0]   ovf_cnt,

    // ---- engine results ----
    output wire          res_valid,
    output wire          res_type,
    output wire [1:0]    res_band,
    output wire          res_host,
    output wire [15:0]   res_id,
    output wire [47:0]   res_lag,
    output wire [107:0]  res_pk,
    output wire [107:0]  res_side,
    output wire [9:0]    res_exp_z,
    output wire [14:0]   res_exp_r,
    output wire [35:0]   res_sh,
    output wire [6:0]    res_maxlag,
    output wire [4:0]    res_lwext,
    output wire          res_err,
    output wire          lw_we,
    output wire [8:0]    lw_idx,
    output wire [107:0]  lw_data,

    // ---- status ----
    output wire          busy,               // s1fe, scheduler or engine still working
    output wire [7:0]    s1_cf_ovf,          // s1fe candidates dropped (FIFO full)
    output wire [7:0]    s1_tl_drop,         // s1fe tail trackers full
    output wire          s1_trig_lost,
    output wire [7:0]    s1_late             // s1fe late candidates (must stay 0)
);
    // ---------------- source + timebase ----------------
    wire        src_valid;
    wire [63:0] src_data, src_ts, ts64;
    wire        rp_full, frame_tick;

    replay_src #(.FRAME_DIV(FRAME_DIV), .FIFO_AW(10)) u_src (
        .clk(clk), .rst_n(rst_n), .run(run), .src_sel(src_sel),
        .rp_wr_en(rp_wr_en), .rp_wr_data(rp_wr_data), .rp_level(rp_level), .rp_full(rp_full),
        .adc_valid(adc_valid), .adc_data(adc_data),
        .frame_tick(frame_tick), .src_valid(src_valid), .src_data(src_data),
        .rp_underflow(rp_underflow)
    );

    timebase u_tb (.clk(clk), .rst_n(rst_n), .src_valid(src_valid), .ts_clear(1'b0),
                   .src_ts(src_ts), .ts64(ts64));

    // ---------------- conditioning ----------------
    fe_cond #(.FD_INIT(FD_INIT)) u_fe (
        .clk(clk), .rst_n(rst_n),
        .src_valid(src_valid), .src_data(src_data), .src_ts(src_ts),
        .cfg_gain(cfg_fe_gain), .cfg_offset(cfg_fe_offset), .cfg_dtrim(cfg_fe_dtrim),
        .cfg_dcblk_en(cfg_fe_dcblk_en),
        .x_valid(x_valid), .x_data(x_data), .x_ts(x_ts)
    );

    // ---------------- rings ----------------
    wire [SW_RAW-1:0] sw_raddr;
    wire [11:0]       mb_raddr;
    wire [71:0]       sw_rdata, mb_rdata;

    cap_ring #(.AW(SW_RAW)) u_sw_ring (.clk(clk), .we(x_valid), .waddr(x_ts[SW_RAW-1:0]),
                                       .wdata(x_data), .raddr(sw_raddr), .rdata(sw_rdata));

    mb_decim #(.TAP_INIT(DEC_INIT)) u_dec (
        .clk(clk), .rst_n(rst_n),
        .x_valid(x_valid), .x_data(x_data), .x_ts(x_ts),
        .y_valid(y_valid), .y_data(y_data), .y_ts(y_ts), .y_idx(y_idx)
    );

    cap_ring #(.AW(12)) u_mb_ring (.clk(clk), .we(y_valid), .waddr(y_idx[11:0]), .wdata(y_data),
                                   .raddr(mb_raddr), .rdata(mb_rdata));

    // ---------------- s1fe ----------------
    reg  [63:0] ts_base;
    reg         base_set;
    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            ts_base <= 64'd0; base_set <= 1'b0;
        end else if (x_valid && !base_set) begin
            ts_base <= x_ts; base_set <= 1'b1;
        end

    wire        z_valid;
    wire [95:0] z_data;
    hb_dec2 u_hb (.clk(clk), .rst_n(rst_n), .x_valid(x_valid), .x_data(x_data),
                  .z_valid(z_valid), .z_data(z_data));

    wire [39:0] h_idx, h_hf, h_lf, h_swon, h_mbpk, h_mbon, h_tidx, h_ttail;   // 50 kHz indices
    wire [15:0] h_rise;
    wire        s1_sbusy, s1_fbusy;

    s1fe_top #(.IW(40)) u_s1 (
        .clk(clk), .rst_n(rst_n), .x_valid(z_valid), .x_data(z_data),
        .ev_valid(ev_valid), .ev_idx(h_idx), .ev_kind(ev_kind), .ev_idx_hf(h_hf), .ev_idx_lf(h_lf),
        .ev_snr_h(ev_snr_h), .ev_snr_l(ev_snr_l), .ev_crest(ev_crest), .ev_rise(h_rise),
        .ev_hfx(ev_hfx), .ev_prom(ev_prom), .ev_cls(ev_cls), .ev_sw_on(h_swon),
        .ev_mb_pk(h_mbpk), .ev_mb_on(h_mbon), .ev_nrec(ev_nrec), .ev_stop(ev_stop),
        .tl_valid(tl_valid), .tl_idx(h_tidx), .tl_tail(h_ttail), .tl_cap(tl_cap),
        .cf_ovf_cnt(s1_cf_ovf), .tl_drop_cnt(s1_tl_drop), .cand_trig_lost(s1_trig_lost),
        .stream_busy(s1_sbusy), .feat_busy(s1_fbusy), .late_cnt(s1_late)
    );

    // 50 kHz s1fe index i -> x sample 2i (the records are held while ev_valid / tl_valid is high)
    wire [39:0] e_idx  = {h_idx[38:0],  1'b0};
    wire [39:0] e_hf   = {h_hf[38:0],   1'b0};
    wire [39:0] e_lf   = {h_lf[38:0],   1'b0};
    wire [39:0] e_swon = {h_swon[38:0], 1'b0};
    wire [39:0] e_mbpk = {h_mbpk[38:0], 1'b0};
    wire [39:0] e_mbon = {h_mbon[38:0], 1'b0};
    wire [39:0] t_idx  = {h_tidx[38:0], 1'b0};
    wire [39:0] t_tail = {h_ttail[38:0], 1'b0};
    assign ev_rise   = {h_rise[14:0], 1'b0};

    assign ev_ts     = ts_base + {24'd0, e_hf};
    assign ev_d_idx  = e_idx[31:0]  - e_hf[31:0];
    assign ev_d_lf   = e_lf[31:0]   - e_hf[31:0];
    assign ev_d_swon = e_swon[31:0] - e_hf[31:0];
    assign ev_d_mbpk = e_mbpk[31:0] - e_hf[31:0];
    assign ev_d_mbon = e_mbon[31:0] - e_hf[31:0];
    assign tl_ts     = ts_base + {24'd0, t_idx};
    assign tl_d_tail = t_tail[31:0] - t_idx[31:0];

    // ---------------- scheduler ----------------
    wire        job_ready, eng_busy, sch_busy;
    wire [11:0] job_len;
    wire [6:0]  job_maxlag;
    wire [4:0]  job_lwext;
    wire [23:0] job_tstep;
    wire [31:0] sw_on32 = ts_base[31:0] + e_swon[31:0];
    wire [31:0] mb_on32 = ts_base[31:0] + e_mbon[31:0];

    evt_sched #(.SW_RAW(SW_RAW)) u_sch (
        .clk(clk), .rst_n(rst_n),
        .x_valid(x_valid), .x_ts(x_ts[31:0]), .y_valid(y_valid), .y_ts(y_ts[31:0]), .y_idx(y_idx),
        .ev_valid(ev_valid), .ev_cls(ev_cls), .ev_sw_on(sw_on32), .ev_mb_on(mb_on32), .ev_id(ev_id),
        .hj_req(hj_req), .hj_ack(hj_ack), .hj_type(hj_type), .hj_band(hj_band), .hj_tag(hj_tag),
        .hj_start(hj_start), .hj_len(hj_len), .hj_maxlag(hj_maxlag), .hj_tstep(hj_tstep),
        .cfg_job_en(cfg_job_en), .cfg_mb_bands(cfg_mb_bands),
        .cfg_sw_pre(cfg_sw_pre), .cfg_sw_len(cfg_sw_len), .cfg_sw_maxlag(cfg_sw_maxlag),
        .cfg_sw_tstep(cfg_sw_tstep),
        .cfg_mb_pre(cfg_mb_pre), .cfg_mb_len(cfg_mb_len), .cfg_mb_maxlag(cfg_mb_maxlag),
        .cfg_mb_tstep(cfg_mb_tstep), .cfg_lwext(cfg_lwext),
        .job_valid(job_valid), .job_ready(job_ready), .job_type(job_type), .job_band(job_band),
        .job_host(job_host), .job_id(job_id), .job_start(job_start), .job_len(job_len),
        .job_maxlag(job_maxlag), .job_lwext(job_lwext), .job_tstep(job_tstep),
        .late_valid(late_valid), .late_id(late_id), .late_type(late_type), .late_band(late_band),
        .late_host(late_host), .late_cnt(late_cnt), .ovf_cnt(ovf_cnt),
        .busy(sch_busy)
    );

    // ---------------- engine ----------------
    wire [35:0] dbg_rdata;
    gcc_engine #(.TW_INIT_RE(TW_INIT_RE), .TW_INIT_IM(TW_INIT_IM), .RSQRT_INIT(RSQRT_INIT),
                 .XCW_INIT(XCW_INIT), .TAPER_INIT(TAPER_INIT), .SW_RAW(SW_RAW)) u_eng (
        .clk(clk), .rst_n(rst_n),
        .job_valid(job_valid), .job_ready(job_ready), .job_type(job_type), .job_band(job_band),
        .job_host(job_host), .job_id(job_id), .job_start(job_start), .job_len(job_len),
        .job_maxlag(job_maxlag), .job_lwext(job_lwext), .job_tstep(job_tstep),
        .cfg_mode(cfg_mode),
        .cfg_sw_band_lo(cfg_sw_band_lo), .cfg_sw_band_hi(cfg_sw_band_hi), .cfg_sw_floor(cfg_sw_floor),
        .cfg_mb_band_lo(cfg_mb_band_lo), .cfg_mb_band_hi(cfg_mb_band_hi), .cfg_mb_floor(cfg_mb_floor),
        .sw_ring_raddr(sw_raddr), .sw_ring_rdata(sw_rdata),
        .mb_ring_raddr(mb_raddr), .mb_ring_rdata(mb_rdata),
        .res_valid(res_valid), .res_type(res_type), .res_band(res_band), .res_host(res_host),
        .res_id(res_id), .res_lag(res_lag), .res_pk(res_pk), .res_side(res_side),
        .res_exp_z(res_exp_z), .res_exp_r(res_exp_r), .res_sh(res_sh), .res_maxlag(res_maxlag), .res_lwext(res_lwext), .res_err(res_err),
        .lw_we(lw_we), .lw_idx(lw_idx), .lw_data(lw_data),
        .dbg_re(1'b0), .dbg_sel(3'd0), .dbg_raddr(11'd0), .dbg_rdata(dbg_rdata),
        .busy(eng_busy)
    );

    assign busy = s1_sbusy || s1_fbusy || sch_busy || eng_busy;
endmodule
