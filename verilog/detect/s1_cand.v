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
    input  wire [15:0]       rd_data,     // F16, one cycle after rd_addr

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
    reg [9:0]    j, jd;
    reg          rd_ok;                   // read issued last cycle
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
               C_NEXT = 5'd10, C_MERGE = 5'd11, C_DONE = 5'd12;

    wire [IW-1:0] E = k ? E_LF : E_HF;
    assign rd_addr = lo[9:0] + j;
    assign rd_kind = k;

    integer q;
    reg [4:0] mi;
    reg [IW-1:0] mp;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st <= C_IDLE; busy <= 1'b0; c_valid <= 1'b0; trig_lost <= 1'b0;
            dk[0] <= 0; dk[1] <= 0; selv[0] <= 1'b0; selv[1] <= 1'b0;
            rd_ok <= 1'b0;
        end else begin
            c_valid <= 1'b0;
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
                    alive <= ~({MW{1'b1}} << (T - dk[k]));
                    npk   <= 0;
                    // previous selection's kill range inside the window
                    if (selv[k] && $signed(selp[k] + E) > $signed(dk[k])) begin
                        z0 <= 10'd0;
                        z1 <= ($signed(selp[k] + E) < $signed(T)) ? (selp[k] + E - dk[k]) : (T - dk[k]);
                        st <= C_KILLP;
                    end else begin
                        j <= 0; have <= 1'b0; st <= C_SCAN;
                    end
                end
            end
            C_KILLP: begin
                if (z0 < z1) begin alive[z0] <= 1'b0; z0 <= z0 + 1'b1; end
                else begin j <= 0; have <= 1'b0; st <= C_SCAN; end
            end
            // ---- one greedy pick: scan the window for the largest live value
            C_SCAN: begin
                rd_ok <= 1'b1; jd <= j;
                if (rd_ok && alive[jd] && (!have || rd_data > bv)) begin
                    have <= 1'b1; bv <= rd_data; bj <= jd;
                end
                if (j == mlen - 1) st <= C_SCANE;
                j <= j + 1'b1;
            end
            C_SCANE: begin
                rd_ok <= 1'b0;
                begin : last
                    reg h2; reg [15:0] v2; reg [9:0] j2;
                    h2 = have; v2 = bv; j2 = bj;
                    if (alive[jd] && (!have || rd_data > bv)) begin h2 = 1'b1; v2 = rd_data; j2 = jd; end
                    if (!h2) begin
                        pk_used <= 0; st <= C_SORT;
                    end else begin
                        pk_p[npk] <= lo + j2; pk_v[npk] <= v2; npk <= npk + 1'b1;
                        z0 <= (j2 > E) ? j2 - E : 10'd0;
                        z1 <= (j2 + E < mlen) ? j2 + E : mlen;
                        st <= C_KILL;
                    end
                end
            end
            C_KILL: begin
                if (z0 < z1) begin alive[z0] <= 1'b0; z0 <= z0 + 1'b1; end
                else begin j <= 0; have <= 1'b0; st <= C_SCAN; end
            end
            // ---- final picks (p < lim), ascending
            C_SORT: begin : srt
                reg hv;
                hv = 1'b0; mi = 0; mp = 0;
                for (q = 0; q < NP; q = q + 1)
                    if (q < npk && !pk_used[q] && $signed(pk_p[q]) < $signed(lim) && (!hv || pk_p[q] < mp)) begin
                        hv = 1'b1; mi = q; mp = pk_p[q];
                    end
                if (!hv) begin
                    dk[k] <= lim; st <= C_NEXT;
                end else begin
                    pk_used[mi] <= 1'b1;
                    selp[k] <= mp; selv[k] <= 1'b1;
                    lg_code <= pk_v[mi]; bj <= mi;
                    st <= C_LOG1;
                end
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
            C_LOG3: begin : lg3
                reg signed [31:0] L, nn;
                L  = lg_zero ? 32'sd0 : $signed({16'd0, lg_p, loglut[lg_m]});
                nn = k ? snl : snh;
                if (L - (nn >>> 10) >= L_CAND && pk_p[bj] * DEC >= C_START) begin
                    rw_p[k][nrw[k]] <= pk_p[bj];
                    nrw[k] <= nrw[k] + 1'b1;
                end
                st <= C_SORT;
            end
            C_NEXT: begin
                if (k == 1'b0) begin k <= 1'b1; st <= C_KIND; end
                else begin ri0 <= 0; ri1 <= 0; st <= C_MERGE; end
            end
            // ---- merge hf / lf rows in index order (hf first, equal index once)
            C_MERGE: begin
                if (ri0 < nrw[0] || ri1 < nrw[1]) begin : mg
                    reg takeh; reg [IW-1:0] p;
                    takeh = (ri0 < nrw[0]) && (ri1 >= nrw[1] || rw_p[0][ri0] <= rw_p[1][ri1]);
                    p = takeh ? rw_p[0][ri0] : rw_p[1][ri1];
                    if (takeh) ri0 <= ri0 + 1'b1; else ri1 <= ri1 + 1'b1;
                    if (!(have_last && p == last_emit)) begin
                        c_valid <= 1'b1; c_idx <= p * DEC; c_kind <= !takeh;
                        c_nh <= snh; c_nl <= snl; c_ne <= sne;
                    end
                    last_emit <= p; have_last <= 1'b1;
                end else begin
                    have_last <= 1'b0;
                    st <= C_DONE;
                end
            end
            C_DONE: begin busy <= 1'b0; st <= C_IDLE; end
            default: st <= C_IDLE;
            endcase
        end
    end
endmodule
