`timescale 1ns/1ps

// ============================================================
//  s1_stream.v
//  Stage-1 feature front end, stream part (once per 4-channel frame):
//  band filters -> Hilbert envelopes -> channel sum -> moving averages
//  -> noise-floor trackers -> quiet flag.
//
//  Spec: verilog/detect/readme.md (blocks F3, F4); bit-true model:
//  s1fe_model.py (_stream). Follows python/gs_det_events.py.
//
//  Per frame, for every channel c:
//    v = x[c] << 5                              (s24 in, saturation +-2^30)
//    4 bands (bb 20-15000, hf 1-4k, mb 150-1000, tail 50-4000 Hz), each a
//    cascade of 4 resonator sections (Q3.29):
//        y = sat30( (g*(u - x2) - a1*y1 - a2*y2 + 2^28) >>> 29 )
//    The bb output is the raw broadband sample (rise time, s1_feat).
//    hf, mb, tail: Hilbert phase splitter, two chains of 4 allpass sections
//    in z^-2 (chain A fed with the band sample delayed by one):
//        y = sat30( ((c*(w + y2) + 2^28) >>> 29) - x2 )
//    magnitude floor(sqrt(I^2 + Q^2)), summed over the 4 channels.
//  Moving sums (not divided; every feature is a ratio):
//    hf  = sum_{W_HF} e_hf      hf5 = sum_{W5} hf
//    lf5 = sum_{W5}   e_mb      ec  = sum_{W1} e_mb      bb = sum_{W10} e_tail
//  Noise trackers (median of L = log2 in 2^-10 octave), state in 2^-20 octave,
//  for hf5, lf5, ec, bb: start at frame N_INIT, step STEP_FAST until N_FAST,
//  then STEP_SLOW, towards L << 10. quiet = n >= N_INIT and
//  L(bb) < (N_bb >>> 10) + L_QUIET.
//
//  Filter / allpass histories: the input history of section s+1 equals the
//  output history of section s, so a (band, channel) keeps 5 levels x {h1, h2}
//  (31 bit each) in one 310-bit row; a Hilbert (band, channel) keeps 2 chains
//  x 5 levels in a 620-bit row. Chain A's input u[n-1] is chain B's level-0 h1.
//
//  Timing (v3): one 32x32 multiplier, pipelined (operands, product and
//  result each registered), with the 4 channels of a band / envelope
//  interleaved so that a channel's dependent steps are 4 cycles apart.
//  Per band: load 4 rows, 4 sections x 3 products x 4 channels, store;
//  per envelope: load, 2 chains x 4 allpass x 4 channels, Q^2 and I^2 x 4,
//  store. Four square-root units (one per channel, 1 bit per cycle) run in
//  parallel. About 440 cycles per frame.
// ============================================================
module s1_stream #(
    parameter integer IW = 40
)(
    input  wire              clk,
    input  wire              rst_n,
    input  wire              x_valid,
    input  wire [95:0]       x_data,       // {ch0, ch1, ch2, ch3}, s24 each

    output reg               fr_done,      // 1-cycle: outputs below valid
    output reg  [IW-1:0]     fr_n,         // frame index
    output reg  [47:0]       fr_hf,
    output reg  [47:0]       fr_hf5,
    output reg  [47:0]       fr_lf5,
    output reg  [47:0]       fr_ec,
    output reg  [47:0]       fr_bb,
    output reg  [123:0]      fr_raw,       // {ch0..ch3} broadband, s31 each
    output reg  signed [31:0] fr_nt0,      // trackers after this frame: hf5
    output reg  signed [31:0] fr_nt1,      // lf5
    output reg  signed [31:0] fr_nt2,      // ec
    output reg  signed [31:0] fr_nt3,      // bb
    output reg               fr_q,         // quiet flag
    output reg               busy
);
`include "s1fe_cfg.vh"

    localparam signed [31:0] SATP = 32'sd1073741823;     //  2^30 - 1
    localparam signed [31:0] SATN = -32'sd1073741824;    // -2^30

    // ---------------------------------------------------------- coefficients
    reg signed [31:0] bqc [0:47];   // (band*4 + sec)*3 + {g, a1, a2}
    reg signed [31:0] apc [0:7];    // chain A 0..3, chain B 4..7
    initial begin
        $readmemh(BQ_HEX, bqc);
        $readmemh("s1fe_ap.hex", apc);
    end

    // ---------------------------------------------------------- log2 ROM
    reg [9:0] loglut [0:1023];
    initial $readmemh("s1fe_log.hex", loglut);

    function [5:0] msb48;            // index of the highest set bit (0 for 0)
        input [47:0] v;
        integer i;
        begin
            msb48 = 0;
            for (i = 0; i < 48; i = i + 1)
                if (v[i]) msb48 = i;
        end
    endfunction

    function [9:0] mant48;
        input [47:0] v;
        input [5:0]  p;
        reg   [47:0] t;
        begin
            if (p < 10) t = v << (10 - p);
            else        t = v >> (p - 10);
            mant48 = t[9:0];
        end
    endfunction

    function signed [31:0] sat30;
        input signed [63:0] v;
        if (v > $signed({{32{1'b0}}, SATP}))      sat30 = SATP;
        else if (v < $signed({{32{1'b1}}, SATN})) sat30 = SATN;
        else                                      sat30 = v[31:0];
    endfunction

    // ---------------------------------------------------------- state memories
    // MLAB memories, one row per (band, channel) / (envelope, channel), read and
    // written one row per cycle. Zeroed by the sequencer after reset (S_CLR), so
    // no power-up content is needed.
    (* ramstyle = "MLAB, no_rw_check" *) reg [309:0] bqrow  [0:15];      // band*4 + ch
    (* ramstyle = "MLAB, no_rw_check" *) reg [619:0] hilrow [0:11];      // env*4 + ch (env 0 hf, 1 mb, 2 tail)
    integer ii;

    // moving-sum histories (zero at power-up)
    reg [33:0] h_hf  [0:W_HF-1];
    reg [37:0] h_hf5 [0:W5-1];
    reg [33:0] h_mb  [0:W5-1];      // e_mb history; lf5 uses n-W5, ec uses n-W1
    reg [33:0] h_bb  [0:W10-1];
    initial begin
        for (ii = 0; ii < W_HF; ii = ii + 1) h_hf[ii]  = 0;
        for (ii = 0; ii < W5;   ii = ii + 1) h_hf5[ii] = 0;
        for (ii = 0; ii < W5;   ii = ii + 1) h_mb[ii]  = 0;
        for (ii = 0; ii < W10;  ii = ii + 1) h_bb[ii]  = 0;
    end

    // ---------------------------------------------------------- FSM states
    localparam S_IDLE = 5'd0,  S_BL  = 5'd1,  S_BQ  = 5'd2,  S_BD  = 5'd3,  S_BS  = 5'd4,
               S_HL   = 5'd5,  S_HA  = 5'd6,  S_HQ  = 5'd7,  S_HD  = 5'd8,  S_HS  = 5'd9,
               S_SQW  = 5'd10, S_MA0 = 5'd11, S_MA1 = 5'd12, S_MA2 = 5'd13, S_TR0 = 5'd14,
               S_TR1  = 5'd15, S_TR2 = 5'd16, S_TR3 = 5'd17, S_Q   = 5'd18, S_OUT = 5'd19,
               S_CLR  = 5'd20, S_TR1B = 5'd21;

    // ---------------------------------------------------------- datapath regs
    reg signed [23:0] xin [0:3];
    reg [619:0] W [0:3];            // working rows, one per channel (biquad: [309:0])
    reg signed [30:0] bo [0:11];    // band outputs hf/mb/tail per channel: env*4+ch
    reg signed [63:0] acc [0:3];    // per-channel accumulator
    reg signed [31:0] u  [0:3];     // per-channel section output (next section input)
    reg signed [31:0] yi [0:3];     // per-channel chain A output (I)
    reg [33:0] env [0:2];

    reg  [IW-1:0] n;
    reg  [1:0]  b;                  // band / env
    reg  [1:0]  c, s, m, lc, dcnt;  // issue: channel, section, MAC step (0 a1, 1 a2, 2 g); load/store; drain
    reg         chn;                // Hilbert chain (0 A, 1 B)
    reg         sqp, hq_go;         // S_HQ: 0 Q^2, 1 I^2; sqrt units checked idle
    reg  [4:0]  st;
    reg  [3:0]  clr;                // S_CLR: row being zeroed
    reg         xp_v;               // a frame arrived during S_CLR (taken in S_IDLE)
    reg  [95:0] xp_d;
    wire        x_take = x_valid || xp_v;
    wire [95:0] x_in   = xp_v ? xp_d : x_data;

    // row field access
    function signed [30:0] fld;
        input [619:0] row;
        input integer k;            // word index
        fld = row[k*31 +: 31];
    endfunction

    // ---------------------------------------------------------- pipelined MAC
    // The 4 channels go through one 32x32 multiplier in turn, so a channel's
    // next dependent step is issued 4 cycles after the previous one and the
    // pipeline latency is hidden:
    //   issue (stage A): operands selected from the working row, registered
    //   stage B:        add / subtract the section input, registered (ma1, mb1)
    //   stage C:        product (registered)
    //   stage D:        accumulate / round / saturate / history update
    // (stage D of a step is 3 cycles after its issue, so its result is visible
    //  exactly when the same channel's next step is issued)
    // Biquad section: a1*y1, a2*y2 first (they do not need the section input),
    // then g*(w - x2); acc starts at 2^28 (the rounding constant), so
    //   y = sat30(acc >>> 29) = sat30((g(w - x2) - a1 y1 - a2 y2 + 2^28) >>> 29).
    // Allpass: y = sat30((c(w + y2) + 2^28 - x2 * 2^29) >>> 29), which equals
    //   sat30(((c(w + y2) + 2^28) >>> 29) - x2) exactly (no overflow).
    localparam [2:0] K_P1 = 3'd0, K_P2 = 3'd1, K_P0 = 3'd2, K_AP = 3'd3, K_SQQ = 3'd4, K_SQI = 3'd5;

    // issue-stage operation (from the sequencer)
    reg        iv;
    reg [2:0]  ik;
    always @* begin
        iv = 1'b0; ik = K_P1;
        case (st)
            S_BQ: begin iv = 1'b1; ik = (m == 2'd0) ? K_P1 : (m == 2'd1) ? K_P2 : K_P0; end
            S_HA: begin iv = 1'b1; ik = K_AP; end
            S_HQ: begin iv = hq_go; ik = sqp ? K_SQI : K_SQQ; end
            default: ;
        endcase
    end

    wire [619:0]       Wi    = W[c];
    wire [4:0]         lvi   = chn * 5 + s;                       // allpass level
    wire [5:0]         bq_ci = (b*4 + s)*3;
    // section input w: first section from the band / chain input, else the previous output
    reg  signed [31:0] w_in;
    always @* begin
        if (s != 2'd0)          w_in = u[c];
        else if (st == S_BQ)    w_in = {{3{xin[c][23]}}, xin[c], 5'd0};
        else if (chn == 1'b0)   w_in = {Wi[(5*2)*31 + 30], fld(Wi, 5*2)};     // chain A: band sample n-1
        else                    w_in = {bo[b*4 + c][30], bo[b*4 + c]};       // chain B: band sample n
    end
    // issue stage: select the operands only (no arithmetic), registered (stage A)
    reg  signed [31:0] sel_c, sel_f;          // coefficient, history field to add / subtract or multiply
    reg  signed [30:0] sel_x;                 // x2 field (biquad g-step, allpass)
    always @* begin
        sel_x = fld(Wi, (ik == K_AP) ? lvi*2 + 1 : s*2 + 1);
        case (ik)
            K_P1:    begin sel_c = bqc[bq_ci + 1]; sel_f = fld(Wi, (s+1)*2);       end
            K_P2:    begin sel_c = bqc[bq_ci + 2]; sel_f = fld(Wi, (s+1)*2 + 1);   end
            K_P0:    begin sel_c = bqc[bq_ci];     sel_f = 32'sd0;                 end
            K_AP:    begin sel_c = apc[chn*4 + s]; sel_f = fld(Wi, (lvi+1)*2 + 1); end
            K_SQQ:   begin sel_c = u[c];           sel_f = u[c];                   end
            default: begin sel_c = yi[c];          sel_f = yi[c];                  end
        endcase
    end
    reg               vA;
    reg [2:0]         kA;
    reg [1:0]         cA, sA;
    reg               hA;
    reg signed [31:0] cfA, ffA, wA;
    reg signed [30:0] xA;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) vA <= 1'b0;
        else        vA <= iv;
    end
    always @(posedge clk) begin
        kA <= ik; cA <= c; sA <= s; hA <= chn; cfA <= sel_c; ffA <= sel_f; wA <= w_in; xA <= sel_x;
    end
    // stage B: multiplier operands
    reg  signed [31:0] oa, ob;
    always @* begin
        oa = cfA;
        case (kA)
            K_P0:    ob = wA - xA;
            K_AP:    ob = wA + ffA;
            default: ob = ffA;
        endcase
    end

    // stage 1
    reg               v1;
    reg [2:0]         k1;
    reg [1:0]         c1, s1;
    reg               h1;
    reg signed [31:0] ma1, mb1, w1;
    reg signed [30:0] x2_1;
    // stage 2: one-hot history write enables per (row, level), decoded in stage 1:
    // A = shift in the section input w at level L, B = shift in the output y at L + 1
    reg  [39:0]       weA2, weB2;
    reg  [39:0]       weA1n, weB1n;
    integer wr, wl;
    always @* begin : wedec
        reg [3:0] lev; reg wr1;
        lev = (k1 == K_AP) ? h1 * 5 + s1 : {2'b00, s1};
        wr1 = v1 && (k1 == K_P0 || k1 == K_AP);
        for (wr = 0; wr < 4; wr = wr + 1)
            for (wl = 0; wl < 10; wl = wl + 1) begin
                weA1n[wr*10 + wl] = wr1 && (c1 == wr) && (lev == wl);
                weB1n[wr*10 + wl] = wr1 && (c1 == wr) && (s1 == 2'd3) && (lev + 4'd1 == wl);
            end
    end
    reg               v2;
    reg [2:0]         k2;
    reg [1:0]         c2, s2;
    reg               h2;
    reg signed [31:0] w2;
    reg signed [63:0] p2, kx2;      // product; x2 * 2^29 - 2^28 (allpass)
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin v1 <= 1'b0; v2 <= 1'b0; end
        else begin v1 <= vA; v2 <= v1; end
    end
    always @(posedge clk) begin
        k1 <= kA; c1 <= cA; s1 <= sA; h1 <= hA; ma1 <= oa; mb1 <= ob; w1 <= wA;
        x2_1 <= xA;
        k2 <= k1; c2 <= c1; s2 <= s1; h2 <= h1; w2 <= w1;
        weA2 <= weA1n; weB2 <= weB1n;
        p2  <= ma1 * mb1;
        kx2 <= ({{33{x2_1[30]}}, x2_1} <<< 29) - 64'sd268435456;
    end

    // stage-2 results
    wire signed [63:0] t_bq = acc[c2] + p2;
    wire signed [63:0] t_ap = p2 - kx2;
    wire signed [31:0] y2 = sat30((k2 == K_AP ? t_ap : t_bq) >>> 29);

    // ---------------------------------------------------------- square roots
    // one unit per channel, 1 result bit per cycle (s1_sqrt, 32 cycles); a unit
    // is idle again long before its channel's next envelope.
    reg  [3:0]  sq_st;              // start pulses
    reg  [63:0] sq_in [0:3];
    wire [3:0]  sq_busy, sq_done;
    wire [33:0] sq_res [0:3];
    wire [1:0]  sq_e [0:3];
    genvar gi;
    generate for (gi = 0; gi < 4; gi = gi + 1) begin : g_sq
        s1_sqrt u_sq (.clk(clk), .rst_n(rst_n), .start(sq_st[gi]), .din(sq_in[gi]), .tag(b),
                      .busy(sq_busy[gi]), .done(sq_done[gi]), .res(sq_res[gi]), .tag_o(sq_e[gi]));
    end endgenerate
    // results registered once before the sums (timing)
    reg  [3:0]  sq_dq;
    reg  [33:0] sq_rq [0:3];
    reg  [1:0]  sq_eq [0:3];
    integer qi;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) sq_dq <= 4'd0;
        else        sq_dq <= sq_done;
    end
    always @(posedge clk)
        for (qi = 0; qi < 4; qi = qi + 1) begin sq_rq[qi] <= sq_res[qi]; sq_eq[qi] <= sq_e[qi]; end
    wire sq_idle = !(|sq_busy) && !(|sq_st) && !(|sq_done) && !(|sq_dq);
    // envelope sums (order-independent): every finishing unit is added
    integer ei;
    always @(posedge clk) begin
        if (st == S_IDLE && x_take) begin
            env[0] <= 0; env[1] <= 0; env[2] <= 0;
        end else begin
            for (ei = 0; ei < 3; ei = ei + 1)
                env[ei] <= env[ei] + ((sq_dq[0] && sq_eq[0] == ei) ? sq_rq[0] : 34'd0)
                                   + ((sq_dq[1] && sq_eq[1] == ei) ? sq_rq[1] : 34'd0)
                                   + ((sq_dq[2] && sq_eq[2] == ei) ? sq_rq[2] : 34'd0)
                                   + ((sq_dq[3] && sq_eq[3] == ei) ? sq_rq[3] : 34'd0);
        end
    end

    // moving-sum state
    reg [37:0] s_hf;
    reg [47:0] s_hf5;
    reg [47:0] s_lf5, s_ec, s_bb;
    reg [9:0]  k_hf;
    reg [9:0]  k5, k_ec, k10;
    reg [33:0] o_hf, o_mb5, o_mbec, o_bb;
    reg [37:0] o_hf5;

    // trackers
    reg signed [31:0] nt [0:3];
    reg [47:0] lv;                 // value being logged
    reg [5:0]  lp;
    reg [9:0]  lm;
    reg [9:0]  lq;
    reg [1:0]  ti;
    reg        lz;                 // lv == 0

    // row memory read data / load control (used by stage 2 below)
    reg  [309:0] bq_rd;
    reg  [619:0] hl_rd;
    reg          ld_b, ld_h;
    reg  [1:0]   ld_c;

    // ---------------------------------------------------------- stage 2 (MAC results)
    always @(posedge clk) begin
        sq_st <= 4'd0;
        if (v2) begin
            case (k2)
                K_P1: acc[c2] <= 64'sd268435456 - p2;
                K_P2: acc[c2] <= acc[c2] - p2;
                K_P0: begin                 // (history shifts: weA2 / weB2 below)
                    u[c2] <= y2;
                    if (s2 == 2'd3) begin
                        if (b == 2'd0) fr_raw[(3-c2)*31 +: 31] <= y2[30:0];
                        else           bo[(b-1)*4 + c2] <= y2[30:0];
                    end
                end
                K_AP: begin
                    u[c2] <= y2;
                    if (s2 == 2'd3 && h2 == 1'b0) yi[c2] <= y2;
                end
                K_SQQ: acc[c2] <= p2;                                       // Q^2
                default: begin                                              // + I^2 -> sqrt
                    sq_in[c2] <= acc[c2] + p2;
                    sq_st[c2] <= 1'b1;
                end
            endcase
        end
        // history shifts: level l gets h2 <= h1, h1 <= w (A) or y (B)
        for (wr = 0; wr < 4; wr = wr + 1)
            for (wl = 0; wl < 10; wl = wl + 1) begin
                if (weA2[wr*10 + wl]) begin
                    W[wr][(wl*2 + 1)*31 +: 31] <= W[wr][(wl*2)*31 +: 31];
                    W[wr][(wl*2)*31 +: 31]     <= w2[30:0];
                end
                if (weB2[wr*10 + wl]) begin
                    W[wr][(wl*2 + 1)*31 +: 31] <= W[wr][(wl*2)*31 +: 31];
                    W[wr][(wl*2)*31 +: 31]     <= y2[30:0];
                end
            end
        // row load (data one cycle after the address)
        if (ld_b) W[ld_c] <= {310'd0, bq_rd};
        if (ld_h) W[ld_c] <= hl_rd;
    end

    // ---------------------------------------------------------- row memories
    wire [3:0]   row_a = b*4 + lc;
    wire         bq_we = (st == S_CLR) || (st == S_BS);
    wire         hl_we = (st == S_CLR && clr < 4'd12) || (st == S_HS);
    wire [3:0]   wr_a  = (st == S_CLR) ? clr : row_a;
    always @(posedge clk) begin
        if (bq_we) bqrow[wr_a]  <= (st == S_CLR) ? 310'd0 : W[lc][309:0];
        if (hl_we) hilrow[wr_a] <= (st == S_CLR) ? 620'd0 : W[lc];
        bq_rd <= bqrow[row_a];
        hl_rd <= hilrow[row_a];
        ld_b  <= (st == S_BL);
        ld_h  <= (st == S_HL);
        ld_c  <= lc;
    end

    // ---------------------------------------------------------- sequencer
    integer k;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st <= S_CLR; clr <= 4'd0; xp_v <= 1'b0; n <= 0; fr_done <= 1'b0; busy <= 1'b0;
            b <= 0; c <= 0; s <= 0; m <= 0; lc <= 0; dcnt <= 0; chn <= 1'b0; sqp <= 1'b0; hq_go <= 1'b0;
            s_hf <= 0; s_hf5 <= 0; s_lf5 <= 0; s_ec <= 0; s_bb <= 0;
            k_hf <= 0; k5 <= 0; k_ec <= W5 - W1; k10 <= 0;
            nt[0] <= 0; nt[1] <= 0; nt[2] <= 0; nt[3] <= 0;
        end else begin
            fr_done  <= 1'b0;
            case (st)
            S_CLR: begin                    // zero the row memories after reset
                if (x_valid) begin xp_v <= 1'b1; xp_d <= x_data; end
                clr <= clr + 1'b1;
                if (clr == 4'd15) st <= S_IDLE;
            end
            S_IDLE: if (x_take) begin
                xin[0] <= x_in[95:72]; xin[1] <= x_in[71:48];
                xin[2] <= x_in[47:24]; xin[3] <= x_in[23:0];
                xp_v <= 1'b0;
                b <= 0; lc <= 0; busy <= 1'b1;
                st <= S_BL;
            end
            // ---------------- band filters: 4 channels interleaved per band
            S_BL: begin
                lc <= lc + 1'b1;
                if (lc == 2'd3) begin c <= 0; s <= 0; m <= 0; st <= S_BQ; end
            end
            S_BQ: begin                     // section s, step m, channel c
                c <= c + 1'b1;
                if (c == 2'd3) begin
                    m <= (m == 2'd2) ? 2'd0 : m + 1'b1;
                    if (m == 2'd2) begin
                        s <= s + 1'b1;
                        if (s == 2'd3) begin dcnt <= 0; st <= S_BD; end
                    end
                end
            end
            S_BD: begin                     // pipeline drain (3 cycles)
                dcnt <= dcnt + 1'b1;
                if (dcnt == 2'd2) begin lc <= 0; st <= S_BS; end
            end
            S_BS: begin
                lc <= lc + 1'b1;
                if (lc == 2'd3) begin
                    if (b == 2'd3) begin b <= 0; st <= S_HL; end
                    else begin b <= b + 1'b1; st <= S_BL; end
                end
            end
            // ---------------- Hilbert envelopes: 4 channels interleaved per envelope
            S_HL: begin
                lc <= lc + 1'b1;
                if (lc == 2'd3) begin c <= 0; s <= 0; chn <= 1'b0; st <= S_HA; end
            end
            S_HA: begin                     // chain chn, section s, channel c
                c <= c + 1'b1;
                if (c == 2'd3) begin
                    s <= s + 1'b1;
                    if (s == 2'd3) begin
                        chn <= !chn;
                        if (chn) begin c <= 0; sqp <= 1'b0; hq_go <= 1'b0; st <= S_HQ; end
                    end
                end
            end
            S_HQ: begin                     // Q^2 then I^2 per channel -> sqrt
                if (!hq_go) begin
                    if (sq_idle) hq_go <= 1'b1;
                end else begin
                    c <= c + 1'b1;
                    if (c == 2'd3) begin
                        sqp <= !sqp;
                        if (sqp) begin hq_go <= 1'b0; dcnt <= 0; st <= S_HD; end
                    end
                end
            end
            S_HD: begin
                dcnt <= dcnt + 1'b1;
                if (dcnt == 2'd2) begin lc <= 0; st <= S_HS; end
            end
            S_HS: begin
                lc <= lc + 1'b1;
                if (lc == 2'd3) begin
                    if (b == 2'd2) begin b <= 0; st <= S_SQW; end
                    else begin b <= b + 1'b1; st <= S_HL; end
                end
            end
            S_SQW: if (sq_idle) begin
                st <= S_MA0;
            end
            // ---------------- moving sums
            S_MA0: begin
                o_hf   <= h_hf[k_hf];
                o_hf5  <= h_hf5[k5];
                o_mb5  <= h_mb[k5];
                o_mbec <= h_mb[k_ec];
                o_bb   <= h_bb[k10];
                st <= S_MA1;
            end
            S_MA1: begin
                s_hf <= s_hf + env[0] - o_hf;
                h_hf[k_hf] <= env[0];
                s_lf5 <= s_lf5 + env[1] - o_mb5;
                s_ec  <= s_ec + env[1] - o_mbec;
                h_mb[k5] <= env[1];
                s_bb <= s_bb + env[2] - o_bb;
                h_bb[k10] <= env[2];
                st <= S_MA2;
            end
            S_MA2: begin
                s_hf5 <= s_hf5 + s_hf - o_hf5;
                h_hf5[k5] <= s_hf;
                k_hf <= (k_hf == W_HF-1) ? 10'd0 : k_hf + 1'b1;
                k5   <= (k5   == W5-1)   ? 10'd0 : k5 + 1'b1;
                k_ec <= (k_ec == W5-1)   ? 10'd0 : k_ec + 1'b1;
                k10  <= (k10  == W10-1)  ? 10'd0 : k10 + 1'b1;
                ti <= 0;
                st <= S_TR0;
            end
            // ---------------- trackers (one per pass: log, then update)
            S_TR0: begin
                case (ti)
                    2'd0: lv <= s_hf5;
                    2'd1: lv <= s_lf5;
                    2'd2: lv <= s_ec;
                    default: lv <= s_bb;
                endcase
                st <= S_TR1;
            end
            S_TR1: begin lp <= msb48(lv); lz <= (lv == 48'd0); st <= S_TR1B; end
            S_TR1B: begin lm <= mant48(lv, lp); st <= S_TR2; end
            S_TR2: begin lq <= loglut[lm]; st <= S_TR3; end
            S_TR3: begin : trk
                reg signed [31:0] lx;
                lx = lz ? 32'sd0 : $signed({6'd0, lp, lq, 10'd0});
                if (n == N_INIT) nt[ti] <= lx;
                else if (n > N_INIT) begin
                    if (lx > nt[ti])      nt[ti] <= nt[ti] + ((n < N_FAST) ? STEP_FAST : STEP_SLOW);
                    else if (lx < nt[ti]) nt[ti] <= nt[ti] - ((n < N_FAST) ? STEP_FAST : STEP_SLOW);
                end
                if (ti == 3) st <= S_Q;
                else begin ti <= ti + 1'b1; st <= S_TR0; end
            end
            S_Q: begin : qq
                reg signed [31:0] lbb;
                lbb = lz ? 32'sd0 : $signed({16'd0, lp, lq});
                fr_q   <= (n >= N_INIT) && (lbb < (nt[3] >>> 10) + L_QUIET);
                fr_n   <= n;
                fr_hf  <= {10'd0, s_hf};
                fr_hf5 <= s_hf5;
                fr_lf5 <= s_lf5;
                fr_ec  <= s_ec;
                fr_bb  <= s_bb;
                fr_nt0 <= nt[0]; fr_nt1 <= nt[1]; fr_nt2 <= nt[2]; fr_nt3 <= nt[3];
                st <= S_OUT;
            end
            S_OUT: begin
                fr_done <= 1'b1;
                n <= n + 1'b1;
                busy <= 1'b0;
                st <= S_IDLE;
            end
            default: st <= S_IDLE;
            endcase
        end
    end
endmodule

// ============================================================
//  s1_sqrt: floor(sqrt(din)), one result bit per cycle (32 cycles).
//  Classic digit-by-digit method; res and bit never overlap, so
//  res + bit = res | bit and only the subtraction needs a carry chain.
//  done pulses one cycle after the last step, with res and tag_o valid.
// ============================================================
module s1_sqrt (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        start,
    input  wire [63:0] din,
    input  wire [1:0]  tag,
    output reg         busy,
    output reg         done,
    output wire [33:0] res,
    output reg  [1:0]  tag_o
);
    reg [63:0] v, r, bt;
    wire [63:0] t = r | bt;
    wire [64:0] d = {1'b0, v} - {1'b0, t};
    assign res = r[33:0];
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            busy <= 1'b0; done <= 1'b0;
        end else begin
            done <= 1'b0;
            if (start) begin
                busy <= 1'b1; v <= din; r <= 64'd0; bt <= 64'd1 << 62; tag_o <= tag;
            end else if (busy) begin
                if (!d[64]) begin v <= d[63:0]; r <= (r >> 1) | bt; end
                else        r <= r >> 1;
                bt <= bt >> 2;
                if (bt[0]) begin busy <= 1'b0; done <= 1'b1; end
            end
        end
    end
endmodule
