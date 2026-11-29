`timescale 1ns/1ps

// ============================================================
//  s1_feat.v
//  Stage-1 feature engine: for every candidate, the features and class of
//  gs_det_events.EventFeatures.at / classify_events, the SW onset
//  (onset, 30 %, 2 ms back) and the MB peak / onset (onset_sustained on
//  the causal 1 ms envelope), as in detect_shots.
//
//  Spec: verilog/detect/readme.md (block F5); bit-true model: s1fe_model.py
//  (S1FE.at / rise / feature).
//
//  A candidate (idx, kind) is processed once every ring holds index
//  hi = idx + L_F. Windows ending after hi are clamped to hi + 1; a
//  re-centring step (SW-band candidates, at most 3) whose windows would
//  be clamped is not taken (stop flag).
//
//  Rings read (one read per cycle, data TWO cycles later: the top level
//  registers the ring-select mux output; address = sample index, the top
//  level takes it modulo the ring depth):
//    0 HF  (F16)  1 HF5 (F16)  2 LF5 (F16)  3 EC (F16)
//    4 BB  (4 x signed F16)    5 LFD (F16, decimated lf5, index = sample / DEC)
//
//  Number formats: F16 {e[5:0], m[9:0]}: e = 0 -> m, else (1024 + m) << (e - 1).
//  L(v) = msb * 1024 + LOG_LUT[next 10 bits] (log2 in 2^-10 octave).
//  Features are differences of L values (dB = L * 20 log10(2) / 1024).
// ============================================================
module s1_feat #(
    parameter integer IW = 40
)(
    input  wire              clk,
    input  wire              rst_n,
    input  wire [IW-1:0]     a_now,        // newest index present in every ring
    // candidate FIFO (show-ahead)
    input  wire              cf_empty,
    input  wire [IW-1:0]     cf_idx,
    input  wire              cf_kind,
    input  wire signed [31:0] cf_nh,
    input  wire signed [31:0] cf_nl,
    input  wire signed [31:0] cf_ne,
    output reg               cf_pop,
    // rings
    output reg  [2:0]        rsel,         // combinational with raddr
    output reg  [IW-1:0]     raddr,
    input  wire [63:0]       rdata,        // ring rsel at raddr, two cycles later (F16 in [15:0], BB 64 bit)
    // event record
    output reg               ev_valid,
    output reg  [IW-1:0]     ev_idx,
    output reg               ev_kind,
    output reg  [IW-1:0]     ev_idx_hf,
    output reg  [IW-1:0]     ev_idx_lf,
    output reg  signed [17:0] ev_snr_h,
    output reg  signed [17:0] ev_snr_l,
    output reg  signed [17:0] ev_crest,
    output reg  [15:0]       ev_rise,      // sum of the two middle channel rise times (samples)
    output reg  signed [17:0] ev_hfx,
    output reg  signed [17:0] ev_prom,
    output reg  [1:0]        ev_cls,       // 0 '-', 1 SW, 2 MB?
    output reg  [IW-1:0]     ev_sw_on,
    output reg  [IW-1:0]     ev_mb_pk,
    output reg  [IW-1:0]     ev_mb_on,
    output reg  [1:0]        ev_nrec,
    output reg               ev_stop,
    // tail tracker launch (SW events)
    output reg               tl_go,
    output reg  [IW-1:0]     tl_idx,
    output reg               busy,
    output reg  [7:0]        late_cnt      // candidates started later than SLACK (ring data may be gone)
);
`include "s1fe_cfg.vh"

    localparam [2:0] R_HF = 3'd0, R_HF5 = 3'd1, R_LF5 = 3'd2, R_EC = 3'd3, R_BB = 3'd4, R_LFD = 3'd5;

    reg [9:0] loglut [0:1023];
    reg [9:0] explut [0:1023];
    initial begin
        $readmemh("s1fe_log.hex", loglut);
        $readmemh("s1fe_exp.hex", explut);
    end

    function [63:0] lin16;
        input [15:0] c;
        lin16 = (c[15:10] == 0) ? {54'd0, c[9:0]} : ({53'd0, 1'b1, c[9:0]} << (c[15:10] - 1));
    endfunction
    function signed [39:0] slin;    // signed broadband sample from {sign, e[4:0], m[9:0]}
        input [15:0] c;
        reg [63:0] v;
        begin
            v = lin16({1'b0, c[14:0]});
            slin = c[15] ? -$signed({1'b0, v[38:0]}) : $signed({1'b0, v[38:0]});
        end
    endfunction

    // ---------------------------------------------------------- candidate context
    reg [IW-1:0] cidx, hi, hi1, AI;   // hi1 = hi + 1 (window ends are clamped to it)
    reg          ALF;
    reg signed [31:0] nh, nl, ne;
    reg          clampf;
    reg [1:0]    nrec, iter;
    reg          stopf;

    // at() working results
    reg [IW-1:0] pl0, a_, b_, ph, pl;
    reg          pdup;                // F_POST -> F_POST1: duplicate of a recent event (timing)
    reg          bgt;                 // A_A -> A_A1: b_ > hi1 (timing)
    reg [IW-1:0] swlim;               // r_ph - T2 (F_SWON lower bound)
    reg          eq_sw3, eq_pk3, eq_w13, eq_rp3;  // sjd3 == swlim / pk / w1m1 / rp, registered from sjd2 (timing)
    reg [15:0]   hfph, hf5max, lfpl, bg;
    reg [63:0]   csum;
    reg [11:0]   clen;
    reg [15:0]   rise;
    reg signed [17:0] f_snr_h, f_snr_l, f_crest, f_prom;
    // committed results
    reg [IW-1:0] r_ph, r_pl;
    reg [15:0]   r_hfph, r_rise;
    reg signed [17:0] r_snr_h, r_snr_l, r_crest, r_prom;

    // recent events
    reg [IW-1:0] rec_hf [0:3];
    reg [3:0]    rec_v;
    reg [IW-1:0] rec_sw [0:3];
    reg [3:0]    recsw_v;

    // ---------------------------------------------------------- generic scan
    // op: 0 argmax, 1 max, 2 sum of lin, 3 count(v <= key)
    reg [1:0]    sop;
    reg [2:0]    sring;
    reg [IW-1:0] sj, sb, sjd, sjd2, sjd3;
    reg          sok, shave;
    // read pipeline: address sj issued at t, (sok, sjd) at t+1, (sok2, sjd2, rdata) at t+2,
    // (sok3, sjd3) and the values derived from rdata (d16, dlin, dx10, dbb, dabs, drsb, dsb2) at t+3.
    // A full-window loop drains in its end state in three phases (ed = 0, 1, 2: data L-2, L-1, L).
    reg          sok2, sok3;
    reg [1:0]    ed;
    reg [15:0]   sbest;
    reg [IW-1:0] sbi;
    reg [63:0]   ssum;
    reg [15:0]   skey;
    reg [6:0]    sret;            // state to return to

    // rise
    reg [1:0]    rch;
    reg [IW-1:0] w0, w1, rfirst, rq1, rp, rp0, ri10;
    reg signed [39:0] ramax, rsg, rsg2, rv, rav, rbest;
    reg          rhave;
    reg [15:0]   rr [0:3];

    // median (radix select over the decimated lf5 entries [mj0, mj1))
    reg [IW-1:0] mj0, mj1;
    reg [IW-1:0] mk;              // rank wanted (0-based)
    // histogram: MLAB, registered read; increments pipelined (read in the third
    // read stage, write one cycle later, the previous write forwarded)
    (* ramstyle = "MLAB, no_rw_check" *) reg [12:0] hist [0:255];
    reg          mpass;           // 0: high byte, 1: low byte
    reg [7:0]    mhb, mb8;
    reg [12:0]   mcum;
    reg [IW-1:0] cache_pl;
    reg [15:0]   cache_bg;
    reg          cache_v;
    reg [15:0]   mlo, mhi;        // (debug view)

    // log unit (sequential): lg_in -> lg_out
    reg [63:0]   lg_in;
    reg [5:0]    lg_p;
    reg [9:0]    lg_m;
    reg signed [31:0] lg_out;
    reg [6:0]    lg_ret;
    reg signed [31:0] L1, L2, L3, L4;

    // pipelined steps (timing: one operation per state)
    reg [63:0]   hf3;             // 3 * lin16(r_hfph), the SW-onset threshold
    reg [2:0]    mq;              // F_MB2S: rec_sw entry
    reg          mhp;             // F_MB2S: an SW before the MB peak found
    reg [IW-1:0] mpv, mback;      // its index; MB back limit
    reg [9:0]    mf, mex;         // explut address / data
    reg [5:0]    mp_;             // flo exponent
    reg [63:0]   mep, mf10, md;   // lin16(epk), 10 * flo, max(lin16(epk) - flo, 0)
    reg [IW-1:0] dx1;             // A_D: max(1, pl - T50)
    reg [22:0]   gprod;           // A_G3: mantissa(hfph) * clen
    reg [5:0]    gsh;             //       its shift
    reg [15:0]   rmn, rmx, rtot;  // R_SORT: min, max, sum of the 4 rise times

    // MB
    reg [IW-1:0] pk, mba, mbon;
    reg [15:0]   epk;
    reg [63:0]   flo, thr10;
    reg [IW-1:0] mrun, mw;
    reg [IW-1:0] swon;
    reg [1:0]    cls;

    reg [6:0]    st;
    localparam
        F_IDLE = 7'd0,  F_R0 = 7'd1,  F_RC = 7'd2,  F_R1 = 7'd3,  F_POST = 7'd4,
        F_SWON = 7'd5,  F_SWON2 = 7'd6, F_MB = 7'd7, F_MB2 = 7'd8, F_MB3 = 7'd9, F_MB4 = 7'd10,
        F_OUT = 7'd11,
        A_BEGIN = 7'd20, A_A = 7'd21, A_B = 7'd22, A_C = 7'd23, A_D = 7'd24, A_D2 = 7'd25,
        A_D3 = 7'd26, A_D4 = 7'd37, A_DCLR = 7'd38, A_E = 7'd27, A_E2 = 7'd28, A_F = 7'd29, A_G = 7'd30, A_G1 = 7'd31,
        A_G2 = 7'd32, A_G3 = 7'd33, A_G4 = 7'd34, A_G5 = 7'd35, A_RET = 7'd36,
        S_RUN = 7'd40, S_END = 7'd41,
        R_INIT = 7'd50, R_P1 = 7'd51, R_P1E = 7'd52, R_P2 = 7'd53, R_P3S = 7'd54, R_P3 = 7'd55,
        R_P3E = 7'd56, R_P4S = 7'd57, R_P4 = 7'd58, R_P4E = 7'd59, R_P5S = 7'd63, R_P5 = 7'd64,
        R_SORT = 7'd65, R_SORT2 = 7'd66,
        F_MB2S = 7'd12, F_MB2B = 7'd13, F_MB2C = 7'd14, F_MB2D = 7'd15, F_MB3A = 7'd16, F_MB3B = 7'd17,
        A_D5 = 7'd39, A_G3M = 7'd42, A_D4P = 7'd18, F_IDLE2 = 7'd19, A_D4W = 7'd43,
        A_BEGIN0 = 7'd44, A_E1 = 7'd45, F_POST1 = 7'd46, A_A1 = 7'd47,
        L_0 = 7'd60, L_1 = 7'd61, L_2 = 7'd62;
    reg [6:0] at_ret;

    // clamp a window end to hi + 1 (h1 = hi1)
    function [IW-1:0] clampb;
        input [IW-1:0] b, h1;
        clampb = ($signed(b) > $signed(h1)) ? h1 : b;
    endfunction

    // ring read address (combinational, from the scan / loop registers)
    always @* begin
        rsel = sring; raddr = sj;
    end

    wire [15:0] rd16 = rdata[15:0];
    wire signed [39:0] rbb = slin(rdata[(3 - rch)*16 +: 16]);
    wire [15:0]        bbc = rdata[(3 - rch)*16 +: 16];                         // selected BB code
    wire [63:0]        bbl = lin16({1'b0, bbc[14:0]});
    wire signed [39:0] bbm = $signed({1'b0, bbl[38:0]});                         // |s|
    wire signed [39:0] rabs = rbb < 0 ? -rbb : rbb;
    // rsg * rbb and rsg2 * rbb with rsg, rsg2 in {-1, 0, 1}: a negate, not a multiplier
    wire signed [39:0] rsb  = (rsg  == 40'sd1) ? rbb : (rsg  == -40'sd1) ? -rbb : 40'sd0;
    wire signed [39:0] rsb2 = (rsg2 == 40'sd1) ? rbb : (rsg2 == -40'sd1) ? -rbb : 40'sd0;

    // third read stage: values derived from the ring data, one cycle after rdata
    reg [15:0]   d16;
    reg [7:0]    hb3;             // A_D2: histogram bin of the datum
    reg          hm3;             //       datum counted in this pass
    reg [63:0]   dlin, dx10;      // lin16(rd16), 10 * lin16(rd16)
    reg signed [39:0] dbb, dabs, drsb, dsb2;
    always @(posedge clk) begin
        d16  <= rd16;
        hb3  <= mpass ? rd16[7:0] : rd16[15:8];         // histogram bin (median passes)
        hm3  <= !mpass || rd16[15:8] == mhb;            // ... counted in this pass
        dlin <= lin16(rd16);
        dx10 <= 10 * lin16(rd16);
        // |s|, s, sg*s, sg2*s from the selected broadband code with one negate each
        dbb  <= bbc[15] ? -bbm : bbm;
        dabs <= bbm;
        drsb <= (rsg  == 40'sd0) ? 40'sd0 : ((bbc[15] ^ (rsg  == -40'sd1)) ? -bbm : bbm);
        dsb2 <= (rsg2 == 40'sd0) ? 40'sd0 : ((bbc[15] ^ (rsg2 == -40'sd1)) ? -bbm : bbm);
    end
    // histogram RAM ports
    reg  [12:0]  h_q;             // hist[h_ra], registered
    reg          inc4, hl_v;
    reg  [7:0]   hb4, hl_a;
    reg  [12:0]  hl_d;
    wire         inc3 = hm3 && ((st == A_D2 && sok3) || (st == A_D3 && (ed == 2'd2 || sok3)));
    wire [12:0]  h_new = ((hl_v && hl_a == hb4) ? hl_d : h_q) + 13'd1;
    wire [7:0]   h_ra  = (st == A_D4P) ? mb8 : (st == A_D4) ? mb8 + 8'd1 : hb3;
    wire         h_we  = (st == A_DCLR) || inc4;
    wire [7:0]   h_wa  = (st == A_DCLR) ? mb8 : hb4;
    wire [12:0]  h_wd  = (st == A_DCLR) ? 13'd0 : h_new;
    always @(posedge clk) begin
        if (h_we) hist[h_wa] <= h_wd;
        h_q  <= hist[h_ra];
        inc4 <= inc3; hb4 <= hb3;
        hl_v <= inc4; hl_a <= hb4; hl_d <= h_new;
    end
    reg [IW-1:0] w1m1, mwm1;      // w1 - 1, mw - 1
    reg [IW-1:0] q_idx, q_hi;     // F_IDLE -> F_IDLE2: FIFO head (registered)
    reg          q_kind;
    reg signed [31:0] q_nh, q_nl, q_ne;
    reg signed [39:0] rav9;       // 9 * rav
    reg [IW-1:0] rpi;             // rp0 + ri10 (R_P5)
    reg [IW-1:0] aip, aim;        // A_BEGIN0: AI + T10, AI - T10
    reg [IW-1:0] ex0, ex1p;       // A_E: ph - T5, ph + T15

    integer q;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st <= F_IDLE; busy <= 1'b0; cf_pop <= 1'b0; ev_valid <= 1'b0; tl_go <= 1'b0;
            rec_v <= 4'd0; recsw_v <= 4'd0; sok <= 1'b0; sring <= 3'd0; sj <= 0;
            late_cnt <= 8'd0; cache_v <= 1'b0; sok2 <= 1'b0; sok3 <= 1'b0; ed <= 2'd0;
        end else begin
            cf_pop <= 1'b0; ev_valid <= 1'b0; tl_go <= 1'b0;
            sok2 <= sok; sjd2 <= sjd;          // (early exits below clear sok2, sok3)
            sok3 <= sok2; sjd3 <= sjd2;
            eq_sw3 <= (sjd2 == swlim); eq_pk3 <= (sjd2 == pk); eq_w13 <= (sjd2 == w1m1); eq_rp3 <= (sjd2 == rp);
            case (st)
            // ================================================ candidate
            F_IDLE: begin                   // register the FIFO head (timing), then wait in F_IDLE2
                busy <= 1'b0;
                if (!cf_empty) begin
                    q_idx <= cf_idx; q_hi <= cf_idx + L_F; q_kind <= cf_kind;
                    q_nh <= cf_nh; q_nl <= cf_nl; q_ne <= cf_ne;
                    st <= F_IDLE2;
                end
            end
            F_IDLE2: begin                  // start once every ring holds hi (the head stays until popped)
                if ($signed(a_now) >= $signed(q_hi)) begin
                    cf_pop <= 1'b1; busy <= 1'b1;
                    if ($signed(a_now - q_hi) > $signed(SLACK) && late_cnt != 8'hFF) late_cnt <= late_cnt + 1'b1;
                    cidx <= q_idx; hi <= q_hi; hi1 <= q_hi + 1; AI <= q_idx; ALF <= q_kind;
                    nh <= q_nh; nl <= q_nl; ne <= q_ne;
                    nrec <= 0; iter <= 0; stopf <= 1'b0; clampf <= 1'b0;
                    at_ret <= F_R0; st <= A_BEGIN0;
                end
            end
            F_R0: begin
                r_ph <= ph; r_pl <= pl; r_hfph <= hfph; r_rise <= rise;
                r_snr_h <= f_snr_h; r_snr_l <= f_snr_l; r_crest <= f_crest; r_prom <= f_prom;
                st <= ALF ? F_POST : F_RC;
            end
            F_RC: begin
                if (iter == 3 || r_ph == AI) st <= F_POST;
                else begin
                    AI <= r_ph; clampf <= 1'b0; at_ret <= F_R1; st <= A_BEGIN0;
                end
            end
            F_R1: begin
                if (clampf) begin stopf <= 1'b1; st <= F_POST; end
                else begin
                    r_ph <= ph; r_pl <= pl; r_hfph <= hfph; r_rise <= rise;
                    r_snr_h <= f_snr_h; r_snr_l <= f_snr_l; r_crest <= f_crest; r_prom <= f_prom;
                    nrec <= nrec + 1'b1; iter <= iter + 1'b1;
                    st <= F_RC;
                end
            end
            F_POST: begin : post            // duplicate check, registered (timing)
                reg dup;
                dup = 1'b0;
                for (q = 0; q < 4; q = q + 1)
                    if (rec_v[q] && $signed(r_ph - rec_hf[q]) < $signed(T3) && $signed(rec_hf[q] - r_ph) < $signed(T3))
                        dup = 1'b1;
                pdup <= dup;
                st <= F_POST1;
            end
            F_POST1: begin
                if (pdup) st <= F_IDLE;
                else begin
                    if (r_snr_h >= L_SW_SNR && r_crest >= L_SW_CREST && r_rise <= RISE2_MAX) cls <= 2'd1;
                    else if (r_snr_l >= L_MB_SNR && (r_snr_h - r_snr_l) <= L_MB_HFX && r_prom >= L_MB_PROM) cls <= 2'd2;
                    else cls <= 2'd0;
                    // SW onset: scan down from ph
                    hf3 <= 3 * lin16(r_hfph);
                    sring <= R_HF; sj <= r_ph; sok <= 1'b0; swon <= r_ph - T2; swlim <= r_ph - T2;
                    st <= F_SWON;
                end
            end
            F_SWON: begin
                // data for sjd3: first (from the top) with 10*hf[j] < 3*hf[ph]
                sok <= 1'b1; sjd <= sj;
                if (sok3 && (dx10 < hf3)) begin
                    swon <= sjd3 + 1; sok <= 1'b0; sok2 <= 1'b0; sok3 <= 1'b0;
                    st <= F_MB;
                end else if (sok3 && eq_sw3) begin
                    sok <= 1'b0; sok2 <= 1'b0; sok3 <= 1'b0; st <= F_MB;
                end else begin
                    sj <= sj - 1;
                end
            end
            F_MB: begin
                // MB peak: argmax EC over [pl - T10, pl + T20)
                sop <= 2'd0; sring <= R_EC; sj <= r_pl - T10;
                sb <= clampb(r_pl + T20, hi1); if ($signed(r_pl + T20) > $signed(hi1)) clampf <= 1'b1;
                sok <= 1'b0; shave <= 1'b0; sret <= F_MB2; st <= S_RUN;
            end
            // MB peak found (sbi, sbest). Back limit: 10 ms, or up to T3 after the
            // latest SW before the peak (at least T1). Noise floor flo = 2^(ne/1024).
            // Split into one step per state (was 44 logic levels in one state).
            F_MB2: begin : mb2
                reg [IW-1:0] nq;
                pk <= sbi; epk <= sbest;
                mback <= T10 + (sbi - r_pl);
                mq <= 3'd0; mhp <= 1'b0; mpv <= 0;
                nq = (ne < 0) ? 0 : (ne >>> 10);
                mp_ <= nq >> 10; mf <= nq[9:0];
                st <= F_MB2S;
            end
            F_MB2S: begin                   // latest SW before the peak, one entry per cycle
                if (mq < 3'd4) begin
                    if (recsw_v[mq[1:0]] && $signed(rec_sw[mq[1:0]]) < $signed(pk) && (!mhp || $signed(rec_sw[mq[1:0]]) > $signed(mpv))) begin
                        mhp <= 1'b1; mpv <= rec_sw[mq[1:0]];
                    end
                    mq <= mq + 1'b1;
                end else st <= F_MB2B;
                if (mq == 3'd0) mex <= explut[mf];
            end
            F_MB2B: begin
                if (mhp && $signed(pk - mpv - T3) < $signed(mback)) mback <= pk - mpv - T3;
                flo <= ({53'd0, 1'b1, mex} << mp_) >> 10;
                st <= F_MB2C;
            end
            F_MB2C: begin
                if (mhp && $signed(mback) < $signed(T1)) mback <= T1;
                mep  <= lin16(epk);
                mf10 <= 10 * flo;
                st <= F_MB2D;
            end
            F_MB2D: begin
                mba <= pk - mback;
                md  <= (mep > flo) ? mep - flo : 64'd0;
                st  <= F_MB3;
            end
            F_MB3: begin
                thr10 <= mf10 + 3 * md;
                mw <= ((pk - mba + 1) < HOLD) ? (pk - mba + 1) : HOLD;
                mbon <= pk; mrun <= 0;
                sring <= R_EC; sj <= mba; sok <= 1'b0;
                st <= F_MB4;
            end
            F_MB4: begin
                // onset_sustained: first run of mw samples with 10*ec >= thr10, within [mba, pk]
                // (mw >= 1, so the run is complete when this sample is loud and mrun >= mw - 1)
                sok <= 1'b1; sjd <= sj;
                mwm1 <= mw - 1;
                if (sok3) begin : run
                    reg loud;
                    loud = (dx10 >= thr10);
                    mrun <= loud ? mrun + 1 : 0;
                    if (loud && mrun >= mwm1) begin mbon <= sjd3 - mw + 1; sok <= 1'b0; sok2 <= 1'b0; sok3 <= 1'b0; st <= F_OUT; end
                    else if (eq_pk3) begin sok <= 1'b0; sok2 <= 1'b0; sok3 <= 1'b0; st <= F_OUT; end
                    else sj <= sj + 1;
                end else sj <= sj + 1;
            end
            F_OUT: begin
                ev_valid <= 1'b1; ev_idx <= cidx; ev_kind <= ALF; ev_idx_hf <= r_ph; ev_idx_lf <= r_pl;
                ev_snr_h <= r_snr_h; ev_snr_l <= r_snr_l; ev_crest <= r_crest; ev_rise <= r_rise;
                ev_hfx <= r_snr_h - r_snr_l; ev_prom <= r_prom; ev_cls <= cls;
                ev_sw_on <= swon; ev_mb_pk <= pk; ev_mb_on <= mbon; ev_nrec <= nrec; ev_stop <= stopf;
                rec_hf[0] <= r_ph; rec_hf[1] <= rec_hf[0]; rec_hf[2] <= rec_hf[1]; rec_hf[3] <= rec_hf[2];
                rec_v <= {rec_v[2:0], 1'b1};
                if (cls == 2'd1) begin
                    rec_sw[0] <= r_ph; rec_sw[1] <= rec_sw[0]; rec_sw[2] <= rec_sw[1]; rec_sw[3] <= rec_sw[2];
                    recsw_v <= {recsw_v[2:0], 1'b1};
                    tl_go <= 1'b1; tl_idx <= r_ph;
                end
                st <= F_IDLE;
            end

            // ================================================ at(AI, ALF)
            A_BEGIN0: begin                 // window ends around AI (registered, timing)
                aip <= AI + T10; aim <= AI - T10;
                st <= A_BEGIN;
            end
            A_BEGIN: begin
                if (ALF) begin
                    // MB-band origin: LF5 peak within +-10 ms anchors the event
                    sop <= 2'd0; sring <= R_LF5; sj <= aim; sb <= clampb(aip, hi1);
                    if ($signed(aip) > $signed(hi1)) clampf <= 1'b1;
                    sok <= 1'b0; shave <= 1'b0; sret <= A_A; st <= S_RUN;
                end else begin
                    st <= A_A;
                end
            end
            A_A: begin                      // window [a, b) for the HF peak, registered (timing)
                begin : wa
                    reg [IW-1:0] aa, bb;
                    if (ALF) begin aa = sbi - T8; bb = sbi + T3; end
                    else begin aa = AI - T10; bb = AI + T20; end
                    a_ <= aa; b_ <= bb;
                    bgt <= ($signed(bb) > $signed(hi1));
                end
                st <= A_A1;
            end
            A_A1: begin
                sop <= 2'd0; sring <= R_HF; sj <= a_; sb <= bgt ? hi1 : b_;
                if (bgt) clampf <= 1'b1;
                sok <= 1'b0; shave <= 1'b0; sret <= A_B; st <= S_RUN;
            end
            A_B: begin
                ph <= sbi; hfph <= sbest;
                sop <= 2'd1; sring <= R_HF5; sj <= a_; sb <= clampb(b_, hi1);
                sok <= 1'b0; shave <= 1'b0; sret <= A_C; st <= S_RUN;
            end
            A_C: begin
                hf5max <= sbest;
                begin : wc
                    reg [IW-1:0] la, lb;
                    if (ALF) begin la = ph - T3; lb = ph + T12; end
                    else begin la = a_; lb = b_; end
                    sop <= 2'd0; sring <= R_LF5; sj <= la; sb <= clampb(lb, hi1);
                    if ($signed(lb) > $signed(hi1)) clampf <= 1'b1;
                end
                sok <= 1'b0; shave <= 1'b0; sret <= A_D; st <= S_RUN;
            end
            A_D: begin : wd
                reg [IW-1:0] x0, j0;
                pl <= sbi; lfpl <= sbest;
                // decimated indices j in [ceil((pl - T250) / DEC), ceil(max(1, pl - T50) / DEC))
                x0 = sbi - T250;
                j0 = $signed(x0 + DEC - 1) >>> DEC_SH;
                if ($signed(j0) < 0) j0 = 0;
                mj0 <= j0;
                dx1 <= ($signed(sbi - T50) > 1) ? sbi - T50 : 1;
                st <= A_D5;
            end
            A_D5: begin : wd5
                reg [IW-1:0] j1;
                j1 = (dx1 + DEC - 1) >> DEC_SH;
                mj1 <= j1;
                if ($signed(j1) <= $signed(mj0)) begin bg <= 16'd0; st <= A_E; end
                else if (cache_v && cache_pl == pl) begin bg <= cache_bg; st <= A_E; end
                else begin
                    mk <= (j1 - mj0 - 1) >> 1;         // lower median: element k of the sorted set
                    mpass <= 1'b0; mb8 <= 8'd0;
                    st <= A_DCLR;
                end
            end
            A_DCLR: begin                   // clear the histogram (write port above), then scan
                mb8 <= mb8 + 1'b1;
                if (mb8 == 8'd255) begin sring <= R_LFD; sj <= mj0; sok <= 1'b0; st <= A_D2; end
            end
            A_D2: begin                     // histogram of the high (pass 0) / low (pass 1) byte
                sok <= 1'b1; sjd <= sj;
                // (increment: inc3 / write port above)
                if (sj + 1 == mj1) st <= A_D3;
                sj <= sj + 1;
            end
            A_D3: begin                     // drain: data L-2, L-1, L (ed = 0, 1, 2)
                // (increment: inc3 / write port above)
                sok <= 1'b0;
                if (ed != 2'd2) ed <= ed + 2'd1;
                else begin ed <= 2'd0; mb8 <= 8'd0; mcum <= 13'd0; st <= A_D4W; end
            end
            A_D4W: begin                    // last increment written
                st <= A_D4P;
            end
            A_D4P: begin                    // read hist[0] (h_q = hist[mb8] from here on)
                st <= A_D4;
            end
            A_D4: begin                     // bin holding rank mk
                if (mk < mcum + h_q) begin
                    if (!mpass) begin
                        mhb <= mb8; mk <= mk - mcum; mpass <= 1'b1;
                        mb8 <= 8'd0; st <= A_DCLR;
                    end else begin
                        bg <= {mhb, mb8};
                        cache_v <= 1'b1; cache_pl <= pl; cache_bg <= {mhb, mb8};
                        st <= A_E;
                    end
                end else begin
                    mcum <= mcum + h_q; mb8 <= mb8 + 1'b1;     // (h_ra = mb8 + 1)
                end
            end
            A_E: begin                      // window [ph - T5, ph + T15) (registered, timing)
                ex0 <= ph - T5; ex1p <= ph + T15;
                st <= A_E1;
            end
            A_E1: begin
                if ($signed(ex1p) > $signed(hi1)) begin
                    clampf <= 1'b1; clen <= hi1 - ex0; sb <= hi1;
                end else begin
                    clen <= ex1p - ex0; sb <= ex1p;
                end
                sop <= 2'd2; sring <= R_HF; sj <= ex0;
                sok <= 1'b0; shave <= 1'b0; ssum <= 0; sret <= A_E2; st <= S_RUN;
            end
            A_E2: begin
                csum <= ssum;
                rch <= 0;
                w0 <= ph - T1; w1 <= clampb(ph + T1, hi1);
                if ($signed(ph + T1) > $signed(hi1)) clampf <= 1'b1;
                st <= R_INIT;
            end
            // ---- logs and features
            A_G: begin lg_in <= lin16(hf5max); lg_ret <= A_G1; st <= L_0; end
            A_G1: begin L1 <= lg_out; lg_in <= lin16(lfpl); lg_ret <= A_G2; st <= L_0; end
            A_G2: begin L2 <= lg_out; lg_in <= lin16(bg); lg_ret <= A_G3; st <= L_0; end
            A_G3: begin                     // lin16(hfph) * clen, as (mantissa * clen) << shift
                L3 <= lg_out;
                gprod <= ((hfph[15:10] == 0) ? {1'b0, hfph[9:0]} : {1'b1, hfph[9:0]}) * clen;
                gsh   <= (hfph[15:10] == 0) ? 6'd0 : hfph[15:10] - 6'd1;
                st <= A_G3M;
            end
            A_G3M: begin lg_in <= {41'd0, gprod} << gsh; lg_ret <= A_G4; st <= L_0; end
            A_G4: begin L4 <= lg_out; lg_in <= csum; lg_ret <= A_G5; st <= L_0; end
            A_G5: begin
                f_snr_h <= L1 - (nh >>> 10);
                f_snr_l <= L2 - (nl >>> 10);
                f_prom  <= L2 - L3;
                f_crest <= L4 - lg_out;
                st <= at_ret;
            end

            // ================================================ generic scan over [sj, sb)
            S_RUN: begin
                sok <= 1'b1; sjd <= sj;
                if (sok3) begin
                    case (sop)
                        2'd0: if (!shave || d16 > sbest) begin shave <= 1'b1; sbest <= d16; sbi <= sjd3; end
                        2'd1: if (!shave || d16 > sbest) begin shave <= 1'b1; sbest <= d16; end
                        2'd2: ssum <= ssum + dlin;
                        default: if (d16 <= skey) ssum <= ssum + 1;
                    endcase
                end
                if (sj + 1 == sb) st <= S_END;
                sj <= sj + 1;
            end
            S_END: begin                    // drain: data L-2, L-1, L (ed = 0, 1, 2)
                sok <= 1'b0;
                if (ed == 2'd2 || sok3) begin
                    case (sop)
                        2'd0: if (!shave || d16 > sbest) begin shave <= 1'b1; sbest <= d16; sbi <= sjd3; end
                        2'd1: if (!shave || d16 > sbest) begin shave <= 1'b1; sbest <= d16; end
                        2'd2: ssum <= ssum + dlin;
                        default: if (d16 <= skey) ssum <= ssum + 1;
                    endcase
                end
                if (ed != 2'd2) ed <= ed + 2'd1;
                else begin ed <= 2'd0; st <= sret; end
            end

            // ================================================ rise time, channel rch
            // (_rise_ms: 10-90 % rise of the leading excursion, in samples)
            R_INIT: begin
                sring <= R_BB; sj <= w0; sok <= 1'b0; ramax <= 0; st <= R_P1;
                w1m1 <= w1 - 1;
            end
            R_P1: begin                     // amax = max |s| over [w0, w1)
                sok <= 1'b1; sjd <= sj;
                if (sok3 && dabs > ramax) ramax <= dabs;
                if (sj + 1 == w1) st <= R_P1E;
                sj <= sj + 1;
            end
            R_P1E: begin                    // drain (3 phases)
                if ((ed == 2'd2 || sok3) && dabs > ramax) ramax <= dabs;
                sok <= 1'b0;
                if (ed != 2'd2) ed <= ed + 2'd1;
                else begin ed <= 2'd0; sj <= w0; st <= R_P2; end
            end
            R_P2: begin                     // first j with 2|s| >= amax
                sok <= 1'b1; sjd <= sj;
                if (sok3 && (2 * dabs >= ramax || eq_w13)) begin   // (bound: only if ring data changed)
                    rfirst <= sjd3; rsg <= (dbb > 0) ? 40'sd1 : (dbb < 0) ? -40'sd1 : 40'sd0;
                    sok <= 1'b0; sok2 <= 1'b0; sok3 <= 1'b0; st <= R_P3S;
                end else sj <= sj + 1;
            end
            R_P3S: begin
                rq1 <= ($signed(rfirst + TQ + 1) < $signed(w1)) ? rfirst + TQ + 1 : w1;
                sj <= rfirst; sok <= 1'b0; rhave <= 1'b0; st <= R_P3;
            end
            R_P3: begin                     // p = argmax of sg * s over [first, q1)
                sok <= 1'b1; sjd <= sj;
                if (sok3 && (!rhave || drsb > rbest)) begin
                    rhave <= 1'b1; rbest <= drsb; rp <= sjd3; rv <= dbb;
                end
                if (sj + 1 == rq1) st <= R_P3E;
                sj <= sj + 1;
            end
            R_P3E: begin
                // drain (3 phases)
                if ((ed == 2'd2 || sok3) && (!rhave || drsb > rbest)) begin
                    rhave <= 1'b1; rbest <= drsb; rp <= sjd3; rv <= dbb;
                end
                sok <= 1'b0;
                if (ed != 2'd2) ed <= ed + 2'd1;
                else begin ed <= 2'd0; st <= R_P4S; end
            end
            R_P4S: begin
                rsg2 <= (rv > 0) ? 40'sd1 : (rv < 0) ? -40'sd1 : 40'sd0;
                rav  <= (rv < 0) ? -rv : rv;
                rp0  <= rp - T5; sj <= rp - T5; sok <= 1'b0; ri10 <= 0;
                st <= R_P4;
            end
            R_P4: begin                     // i10 = last j in [p0, p] with 10*sg2*s < |v|
                sok <= 1'b1; sjd <= sj;
                if (sok3 && 10 * dsb2 < rav) ri10 <= sjd3 - rp0;
                if (sj == rp) st <= R_P4E;
                sj <= sj + 1;
            end
            R_P4E: begin                    // drain (3 phases)
                if ((ed == 2'd2 || sok3) && 10 * dsb2 < rav) ri10 <= sjd3 - rp0;
                sok <= 1'b0;
                if (ed != 2'd2) ed <= ed + 2'd1;
                else begin ed <= 2'd0; st <= R_P5S; end
            end
            R_P5S: begin
                sj <= rp0 + ri10; rpi <= rp0 + ri10; sok <= 1'b0; st <= R_P5;
                rav9 <= 9 * rav;
            end
            R_P5: begin                     // i90 = first j >= p0 + i10 with 10*sg2*s >= 9|v|
                sok <= 1'b1; sjd <= sj;
                if (sok3 && (10 * dsb2 >= rav9 || eq_rp3)) begin   // always true at rp
                    rr[rch] <= sjd3 - rpi;                  // (rpi = p0 + i10)
                    sok <= 1'b0; sok2 <= 1'b0; sok3 <= 1'b0;
                    if (rch == 3) st <= R_SORT;
                    else begin rch <= rch + 1'b1; st <= R_INIT; end
                end else sj <= sj + 1;
            end
            R_SORT: begin : srt             // sum of the two middle values = total - min - max
                reg [15:0] n01, n23, x01, x23;
                n01 = (rr[1] < rr[0]) ? rr[1] : rr[0];  n23 = (rr[3] < rr[2]) ? rr[3] : rr[2];
                x01 = (rr[1] > rr[0]) ? rr[1] : rr[0];  x23 = (rr[3] > rr[2]) ? rr[3] : rr[2];
                rmn  <= (n23 < n01) ? n23 : n01;
                rmx  <= (x23 > x01) ? x23 : x01;
                rtot <= (rr[0] + rr[1]) + (rr[2] + rr[3]);
                st <= R_SORT2;
            end
            R_SORT2: begin
                rise <= rtot - rmn - rmx;
                st <= A_G;
            end

            // ================================================ log2 of lg_in (3 cycles)
            L_0: begin : l0
                integer t; reg [5:0] p_;
                p_ = 0;
                for (t = 0; t < 64; t = t + 1) if (lg_in[t]) p_ = t;
                lg_p <= p_;
                st <= L_1;
            end
            L_1: begin
                lg_m <= (lg_p < 10) ? (lg_in << (10 - lg_p)) : (lg_in >> (lg_p - 10));
                st <= L_2;
            end
            L_2: begin
                lg_out <= (lg_in == 0) ? 32'sd0 : $signed({16'd0, lg_p, loglut[lg_m]});
                st <= lg_ret;
            end
            default: st <= F_IDLE;
            endcase
        end
    end
endmodule
