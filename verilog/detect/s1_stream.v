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
//  Timing: one 32x32 multiplier (single-cycle, registered accumulator),
//  about 600 cycles per frame (FRAME_DIV >= 700). The square root runs in
//  parallel (2 bits per cycle).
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
    reg [309:0] bqrow  [0:15];      // band*4 + ch
    reg [619:0] hilrow [0:11];      // env*4 + ch (env 0 hf, 1 mb, 2 tail)
    integer ii;
    initial begin
        for (ii = 0; ii < 16; ii = ii + 1) bqrow[ii]  = 310'd0;
        for (ii = 0; ii < 12; ii = ii + 1) hilrow[ii] = 620'd0;
    end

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
    localparam S_IDLE = 6'd0,  S_BQR  = 6'd1,  S_BQL  = 6'd2,  S_BQM  = 6'd3,  S_BQY  = 6'd4,
               S_BQW  = 6'd5,  S_HIR  = 6'd6,  S_HIL  = 6'd7,  S_HIM  = 6'd8,  S_HIY  = 6'd9,
               S_HIS1 = 6'd10, S_HIS2 = 6'd11, S_HIS3 = 6'd23, S_HIW  = 6'd12, S_SQW  = 6'd13, S_MA0  = 6'd14,
               S_MA1  = 6'd15, S_MA2  = 6'd16, S_TR0  = 6'd17, S_TR1  = 6'd18, S_TR2  = 6'd19,
               S_TR3  = 6'd20, S_Q    = 6'd21, S_OUT  = 6'd22;

    // ---------------------------------------------------------- datapath regs
    reg signed [23:0] xin [0:3];
    reg [309:0] wb;                 // working biquad row
    reg [619:0] wh;                 // working Hilbert row
    reg signed [30:0] bo [0:11];    // band outputs hf/mb/tail per channel: env*4+ch
    reg signed [63:0] acc;
    reg signed [31:0] u;            // current section input
    reg signed [31:0] yi;           // chain A output (I)
    reg [33:0] env [0:2];

    reg  [IW-1:0] n;
    reg  [1:0]  b, c, s;            // band / env, channel, section
    reg         chn;                // Hilbert chain (0 A, 1 B)
    reg  [1:0]  m;                  // MAC step within a section
    reg  [5:0]  st;

    // multiplier operands
    reg  signed [31:0] ma, mb;
    wire signed [63:0] prod = ma * mb;

    // row field access
    function signed [30:0] fld;
        input [619:0] row;
        input integer k;            // word index
        fld = row[k*31 +: 31];
    endfunction

    // sqrt unit: 2 bits per cycle
    reg        sq_busy;
    reg [63:0] sq_v, sq_res, sq_bit;
    reg [1:0]  sq_e;                // envelope the result belongs to
    reg [63:0] sq_in;
    reg        sq_start;
    reg [1:0]  sq_start_e;
    reg [63:0] r1, v1, b1, r2, v2, b2;
    always @* begin
        // iteration 1
        if (sq_v >= sq_res + sq_bit) begin v1 = sq_v - (sq_res + sq_bit); r1 = (sq_res >> 1) + sq_bit; end
        else begin v1 = sq_v; r1 = sq_res >> 1; end
        b1 = sq_bit >> 2;
        // iteration 2
        if (b1 != 0 && v1 >= r1 + b1) begin v2 = v1 - (r1 + b1); r2 = (r1 >> 1) + b1; end
        else if (b1 != 0) begin v2 = v1; r2 = r1 >> 1; end
        else begin v2 = v1; r2 = r1; end
        b2 = b1 >> 2;
    end
    reg        sq_done;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sq_busy <= 1'b0; sq_done <= 1'b0;
        end else begin
            sq_done <= 1'b0;
            if (sq_start) begin
                sq_busy <= 1'b1; sq_v <= sq_in; sq_res <= 64'd0; sq_bit <= 64'd1 << 62; sq_e <= sq_start_e;
            end else if (sq_busy) begin
                sq_v <= v2; sq_res <= r2; sq_bit <= b2;
                if (b1 == 0 || b2 == 0) begin
                    sq_busy <= 1'b0; sq_done <= 1'b1;
                end
            end
        end
    end
    // result: sq_res after the last step (registered); consumed on sq_done
    always @(posedge clk) begin
        if (st == S_IDLE && x_valid) begin
            env[0] <= 0; env[1] <= 0; env[2] <= 0;
        end else if (sq_done) begin
            env[sq_e] <= env[sq_e] + sq_res[33:0];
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



    // section operand selection (biquad): level s input history and level s+1 output history
    wire signed [30:0] bq_x2 = fld(wb, s*2 + 1);
    wire signed [30:0] bq_y1 = fld(wb, (s+1)*2);
    wire signed [30:0] bq_y2 = fld(wb, (s+1)*2 + 1);
    wire [5:0]         bq_ci = (b*4 + s)*3;
    // allpass: chain chn level s input h2, level s+1 output h2
    wire signed [30:0] ap_x2 = fld(wh, (chn*5 + s)*2 + 1);
    wire signed [30:0] ap_y2 = fld(wh, (chn*5 + s + 1)*2 + 1);

    wire signed [63:0] acc_r = (acc + 64'sd268435456) >>> 29;

    always @* begin
        ma = 32'sd0; mb = 32'sd0;
        case (st)
            S_BQM: case (m)
                2'd0: begin ma = bqc[bq_ci];     mb = u - bq_x2; end
                2'd1: begin ma = bqc[bq_ci + 1]; mb = bq_y1;     end
                default: begin ma = bqc[bq_ci + 2]; mb = bq_y2;  end
            endcase
            S_HIM:  begin ma = apc[chn*4 + s]; mb = u + ap_y2; end
            S_HIS2: begin ma = u;  mb = u;  end
            S_HIS3: begin ma = yi; mb = yi; end
            default: ;
        endcase
    end

    integer k;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st <= S_IDLE; n <= 0; fr_done <= 1'b0; busy <= 1'b0; sq_start <= 1'b0;
            s_hf <= 0; s_hf5 <= 0; s_lf5 <= 0; s_ec <= 0; s_bb <= 0;
            k_hf <= 0; k5 <= 0; k_ec <= W5 - W1; k10 <= 0;
            nt[0] <= 0; nt[1] <= 0; nt[2] <= 0; nt[3] <= 0;
        end else begin
            fr_done  <= 1'b0;
            sq_start <= 1'b0;
            case (st)
            S_IDLE: if (x_valid) begin
                xin[0] <= x_data[95:72]; xin[1] <= x_data[71:48];
                xin[2] <= x_data[47:24]; xin[3] <= x_data[23:0];
                b <= 0; c <= 0; busy <= 1'b1;
                st <= S_BQR;
            end
            // ---------------- band filters, one (band, channel) at a time
            S_BQR: begin wb <= bqrow[b*4 + c]; st <= S_BQL; end
            S_BQL: begin
                u <= {{3{xin[c][23]}}, xin[c], 5'd0};
                s <= 0; m <= 0; st <= S_BQM;
            end
            S_BQM: begin
                if (m == 0) acc <= prod; else acc <= acc - prod;
                if (m == 2) st <= S_BQY;
                m <= m + 1'b1;
            end
            S_BQY: begin
                // level s history shifts in u; next section input = y
                wb[(s*2+1)*31 +: 31] <= wb[(s*2)*31 +: 31];
                wb[(s*2)*31 +: 31]   <= u[30:0];
                u <= sat30(acc_r);
                m <= 0;
                if (s == 3) st <= S_BQW;
                else begin s <= s + 1'b1; st <= S_BQM; end
            end
            S_BQW: begin
                // level 4 (final output) history; write the row back
                bqrow[b*4 + c] <= {wb[278:248], u[30:0], wb[247:0]};
                if (b == 0) fr_raw[(3-c)*31 +: 31] <= u[30:0];
                else bo[(b-1)*4 + c] <= u[30:0];
                if (c == 3) begin
                    c <= 0;
                    if (b == 3) begin b <= 0; st <= S_HIR; end
                    else begin b <= b + 1'b1; st <= S_BQR; end
                end else begin c <= c + 1'b1; st <= S_BQR; end
            end
            // ---------------- Hilbert envelopes, one (env, channel) at a time
            S_HIR: begin wh <= hilrow[b*4 + c]; st <= S_HIL; end
            S_HIL: begin
                // chain A input = chain B level-0 h1 = band sample of the previous frame
                u <= {{1{wh[(5*2)*31 + 30]}}, wh[(5*2)*31 +: 31]};
                chn <= 1'b0; s <= 0; st <= S_HIM;
            end
            S_HIM: begin acc <= prod; st <= S_HIY; end
            S_HIY: begin
                wh[((chn*5 + s)*2 + 1)*31 +: 31] <= wh[((chn*5 + s)*2)*31 +: 31];
                wh[((chn*5 + s)*2)*31 +: 31]     <= u[30:0];
                u <= sat30(acc_r - ap_x2);
                if (s == 3) begin
                    // level 4 history of this chain gets the chain output next
                    if (chn == 1'b0) begin
                        chn <= 1'b1; s <= 0;
                        st  <= S_HIS1;          // (A output saved in S_HIS1)
                    end else begin
                        st <= S_HIS2;
                    end
                end else begin
                    s <= s + 1'b1; st <= S_HIM;
                end
            end
            S_HIS1: begin
                // u = chain A output: save it (I), store level-4 history, start chain B
                wh[((0*5 + 4)*2 + 1)*31 +: 31] <= wh[((0*5 + 4)*2)*31 +: 31];
                wh[((0*5 + 4)*2)*31 +: 31]     <= u[30:0];
                yi <= u;
                u  <= {bo[b*4 + c][30], bo[b*4 + c]};
                st <= S_HIM;
            end
            S_HIS2: begin
                // u = chain B output (Q); level-4 history
                wh[((1*5 + 4)*2 + 1)*31 +: 31] <= wh[((1*5 + 4)*2)*31 +: 31];
                wh[((1*5 + 4)*2)*31 +: 31]     <= u[30:0];
                acc <= prod;            // Q^2 (ma = mb = u)
                st  <= S_HIS3;
            end
            S_HIS3: begin
                acc <= acc + prod;      // + I^2 (ma = mb = yi)
                st  <= S_HIW;
            end
            S_HIW: begin
                if (!sq_busy && !sq_start) begin
                    sq_in <= acc; sq_start_e <= b; sq_start <= 1'b1;
                    hilrow[b*4 + c] <= wh;
                    if (c == 3) begin
                        c <= 0;
                        if (b == 2) begin b <= 0; st <= S_SQW; end
                        else begin b <= b + 1'b1; st <= S_HIR; end
                    end else begin c <= c + 1'b1; st <= S_HIR; end
                end
            end
            S_SQW: if (!sq_busy && !sq_start && !sq_done) begin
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
            S_TR1: begin lp <= msb48(lv); lm <= mant48(lv, msb48(lv)); st <= S_TR2; end
            S_TR2: begin lq <= loglut[lm]; st <= S_TR3; end
            S_TR3: begin : trk
                reg signed [31:0] lx;
                lx = (lv == 0) ? 32'sd0 : $signed({6'd0, lp, lq, 10'd0});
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
                lbb = (lv == 0) ? 32'sd0 : $signed({16'd0, lp, lq});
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
