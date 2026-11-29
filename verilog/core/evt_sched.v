`timescale 1ns/1ps

// ============================================================
//  evt_sched.v  (v3, s1fe events + processor jobs)
//  Event scheduler: assigns event ids, turns s1fe events into correlation
//  jobs, waits until each job's window is completely in its capture ring,
//  then hands it to gcc_engine.
//
//  Spec: verilog/docs/fpga_blocks.md section 3.1
//
//  Event ids: one 16-bit counter, one id per s1fe event (every class), in
//  arrival order. The EV mailbox record and every job of that event carry it.
//
//  Jobs from events (gs_det_tdoa.py, xcorr method, shared-reference window):
//    class SW  (cfg_job_en[0]): one SW job, window start = sw_on - sw_pre
//              (100 kHz x_ts domain, sw_ring address = start mod 2^SW_RAW),
//              weight bank 0.
//    class MB? (cfg_job_en[1]): one MB job per enabled band (cfg_mb_bands bit 0
//              band A = bank 1, bit 1 band B = bank 2), window start = the 20 kHz
//              sample nearest to  mb_on - 5 * mb_pre  (mb_ring address = index
//              mod 4096). The processor keeps the band whose pair TDOAs add up
//              best (gs_det_tdoa: smallest worst closure).
//  Window length, max lag and taper step per type from the configuration.
//
//  Jobs from the processor (hj_*): type, bank, window start time (x_ts
//  domain), length, max lag, taper step and a 16-bit tag (job id). Used for
//  the MB retries of gs_det_tdoa.py (1/2 and 1/4 window when the closure is
//  > mb_closure_tol_s) or any other window. hj_req is held until hj_ack.
//
//  x_ts -> 20 kHz index: with D = y_ts(last) - t (t in the past, D < 2^17),
//      index = y_last - floor((D + 2) / 5)        (nearest sample)
//  floor(v / 5) = (v * 52429) >> 18 exactly for v < 2^18. A window start in the
//  future or more than 1.3 s old is marked bad and reported late.
//
//  Pending FIFOs (depth 4 each): SW (x domain) and MB (y domain). An entry is
//  released when the last written ring index >= start + len - 1. An MB entry
//  with two bands releases two jobs (band A first). Released jobs queue for the
//  engine (depth 4). At dispatch the ring deadline is checked: the window start
//  must not be overwritten during the load, (last - start) < ring - 16.
//  Otherwise the job is dropped and reported (late_valid / late_cnt).
//  Overflow (a pending FIFO full when an event arrives) drops the event's jobs
//  and counts ovf_cnt; processor jobs wait instead.
//  MB entries (events and processor jobs) reach the MB FIFO through a 2-stage
//  pipeline for the x_ts -> 20 kHz conversion (timing): the y state and every
//  field are captured in the arrival cycle, and the FIFO fill counts the
//  entries in flight, so the result is the same as a direct write.
// ============================================================
module evt_sched #(
    parameter SW_RAW = 13                   // sw_ring address width (8192 = 82 ms)
)(
    input  wire          clk,
    input  wire          rst_n,

    input  wire          x_valid,
    input  wire [31:0]   x_ts,
    input  wire          y_valid,
    input  wire [31:0]   y_ts,
    input  wire [31:0]   y_idx,

    // s1fe events (times in the x_ts domain)
    input  wire          ev_valid,
    input  wire [1:0]    ev_cls,             // 0 '-', 1 SW, 2 MB?
    input  wire [31:0]   ev_sw_on,
    input  wire [31:0]   ev_mb_on,
    output wire [15:0]   ev_id,              // id of the event valid this cycle

    // processor jobs
    input  wire          hj_req,
    output reg           hj_ack,
    input  wire          hj_type,
    input  wire [1:0]    hj_band,
    input  wire [15:0]   hj_tag,
    input  wire [31:0]   hj_start,           // window start, x_ts domain
    input  wire [11:0]   hj_len,
    input  wire [6:0]    hj_maxlag,
    input  wire [23:0]   hj_tstep,

    input  wire [1:0]    cfg_job_en,         // bit 0 SW jobs, bit 1 MB jobs
    input  wire [1:0]    cfg_mb_bands,       // bit 0 band A, bit 1 band B
    input  wire [11:0]   cfg_sw_pre,         // 100 kHz samples before sw_on
    input  wire [11:0]   cfg_sw_len,
    input  wire [6:0]    cfg_sw_maxlag,
    input  wire [23:0]   cfg_sw_tstep,
    input  wire [11:0]   cfg_mb_pre,         // 20 kHz samples before mb_on
    input  wire [11:0]   cfg_mb_len,
    input  wire [6:0]    cfg_mb_maxlag,
    input  wire [23:0]   cfg_mb_tstep,
    input  wire [4:0]    cfg_lwext,

    output reg           job_valid,
    input  wire          job_ready,
    output reg           job_type,
    output reg  [1:0]    job_band,
    output reg           job_host,
    output reg  [15:0]   job_id,
    output reg  [12:0]   job_start,
    output reg  [11:0]   job_len,
    output reg  [6:0]    job_maxlag,
    output reg  [4:0]    job_lwext,
    output reg  [23:0]   job_tstep,

    output reg           late_valid,
    output reg  [15:0]   late_id,
    output reg           late_type,
    output reg  [1:0]    late_band,
    output reg           late_host,
    output reg  [15:0]   late_cnt,
    output reg  [15:0]   ovf_cnt,
    output wire          busy
);
    localparam integer MARGIN  = 16;
    localparam [31:0]  SW_RING = 32'd1 << SW_RAW;
    localparam [31:0]  MB_RING = 32'd4096;

    reg [15:0] next_id;
    assign ev_id = next_id;

    reg [31:0] x_last, y_last, yts_last;
    reg        x_seen, y_seen;

    // ---- event -> jobs ----
    wire want_sw = ev_valid && ev_cls == 2'd1 && cfg_job_en[0];
    wire want_mb = ev_valid && ev_cls == 2'd2 && cfg_job_en[1] && cfg_mb_bands != 2'b00;

    // ---- pending entry: {bad, host, two, b1, b0, tstep, maxlag, len, st, id} ----
    localparam integer PW = 1 + 1 + 1 + 2 + 2 + 24 + 7 + 12 + 32 + 16;   // 98
    reg [PW-1:0] sp [0:3]; reg [2:0] sp_w, sp_r;
    reg [PW-1:0] mp [0:3]; reg [2:0] mp_w, mp_r;
    wire sp_empty = (sp_w == sp_r), sp_full = (sp_w - sp_r == 3'd4);
    wire mp_empty = (mp_w == mp_r);
    // MB conversion pipeline: c1 (arrival: start time, y state, fields), c2 (difference)
    reg          c1_v, c2_v;
    reg  [31:0]  c1_t, c1_yts, c1_y, c2_y;
    reg          c1_ys, c2_bad;
    reg  [17:0]  c2_v18;
    reg  [48:0]  c1_f, c2_f;            // {host, two, b1, b0, tstep, maxlag, len}
    reg  [15:0]  c1_id, c2_id;
    wire [3:0]   mp_fill = {1'b0, mp_w - mp_r} + {3'd0, c1_v} + {3'd0, c2_v};
    wire mp_full = (mp_fill >= 4'd4);

    function [PW-1:0] pent;
        input bad, host, two; input [1:0] b1, b0; input [23:0] ts; input [6:0] ml;
        input [11:0] ln; input [31:0] st; input [15:0] id;
        pent = {bad, host, two, b1, b0, ts, ml, ln, st, id};
    endfunction
    `define P_ID(e)  e[15:0]
    `define P_ST(e)  e[47:16]
    `define P_LEN(e) e[59:48]
    `define P_ML(e)  e[66:60]
    `define P_TS(e)  e[90:67]
    `define P_B0(e)  e[92:91]
    `define P_B1(e)  e[94:93]
    `define P_TWO(e) e[95]
    `define P_HOST(e) e[96]
    `define P_BAD(e) e[97]

    // ---- x_ts -> 20 kHz index (shared by events and processor jobs) ----
    wire        host_take = hj_req && !hj_ack && !ev_valid &&
                            (hj_type ? !mp_full : !sp_full);
    wire [31:0] cv_t   = ev_valid ? (ev_mb_on - 32'd5 * {20'd0, cfg_mb_pre}) : hj_start;
    wire [31:0] cv_d   = c1_yts - c1_t;                       // stage c1 -> c2
    wire [35:0] cv_q   = c2_v18 * 18'd52429;                  // stage c2 -> FIFO
    wire [31:0] cv_idx = c2_y - {17'd0, cv_q[32:18]};

    // ---- release ----
    wire [PW-1:0] sh = sp[sp_r[1:0]];
    wire [PW-1:0] mh = mp[mp_r[1:0]];
    wire [31:0] sp_age = x_last - `P_ST(sh);
    wire [31:0] mp_age = y_last - `P_ST(mh);
    wire sw_rel = !sp_empty && x_seen && !sp_age[31] && (sp_age >= {20'd0, `P_LEN(sh)} - 32'd1);
    wire mb_rel = !mp_empty && (`P_BAD(mh) ||
                  (y_seen && !mp_age[31] && (mp_age >= {20'd0, `P_LEN(mh)} - 32'd1)));

    // ---- job queue (depth 4): {type, entry with b0 = this job's band} ----
    reg [PW:0] jq [0:3];
    reg [2:0]  jq_w, jq_r;
    wire jq_empty = (jq_w == jq_r), jq_full = (jq_w - jq_r == 3'd4);
    // release decisions registered (timing); after a release one cycle is
    // skipped so the decision always reflects the current FIFO heads
    reg  sw_rel_q, mb_rel_q, rel_cool;
    wire do_sw = !jq_full && !rel_cool && sw_rel_q;                  // SW first
    wire do_mb = !jq_full && !rel_cool && !sw_rel_q && mb_rel_q;

    wire [PW:0]   hd    = jq[jq_r[1:0]];
    wire          hd_t  = hd[PW];
    wire [31:0]   hd_age = (hd_t ? y_last : x_last) - `P_ST(hd);
    wire          hd_ok = !`P_BAD(hd) && !hd_age[31] &&
                          (hd_age < (hd_t ? MB_RING : SW_RING) - MARGIN);
    reg           cool;
    // dispatch on a registered head / deadline check (timing). The head is
    // stale only after a dispatch (skipped by disp_cool), after the queue was
    // empty (jq_ne_q) or after x_last / y_last moved (xy_upd).
    reg  [PW:0]   hd_q;
    reg           hd_ok_q, jq_ne_q, disp_cool, xy_upd;
    wire          disp = jq_ne_q && !disp_cool && !xy_upd && job_ready && !job_valid && !cool;

    assign busy = !sp_empty || !mp_empty || !jq_empty || job_valid || cool || c1_v || c2_v;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            next_id <= 16'd0; x_last <= 32'd0; y_last <= 32'd0; yts_last <= 32'd0;
            x_seen <= 1'b0; y_seen <= 1'b0;
            sp_w <= 3'd0; sp_r <= 3'd0; mp_w <= 3'd0; mp_r <= 3'd0; jq_w <= 3'd0; jq_r <= 3'd0;
            hj_ack <= 1'b0;
            job_valid <= 1'b0; cool <= 1'b0; late_valid <= 1'b0;
            late_cnt <= 16'd0; ovf_cnt <= 16'd0;
            job_type <= 1'b0; job_band <= 2'd0; job_host <= 1'b0; job_id <= 16'd0;
            job_start <= 13'd0; job_len <= 12'd0; job_maxlag <= 7'd0; job_lwext <= 5'd0;
            job_tstep <= 24'd0;
            late_id <= 16'd0; late_type <= 1'b0; late_band <= 2'd0; late_host <= 1'b0;
            c1_v <= 1'b0; c2_v <= 1'b0;
            sw_rel_q <= 1'b0; mb_rel_q <= 1'b0; rel_cool <= 1'b0;
            jq_ne_q <= 1'b0; disp_cool <= 1'b0; xy_upd <= 1'b0; hd_ok_q <= 1'b0;
        end else begin
            sw_rel_q <= sw_rel;
            mb_rel_q <= mb_rel;
            rel_cool <= do_sw || do_mb;
            job_valid  <= 1'b0;
            late_valid <= 1'b0;
            hj_ack     <= 1'b0;
            cool       <= job_valid;

            if (x_valid) begin x_last <= x_ts; x_seen <= 1'b1; end
            if (y_valid) begin y_last <= y_idx; yts_last <= y_ts; y_seen <= 1'b1; end

            // ---- events / processor jobs in ----
            if (ev_valid) next_id <= next_id + 16'd1;
            if (want_sw) begin
                if (sp_full) ovf_cnt <= ovf_cnt + 1'b1;
                else begin
                    sp[sp_w[1:0]] <= pent(1'b0, 1'b0, 1'b0, 2'd0, 2'd0, cfg_sw_tstep, cfg_sw_maxlag,
                                          cfg_sw_len, ev_sw_on - {20'd0, cfg_sw_pre}, next_id);
                    sp_w <= sp_w + 1'b1;
                end
            end
            // MB entries: stage c1 (arrival)
            c1_v <= 1'b0;
            c1_t <= cv_t; c1_yts <= yts_last; c1_y <= y_last; c1_ys <= y_seen;
            if (want_mb) begin
                if (mp_full) ovf_cnt <= ovf_cnt + 1'b1;
                else begin
                    c1_v  <= 1'b1;
                    c1_f  <= {1'b0, &cfg_mb_bands, 2'd2, cfg_mb_bands[0] ? 2'd1 : 2'd2,
                              cfg_mb_tstep, cfg_mb_maxlag, cfg_mb_len};
                    c1_id <= next_id;
                end
            end
            // stage c2: window start relative to the newest MB sample
            c2_v   <= c1_v;
            c2_f   <= c1_f; c2_id <= c1_id; c2_y <= c1_y;
            c2_bad <= !c1_ys || cv_d[31] || (cv_d[30:17] != 14'd0);
            c2_v18 <= cv_d[17:0] + 18'd2;
            // write: 20 kHz index
            if (c2_v) begin
                mp[mp_w[1:0]] <= {c2_bad, c2_f, cv_idx, c2_id};
                mp_w <= mp_w + 1'b1;
            end
            if (host_take) begin
                hj_ack <= 1'b1;
                if (hj_type) begin
                    c1_v  <= 1'b1;
                    c1_f  <= {1'b1, 1'b0, 2'd0, hj_band, hj_tstep, hj_maxlag, hj_len};
                    c1_id <= hj_tag;
                end else begin
                    sp[sp_w[1:0]] <= pent(1'b0, 1'b1, 1'b0, 2'd0, hj_band, hj_tstep, hj_maxlag,
                                          hj_len, hj_start, hj_tag);
                    sp_w <= sp_w + 1'b1;
                end
            end

            // ---- release (one job per cycle, SW first) ----
            if (do_sw) begin
                jq[jq_w[1:0]] <= {1'b0, sh};
                jq_w <= jq_w + 1'b1;
                sp_r <= sp_r + 1'b1;
            end else if (do_mb) begin
                jq[jq_w[1:0]] <= {1'b1, mh};
                jq_w <= jq_w + 1'b1;
                if (`P_TWO(mh)) begin                  // second band next
                    mp[mp_r[1:0]] <= {mh[PW-1:96], 1'b0, 2'd0, `P_B1(mh), mh[90:0]};
                end else
                    mp_r <= mp_r + 1'b1;
            end

            // ---- dispatch (head and deadline check registered, see hd_q) ----
            hd_q <= hd; hd_ok_q <= hd_ok; jq_ne_q <= !jq_empty;
            disp_cool <= disp; xy_upd <= x_valid || y_valid;
            if (disp) begin
                jq_r <= jq_r + 1'b1;
                if (hd_ok_q) begin
                    job_valid  <= 1'b1;
                    job_type   <= hd_q[PW];
                    job_band   <= `P_B0(hd_q);
                    job_host   <= `P_HOST(hd_q);
                    job_id     <= `P_ID(hd_q);
                    job_start  <= hd_q[PW] ? {1'b0, hd_q[27:16]} : hd_q[16 +: 13];
                    job_len    <= `P_LEN(hd_q);
                    job_maxlag <= `P_ML(hd_q);
                    job_lwext  <= cfg_lwext;
                    job_tstep  <= `P_TS(hd_q);
                end else begin
                    late_valid <= 1'b1;
                    late_id    <= `P_ID(hd_q);
                    late_type  <= hd_q[PW];
                    late_band  <= `P_B0(hd_q);
                    late_host  <= `P_HOST(hd_q);
                    late_cnt   <= late_cnt + 1'b1;
                end
            end
        end
    end
    `undef P_ID
    `undef P_ST
    `undef P_LEN
    `undef P_ML
    `undef P_TS
    `undef P_B0
    `undef P_B1
    `undef P_TWO
    `undef P_HOST
    `undef P_BAD
endmodule
