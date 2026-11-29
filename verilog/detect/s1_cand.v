`timescale 1ns/1ps

// ============================================================
//  s1_cand.v
//  Stage-1 candidate events: the greedy peak selection of
//  gs_det_events.peak_list on the decimated envelopes hf5 (SW band,
//  exclusion E_HF) and lf5 (MB band, exclusion E_LF), run in blocks.
//
//  Spec: verilog/detect/readme.md (block F5); bit-true model: s1fe_model.py
//  (_cand, _greedy).
//
//  On trig (every B_CAND decimated points, T = points available), per kind:
//    lim = T - 3 E_LF (both kinds, so candidates leave in index order);
//    nothing to do if lim <= D (first undecided point).
//    Window [D, T): points within E after the previous selection are dead;
//    repeat { take the largest live value (first on ties), record it,
//             kill [p - E, p + E) } until no live point is left.
//    Picks below lim are final (sorted ascending): they become the new
//    previous selections, and those with L(v) - (N >>> 10) >= L_CAND and
//    p * DEC >= C_START are candidates. D = lim.
//  The hf and lf candidates of a block are merged in index order (hf first
//  at the same index, duplicates dropped) and written to the feature FIFO
//  with the noise-tracker snapshot taken at the trigger frame.
//
//  Cost: about (picks + 1) x window + 2E per pick, a few thousand cycles per
//  block (a block is 64 decimated points = 5-6 ms).
// ============================================================
module s1_cand #(
    parameter integer IW = 40
)(
    input  wire              clk,
    input  wire              rst_n,
    input  wire              trig,
    input  wire [IW-1:0]     trig_t,      // decimated points available (multiple of B_CAND)
    input  wire signed [31:0] nt_hf5,
    input  wire signed [31:0] nt_lf5,
    input  wire signed [31:0] nt_ec,

    output wire [9:0]        rd_addr,     // ring address (decimated index mod 2^RB_N), combinational
    output wire              rd_kind,     // 0 hf5d, 1 lf5d
    input  wire [15:0]       rd_data,     // F16, two cycles after rd_addr (registered in the top level)

    output reg               c_valid,
    output reg  [IW-1:0]     c_idx,       // sample index (decimated index * DEC)
    output reg               c_kind,      // 0 hf, 1 lf
    output reg  signed [31:0] c_nh,
    output reg  signed [31:0] c_nl,
    output reg  signed [31:0] c_ne,
    output reg               busy,
    output reg               trig_lost    // trigger while busy (sticky)
);
`include "s1fe_cfg.vh"
    localparam integer MW = 512;          // window limit (>= B_CAND + 3 E_LF)
    localparam integer NP = 16;           // picks per window

    reg [9:0] loglut [0:1023];
    initial $readmemh("s1fe_log.hex", loglut);

    // previous selections and first undecided point, per kind
    reg [IW-1:0] dk [0:1];
    reg [IW-1:0] selp [0:1];
    reg          selv [0:1];

    // block state
    reg [IW-1:0] T, lo, lim;
    reg [9:0]    mlen;
    reg [IW-1:0] wsa;                     // C_KIND -> C_KIND2: window length (alive mask shift)
    reg [4:0]    knext;                   //   state after the mask
    reg          k;                       // kind being processed
    reg [MW-1:0] alive;
    reg signed [31:0] snh, snl, sne;

    reg [IW-1:0] pk_p [0:NP-1];
    reg [15:0]   pk_v [0:NP-1];
    reg [4:0]    npk;
    reg [NP-1:0] pk_used;

    // rows of this block, per kind, ascending
    reg [IW-1:0] rw_p [0:1][0:NP-1];
    reg [4:0]    nrw [0:1];
    reg [4:0]    ri0, ri1;
    reg [IW-1:0] last_emit;
    reg          have_last;

    // scan / kill
    reg [9:0]    j, jd, jd2;
    reg          rd_ok;                   // read issued last cycle
    reg          rd_ok2;                  // ... two cycles ago: rd_data is for jd2
    reg          ed;                      // C_SCANE drain phase (0: datum L-1, 1: datum L)
    reg [9:0]    lg_lq;                   // C_LOG3 -> C_LOG4: log table value
    reg signed [31:0] lg_nn;              //   noise floor >>> 10
    reg          lg_cs;                   //   p * DEC >= C_START
    reg [IW-1:0] mg_p;                    // C_MERGE -> C_MEMIT: row taken
    reg          mg_h;                    //   from the hf rows
    reg [IW-1:0] mh0, mh1;                // C_MERGE0 -> C_MERGE: head rows (timing)
    reg          mv0, mv1;                //   heads valid
    reg          have;
    reg [15:0]   bv;
    reg [9:0]    bj;
    reg [9:0]    z0, z1;                  // kill range, window-relative [z0, z1)

    // log of a F16 code
    reg [15:0]   lg_code;
    reg [5:0]    lg_p;
    reg [9:0]    lg_m;
    reg [9:0]    lg_q;
    reg          lg_zero;

    reg [4:0]    st;
    localparam C_IDLE = 5'd0, C_KIND = 5'd1, C_KILLP = 5'd2, C_SCAN = 5'd3, C_SCANE = 5'd4,
               C_KILL = 5'd5, C_SORT = 5'd6, C_LOG1 = 5'd7, C_LOG2 = 5'd8, C_LOG3 = 5'd9,
               C_NEXT = 5'd10, C_MERGE = 5'd11, C_DONE = 5'd12, C_PICK = 5'd13, C_SRUN = 5'd14,
               C_MEMIT = 5'd15, C_LOG4 = 5'd16, C_LOG0 = 5'd17, C_KIND2 = 5'd18, C_MERGE0 = 5'd19;

    wire [IW-1:0] E = k ? E_LF : E_HF;
    assign rd_addr = lo[9:0] + j;
    assign rd_kind = k;

    // final-pick search (C_SORT / C_SRUN): one pick entry per cycle
    reg [4:0]    sq;                      // entry being compared
    reg          shv;                     // a pick below lim found
    reg [4:0]    mi;                      // its entry
    reg [IW-1:0] mp;                      // its index
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st <= C_IDLE; busy <= 1'b0; c_valid <= 1'b0; trig_lost <= 1'b0;
            dk[0] <= 0; dk[1] <= 0; selv[0] <= 1'b0; selv[1] <= 1'b0;
            rd_ok <= 1'b0; rd_ok2 <= 1'b0; ed <= 1'b0;
        end else begin
            c_valid <= 1'b0;
            rd_ok2 <= rd_ok; jd2 <= jd;
            if (trig && st != C_IDLE) trig_lost <= 1'b1;
            case (st)
            C_IDLE: if (trig) begin
                T <= trig_t; snh <= nt_hf5; snl <= nt_lf5; sne <= nt_ec;
                k <= 1'b0; nrw[0] <= 0; nrw[1] <= 0; busy <= 1'b1;
                st <= C_KIND;
            end
            C_KIND: begin
                lim <= T - 3 * E_LF;            // same margin for both kinds (index order)
                lo  <= dk[k];
                if ($signed(T - 3 * E_LF) <= $signed(dk[k])) begin
                    st <= C_NEXT;
                end else begin
                    mlen  <= T - dk[k];
                    wsa   <= T - dk[k];             // alive mask in C_KIND2 (timing)
                    npk   <= 0;
                    st    <= C_KIND2;
                    // previous selection's kill range inside the window
                    if (selv[k] && $signed(selp[k] + E) > $signed(dk[k])) begin
                        z0 <= 10'd0;
                        z1 <= ($signed(selp[k] + E) < $signed(T)) ? (selp[k] + E - dk[k]) : (T - dk[k]);
                        knext <= C_KILLP;
                    end else begin
                        j <= 0; have <= 1'b0; knext <= C_SCAN;
                    end
                end
            end
            C_KIND2: begin
                alive <= ~({MW{1'b1}} << wsa);
                st    <= knext;
            end
            C_KILLP: begin
                if (z0 < z1) begin alive[z0] <= 1'b0; z0 <= z0 + 1'b1; end
                else begin j <= 0; have <= 1'b0; st <= C_SCAN; end
            end
            // ---- one greedy pick: scan the window for the largest live value
            C_SCAN: begin
                rd_ok <= 1'b1; jd <= j;
                if (rd_ok2 && alive[jd2] && (!have || rd_data > bv)) begin
                    have <= 1'b1; bv <= rd_data; bj <= jd2;
                end
                if (j == mlen - 1) st <= C_SCANE;
                j <= j + 1'b1;
            end
            C_SCANE: begin                  // fold in the last two samples (read latency 2)
                rd_ok <= 1'b0;
                if ((ed || rd_ok2) && alive[jd2] && (!have || rd_data > bv)) begin
                    have <= 1'b1; bv <= rd_data; bj <= jd2;
                end
                if (!ed) ed <= 1'b1;
                else begin ed <= 1'b0; st <= C_PICK; end
            end
            C_PICK: begin                   // record the pick, or no live point left
                if (!have) begin
                    pk_used <= 0; st <= C_SORT;
                end else begin
                    pk_p[npk] <= lo + bj; pk_v[npk] <= bv; npk <= npk + 1'b1;
                    z0 <= (bj > E) ? bj - E : 10'd0;
                    z1 <= (bj + E < mlen) ? bj + E : mlen;
                    st <= C_KILL;
                end
            end
            C_KILL: begin
                if (z0 < z1) begin alive[z0] <= 1'b0; z0 <= z0 + 1'b1; end
                else begin j <= 0; have <= 1'b0; st <= C_SCAN; end
            end
            // ---- final picks (p < lim), ascending
            // smallest unused pick below lim (first on ties): one entry per cycle,
            // npk + 1 cycles per pick (a single-cycle 16-entry loop was 76 logic levels)
            C_SORT: begin
                sq <= 5'd0; shv <= 1'b0; mi <= 5'd0; mp <= 0;
                st <= C_SRUN;
            end
            C_SRUN: begin
                if (sq < npk) begin
                    if (!pk_used[sq[3:0]] && $signed(pk_p[sq[3:0]]) < $signed(lim) && (!shv || pk_p[sq[3:0]] < mp)) begin
                        shv <= 1'b1; mi <= sq; mp <= pk_p[sq[3:0]];
                    end
                    sq <= sq + 1'b1;
                end else if (!shv) begin
                    dk[k] <= lim; st <= C_NEXT;
                end else begin
                    pk_used[mi[3:0]] <= 1'b1;
                    selp[k] <= mp; selv[k] <= 1'b1;
                    bj <= mi;
                    st <= C_LOG0;
                end
            end
            C_LOG0: begin                   // value of the pick (pk_v read from a register address)
                lg_code <= pk_v[bj[3:0]];
                st <= C_LOG1;
            end
            C_LOG1: begin : lg1
                reg [5:0] e; reg [9:0] mm; integer t;
                e = lg_code[15:10]; mm = lg_code[9:0];
                lg_zero <= (lg_code == 16'd0);
                if (e != 0) begin lg_p <= e + 6'd9; lg_m <= mm; end
                else begin
                    lg_p <= 0;
                    for (t = 0; t < 10; t = t + 1) if (mm[t]) lg_p <= t;
                end
                st <= C_LOG2;
            end
            C_LOG2: begin
                if (lg_code[15:10] == 0) lg_m <= (lg_code[9:0] << (10 - lg_p));
                st <= C_LOG3;
            end
            C_LOG3: begin : lg3              // table read and the other operands (timing)
                reg signed [31:0] nn;
                nn = k ? snl : snh;
                lg_lq <= loglut[lg_m];
                lg_nn <= nn >>> 10;
                lg_cs <= (pk_p[bj] * DEC >= C_START);
                st <= C_LOG4;
            end
            C_LOG4: begin : lg4
                reg signed [31:0] L;
                L  = lg_zero ? 32'sd0 : $signed({16'd0, lg_p, lg_lq});
                if (L - lg_nn >= L_CAND && lg_cs) begin
                    rw_p[k][nrw[k]] <= pk_p[bj];
                    nrw[k] <= nrw[k] + 1'b1;
                end
                st <= C_SORT;
            end
            C_NEXT: begin
                if (k == 1'b0) begin k <= 1'b1; st <= C_KIND; end
                else begin ri0 <= 0; ri1 <= 0; st <= C_MERGE0; end
            end
            // ---- merge hf / lf rows in index order (hf first, equal index once)
            C_MERGE0: begin                 // read the two head rows (registered, timing)
                mh0 <= rw_p[0][ri0]; mh1 <= rw_p[1][ri1];
                mv0 <= (ri0 < nrw[0]); mv1 <= (ri1 < nrw[1]);
                st <= C_MERGE;
            end
            C_MERGE: begin                  // take the next row (emitted in C_MEMIT)
                if (mv0 || mv1) begin : mg
                    reg takeh;
                    takeh = mv0 && (!mv1 || mh0 <= mh1);
                    if (takeh) ri0 <= ri0 + 1'b1; else ri1 <= ri1 + 1'b1;
                    mg_p <= takeh ? mh0 : mh1; mg_h <= takeh;
                    st <= C_MEMIT;
                end else begin
                    have_last <= 1'b0;
                    st <= C_DONE;
                end
            end
            C_MEMIT: begin
                if (!(have_last && mg_p == last_emit)) begin
                    c_valid <= 1'b1; c_idx <= mg_p * DEC; c_kind <= !mg_h;
                    c_nh <= snh; c_nl <= snl; c_ne <= sne;
                end
                last_emit <= mg_p; have_last <= 1'b1;
                st <= C_MERGE0;
            end
            C_DONE: begin busy <= 1'b0; st <= C_IDLE; end
            default: st <= C_IDLE;
            endcase
        end
    end
endmodule
