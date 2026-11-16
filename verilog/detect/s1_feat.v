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
//  Rings read (one read per cycle, data one cycle later; address = sample
//  index, the top level takes it modulo the ring depth):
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
    input  wire [63:0]       rdata,        // ring rsel at raddr, one cycle later (F16 in [15:0], BB 64 bit)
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
    reg [IW-1:0] cidx, hi, AI;
    reg          ALF;
    reg signed [31:0] nh, nl, ne;
    reg          clampf;
    reg [1:0]    nrec, iter;
    reg          stopf;

    // at() working results
    reg [IW-1:0] pl0, a_, b_, ph, pl;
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
    reg [IW-1:0] sj, sb, sjd;
    reg          sok, shave;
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
    reg [12:0]   hist [0:255];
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
        R_SORT = 7'd65,
        L_0 = 7'd60, L_1 = 7'd61, L_2 = 7'd62;
    reg [6:0] at_ret;

    // clamp a window end to hi + 1
    function [IW-1:0] clampb;
        input [IW-1:0] b, h;
        clampb = ($signed(b) > $signed(h + 1)) ? h + 1 : b;
    endfunction

    // ring read address (combinational, from the scan / loop registers)
    always @* begin
        rsel = sring; raddr = sj;
    end

    wire [15:0] rd16 = rdata[15:0];
    wire signed [39:0] rbb = slin(rdata[(3 - rch)*16 +: 16]);
    wire signed [39:0] rabs = rbb < 0 ? -rbb : rbb;

    integer q;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st <= F_IDLE; busy <= 1'b0; cf_pop <= 1'b0; ev_valid <= 1'b0; tl_go <= 1'b0;
            rec_v <= 4'd0; recsw_v <= 4'd0; sok <= 1'b0; sring <= 3'd0; sj <= 0;
            late_cnt <= 8'd0; cache_v <= 1'b0;
        end else begin
            cf_pop <= 1'b0; ev_valid <= 1'b0; tl_go <= 1'b0;
            case (st)
            // ================================================ candidate
            F_IDLE: begin
                busy <= 1'b0;
                if (!cf_empty && $signed(a_now) >= $signed(cf_idx + L_F)) begin
                    cf_pop <= 1'b1; busy <= 1'b1;
                    if ($signed(a_now - cf_idx - L_F) > $signed(SLACK) && late_cnt != 8'hFF) late_cnt <= late_cnt + 1'b1;
                    cidx <= cf_idx; hi <= cf_idx + L_F; AI <= cf_idx; ALF <= cf_kind;
                    nh <= cf_nh; nl <= cf_nl; ne <= cf_ne;
                    nrec <= 0; iter <= 0; stopf <= 1'b0; clampf <= 1'b0;
                    at_ret <= F_R0; st <= A_BEGIN;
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
                    AI <= r_ph; clampf <= 1'b0; at_ret <= F_R1; st <= A_BEGIN;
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
            F_POST: begin : post
                reg dup;
                dup = 1'b0;
                for (q = 0; q < 4; q = q + 1)
                    if (rec_v[q] && $signed(r_ph - rec_hf[q]) < $signed(T3) && $signed(rec_hf[q] - r_ph) < $signed(T3))
                        dup = 1'b1;
                if (dup) st <= F_IDLE;
                else begin
                    if (r_snr_h >= L_SW_SNR && r_crest >= L_SW_CREST && r_rise <= RISE2_MAX) cls <= 2'd1;
                    else if (r_snr_l >= L_MB_SNR && (r_snr_h - r_snr_l) <= L_MB_HFX && r_prom >= L_MB_PROM) cls <= 2'd2;
                    else cls <= 2'd0;
                    // SW onset: scan down from ph
                    sring <= R_HF; sj <= r_ph; sok <= 1'b0; swon <= r_ph - T2;
                    st <= F_SWON;
                end
            end
            F_SWON: begin
                // data for sjd: first (from the top) with 10*hf[j] < 3*hf[ph]
                sok <= 1'b1; sjd <= sj;
                if (sok && (10 * lin16(rd16) < 3 * lin16(r_hfph))) begin
                    swon <= sjd + 1; sok <= 1'b0;
                    st <= F_MB;
                end else if (sok && sjd == r_ph - T2) begin
                    sok <= 1'b0; st <= F_MB;
                end else begin
                    sj <= sj - 1;
                end
            end
            F_MB: begin
                // MB peak: argmax EC over [pl - T10, pl + T20)
                sop <= 2'd0; sring <= R_EC; sj <= r_pl - T10;
                sb <= clampb(r_pl + T20, hi); if ($signed(r_pl + T20) > $signed(hi + 1)) clampf <= 1'b1;
                sok <= 1'b0; shave <= 1'b0; sret <= F_MB2; st <= S_RUN;
            end
            F_MB2: begin : mb2
                reg [IW-1:0] back, pv; reg hp; reg [IW-1:0] nq; reg [5:0] p_; reg [9:0] f_;
                pk <= sbi; epk <= sbest;
                back = T10 + (sbi - r_pl);
                hp = 1'b0; pv = 0;
                for (q = 0; q < 4; q = q + 1)
                    if (recsw_v[q] && $signed(rec_sw[q]) < $signed(sbi) && (!hp || $signed(rec_sw[q]) > $signed(pv))) begin
                        hp = 1'b1; pv = rec_sw[q];
                    end
                if (hp) begin
                    if ($signed(sbi - pv - T3) < $signed(back)) back = sbi - pv - T3;
                    if ($signed(back) < $signed(T1)) back = T1;
                end
                mba <= sbi - back;
                nq = (ne < 0) ? 0 : (ne >>> 10);
                p_ = nq >> 10; f_ = nq[9:0];
                flo <= ({53'd0, 1'b1, explut[f_]} << p_) >> 10;
                st <= F_MB3;
            end
            F_MB3: begin
                thr10 <= 10 * flo + ((lin16(epk) > flo) ? 3 * (lin16(epk) - flo) : 64'd0);
                mw <= ((pk - mba + 1) < HOLD) ? (pk - mba + 1) : HOLD;
                mbon <= pk; mrun <= 0;
                sring <= R_EC; sj <= mba; sok <= 1'b0;
                st <= F_MB4;
            end
            F_MB4: begin
                // onset_sustained: first run of mw samples with 10*ec >= thr10, within [mba, pk]
                sok <= 1'b1; sjd <= sj;
                if (sok) begin : run
                    reg [IW-1:0] r;
                    r = (10 * lin16(rd16) >= thr10) ? mrun + 1 : 0;
                    mrun <= r;
                    if (r >= mw) begin mbon <= sjd - mw + 1; sok <= 1'b0; st <= F_OUT; end
                    else if (sjd == pk) begin sok <= 1'b0; st <= F_OUT; end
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
            A_BEGIN: begin
                if (ALF) begin
                    // MB-band origin: LF5 peak within +-10 ms anchors the event
                    sop <= 2'd0; sring <= R_LF5; sj <= AI - T10; sb <= clampb(AI + T10, hi);
                    if ($signed(AI + T10) > $signed(hi + 1)) clampf <= 1'b1;
                    sok <= 1'b0; shave <= 1'b0; sret <= A_A; st <= S_RUN;
                end else begin
                    st <= A_A;
                end
            end
            A_A: begin
                // window [a, b) for the HF peak
                begin : wa
                    reg [IW-1:0] aa, bb;
                    if (ALF) begin aa = sbi - T8; bb = sbi + T3; end
                    else begin aa = AI - T10; bb = AI + T20; end
                    a_ <= aa; b_ <= bb;
                    sop <= 2'd0; sring <= R_HF; sj <= aa; sb <= clampb(bb, hi);
                    if ($signed(bb) > $signed(hi + 1)) clampf <= 1'b1;
                end
                sok <= 1'b0; shave <= 1'b0; sret <= A_B; st <= S_RUN;
            end
            A_B: begin
                ph <= sbi; hfph <= sbest;
                sop <= 2'd1; sring <= R_HF5; sj <= a_; sb <= clampb(b_, hi);
                sok <= 1'b0; shave <= 1'b0; sret <= A_C; st <= S_RUN;
            end
            A_C: begin
                hf5max <= sbest;
                begin : wc
                    reg [IW-1:0] la, lb;
                    if (ALF) begin la = ph - T3; lb = ph + T12; end
                    else begin la = a_; lb = b_; end
                    sop <= 2'd0; sring <= R_LF5; sj <= la; sb <= clampb(lb, hi);
                    if ($signed(lb) > $signed(hi + 1)) clampf <= 1'b1;
                end
                sok <= 1'b0; shave <= 1'b0; sret <= A_D; st <= S_RUN;
            end
            A_D: begin : wd
                reg [IW-1:0] x0, x1, j0, j1;
                pl <= sbi; lfpl <= sbest;
                // decimated indices j in [ceil((pl - T250) / DEC), ceil(max(1, pl - T50) / DEC))
                x0 = sbi - T250;
                j0 = $signed(x0 + DEC - 1) >>> DEC_SH;
                if ($signed(j0) < 0) j0 = 0;
                x1 = ($signed(sbi - T50) > 1) ? sbi - T50 : 1;
                j1 = (x1 + DEC - 1) >> DEC_SH;
                mj0 <= j0; mj1 <= j1;
                if ($signed(j1) <= $signed(j0)) begin bg <= 16'd0; st <= A_E; end
                else if (cache_v && cache_pl == sbi) begin bg <= cache_bg; st <= A_E; end
                else begin
                    mk <= (j1 - j0 - 1) >> 1;          // lower median: element k of the sorted set
                    mpass <= 1'b0; mb8 <= 8'd0;
                    st <= A_DCLR;
                end
            end
            A_DCLR: begin                   // clear the histogram, then scan
                hist[mb8] <= 13'd0;
                mb8 <= mb8 + 1'b1;
                if (mb8 == 8'd255) begin sring <= R_LFD; sj <= mj0; sok <= 1'b0; st <= A_D2; end
            end
            A_D2: begin                     // histogram of the high (pass 0) / low (pass 1) byte
                sok <= 1'b1; sjd <= sj;
                if (sok && (!mpass || rd16[15:8] == mhb)) begin
                    if (!mpass) hist[rd16[15:8]] <= hist[rd16[15:8]] + 1'b1;
                    else        hist[rd16[7:0]]  <= hist[rd16[7:0]]  + 1'b1;
                end
                if (sj + 1 == mj1) st <= A_D3;
                sj <= sj + 1;
            end
            A_D3: begin
                if (!mpass || rd16[15:8] == mhb) begin
                    if (!mpass) hist[rd16[15:8]] <= hist[rd16[15:8]] + 1'b1;
                    else        hist[rd16[7:0]]  <= hist[rd16[7:0]]  + 1'b1;
                end
                sok <= 1'b0; mb8 <= 8'd0; mcum <= 13'd0;
                st <= A_D4;
            end
            A_D4: begin                     // bin holding rank mk
                if (mk < mcum + hist[mb8]) begin
                    if (!mpass) begin
                        mhb <= mb8; mk <= mk - mcum; mpass <= 1'b1;
                        mb8 <= 8'd0; st <= A_DCLR;
                    end else begin
                        bg <= {mhb, mb8};
                        cache_v <= 1'b1; cache_pl <= pl; cache_bg <= {mhb, mb8};
                        st <= A_E;
                    end
                end else begin
                    mcum <= mcum + hist[mb8]; mb8 <= mb8 + 1'b1;
                end
            end
            A_E: begin : we
                reg [IW-1:0] x0, x1;
                x0 = ph - T5;
                x1 = clampb(ph + T15, hi);
                if ($signed(ph + T15) > $signed(hi + 1)) clampf <= 1'b1;
                clen <= x1 - x0;
                sop <= 2'd2; sring <= R_HF; sj <= x0; sb <= x1;
                sok <= 1'b0; shave <= 1'b0; ssum <= 0; sret <= A_E2; st <= S_RUN;
            end
            A_E2: begin
                csum <= ssum;
                rch <= 0;
                w0 <= ph - T1; w1 <= clampb(ph + T1, hi);
                if ($signed(ph + T1) > $signed(hi + 1)) clampf <= 1'b1;
                st <= R_INIT;
            end
            // ---- logs and features
            A_G: begin lg_in <= lin16(hf5max); lg_ret <= A_G1; st <= L_0; end
            A_G1: begin L1 <= lg_out; lg_in <= lin16(lfpl); lg_ret <= A_G2; st <= L_0; end
            A_G2: begin L2 <= lg_out; lg_in <= lin16(bg); lg_ret <= A_G3; st <= L_0; end
            A_G3: begin L3 <= lg_out; lg_in <= lin16(hfph) * clen; lg_ret <= A_G4; st <= L_0; end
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
                if (sok) begin
                    case (sop)
                        2'd0: if (!shave || rd16 > sbest) begin shave <= 1'b1; sbest <= rd16; sbi <= sjd; end
                        2'd1: if (!shave || rd16 > sbest) begin shave <= 1'b1; sbest <= rd16; end
                        2'd2: ssum <= ssum + lin16(rd16);
                        default: if (rd16 <= skey) ssum <= ssum + 1;
                    endcase
                end
                if (sj + 1 == sb) st <= S_END;
                sj <= sj + 1;
            end
            S_END: begin
                sok <= 1'b0;
                case (sop)
                    2'd0: if (!shave || rd16 > sbest) begin sbest <= rd16; sbi <= sjd; end
                    2'd1: if (!shave || rd16 > sbest) sbest <= rd16;
                    2'd2: ssum <= ssum + lin16(rd16);
                    default: if (rd16 <= skey) ssum <= ssum + 1;
                endcase
                st <= sret;
            end

            // ================================================ rise time, channel rch
            // (_rise_ms: 10-90 % rise of the leading excursion, in samples)
            R_INIT: begin
                sring <= R_BB; sj <= w0; sok <= 1'b0; ramax <= 0; st <= R_P1;
            end
            R_P1: begin                     // amax = max |s| over [w0, w1)
                sok <= 1'b1; sjd <= sj;
                if (sok && rabs > ramax) ramax <= rabs;
                if (sj + 1 == w1) st <= R_P1E;
                sj <= sj + 1;
            end
            R_P1E: begin
                if (rabs > ramax) ramax <= rabs;
                sj <= w0; sok <= 1'b0; st <= R_P2;
            end
            R_P2: begin                     // first j with 2|s| >= amax
                sok <= 1'b1; sjd <= sj;
                if (sok && (2 * rabs >= ramax || sjd == w1 - 1)) begin   // (bound: only if ring data changed)
                    rfirst <= sjd; rsg <= (rbb > 0) ? 40'sd1 : (rbb < 0) ? -40'sd1 : 40'sd0;
                    sok <= 1'b0; st <= R_P3S;
                end else sj <= sj + 1;
            end
            R_P3S: begin
                rq1 <= ($signed(rfirst + TQ + 1) < $signed(w1)) ? rfirst + TQ + 1 : w1;
                sj <= rfirst; sok <= 1'b0; rhave <= 1'b0; st <= R_P3;
            end
            R_P3: begin                     // p = argmax of sg * s over [first, q1)
                sok <= 1'b1; sjd <= sj;
                if (sok && (!rhave || rsg * rbb > rbest)) begin
                    rhave <= 1'b1; rbest <= rsg * rbb; rp <= sjd; rv <= rbb;
                end
                if (sj + 1 == rq1) st <= R_P3E;
                sj <= sj + 1;
            end
            R_P3E: begin
                if (!rhave || rsg * rbb > rbest) begin rp <= sjd; rv <= rbb; end
                sok <= 1'b0; st <= R_P4S;
            end
            R_P4S: begin
                rsg2 <= (rv > 0) ? 40'sd1 : (rv < 0) ? -40'sd1 : 40'sd0;
                rav  <= (rv < 0) ? -rv : rv;
                rp0  <= rp - T5; sj <= rp - T5; sok <= 1'b0; ri10 <= 0;
                st <= R_P4;
            end
            R_P4: begin                     // i10 = last j in [p0, p] with 10*sg2*s < |v|
                sok <= 1'b1; sjd <= sj;
                if (sok && 10 * (rsg2 * rbb) < rav) ri10 <= sjd - rp0;
                if (sj == rp) st <= R_P4E;
                sj <= sj + 1;
            end
            R_P4E: begin
                if (10 * (rsg2 * rbb) < rav) ri10 <= sjd - rp0;
                sok <= 1'b0; st <= R_P5S;
            end
            R_P5S: begin
                sj <= rp0 + ri10; sok <= 1'b0; st <= R_P5;
            end
            R_P5: begin                     // i90 = first j >= p0 + i10 with 10*sg2*s >= 9|v|
                sok <= 1'b1; sjd <= sj;
                if (sok && (10 * (rsg2 * rbb) >= 9 * rav || sjd == rp)) begin   // always true at rp
                    rr[rch] <= sjd - rp0 - ri10;
                    sok <= 1'b0;
                    if (rch == 3) st <= R_SORT;
                    else begin rch <= rch + 1'b1; st <= R_INIT; end
                end else sj <= sj + 1;
            end
            R_SORT: begin : srt
                reg [15:0] mn, mx, tot;
                mn = rr[0]; mx = rr[0]; tot = 0;
                for (q = 0; q < 4; q = q + 1) begin
                    tot = tot + rr[q];
                    if (rr[q] < mn) mn = rr[q];
                    if (rr[q] > mx) mx = rr[q];
                end
                rise <= tot - mn - mx;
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
