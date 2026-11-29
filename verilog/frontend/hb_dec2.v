`timescale 1ns/1ps

// ============================================================
//  hb_dec2.v
//  /2 half-band decimator for the Stage-1 detector (s1fe): 100 kHz -> 50 kHz.
//
//  Why: s1fe at 50 kHz needs half the ring memory of the 100 kHz build
//  (rings 2^13 instead of 2^14 for the same 164 ms), about 130 M10K less.
//  The correlation engine keeps the 100 kHz SW ring and the 20 kHz MB ring.
//
//  Filter: 23-tap linear-phase half-band (Parks-McClellan, pass 0-15 kHz,
//  stop 35-50 kHz at 100 kHz), Q17, DC gain exactly 1:
//    passband ripple 0.0014 dB, stopband <= -77 dB.
//  Non-zero taps: centre 65536, offsets +-1 40780, +-3 -11286, +-5 4602,
//  +-7 -1765, +-9 539, +-11 -102 (the even offsets are zero).
//  The s1fe bands stop at 15 kHz, so aliases of 25-35 kHz land outside them.
//
//  Output (s1fe input format, {ch0..ch3} s24, = x << 8 at DC):
//      z[m] = sat24( (sum_{k=0..22} h[k] * x16[2m + 11 - k] + 2^8) >>> 9 )
//  x16 = x_data channel [15:0] (|x| < 2^15, as s1fe used before), x16[n] = 0
//  for n < 0 (history cleared at reset). z[m] is centred on input sample 2m:
//  an s1fe index i (z samples from the first) is input sample 2i, so the
//  filter delay is already removed. z[m] is produced after input 2m + 11
//  arrives (input count odd and >= 11).
//
//  Timing: one 17 x 18 multiplier, channels in sequence, one symmetric tap
//  pair per step, 4 cycles per step (select, pre-add, multiply, accumulate):
//  4 ch x 6 pairs x 4 + 3 = 99 cycles per output. The history must not
//  shift meanwhile: inputs arrive every FRAME_DIV >= 600 cycles.
// ============================================================
module hb_dec2 (
    input  wire          clk,
    input  wire          rst_n,

    input  wire          x_valid,
    input  wire [71:0]   x_data,         // {ch0..ch3} s18

    output reg           z_valid,
    output reg  [95:0]   z_data          // {ch0..ch3} s24, 50 kHz
);
    localparam integer NT = 23;
    localparam integer C  = 11;          // centre tap

    // tap-pair coefficients, offsets 1, 3, ..., 11 from the centre
    function signed [17:0] coef;
        input [2:0] j;
        case (j)
            3'd0: coef =  18'sd40780;
            3'd1: coef = -18'sd11286;
            3'd2: coef =  18'sd4602;
            3'd3: coef = -18'sd1765;
            3'd4: coef =  18'sd539;
            default: coef = -18'sd102;
        endcase
    endfunction

    // history, newest at h[c][0]: h[c][k] = x16[n - k]
    reg signed [15:0] h [0:3][0:NT-1];
    reg [4:0]  ncnt;                     // inputs seen, saturates at 16 (only ">= 11" matters)
    reg        odd;                      // index of the next input is odd
    integer c, k;

    // MAC sequencer
    reg        run;
    reg [1:0]  ph;                       // step phase: 0 select, 1 pre-add, 2 multiply, 3 accumulate
    reg [1:0]  ch;
    reg [2:0]  j;
    reg        last;                     // the step in flight is the last pair of the channel
    reg signed [15:0] ra, rb;
    reg signed [17:0] rc;
    reg signed [16:0] sum;
    reg signed [17:0] rcs;
    reg signed [34:0] prod;
    reg signed [39:0] acc;
    reg        rnd;                      // channel sum ready in accf: round + clamp next cycle
    reg [1:0]  chf;
    reg signed [39:0] accf;
    reg [1:0]  fin;                      // output after the last channel's rounding
    reg [95:0] zbuf;

    wire [4:0] oa = C - (2 * j + 1);     // h index of the pair (C - off, C + off)
    wire [4:0] ob = C + (2 * j + 1);

    function signed [23:0] sat24;
        input signed [39:0] v;
        if (v > 40'sd8388607)       sat24 = 24'sd8388607;
        else if (v < -40'sd8388608) sat24 = -24'sd8388608;
        else                        sat24 = v[23:0];
    endfunction

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (c = 0; c < 4; c = c + 1)
                for (k = 0; k < NT; k = k + 1)
                    h[c][k] <= 16'sd0;
            ncnt <= 5'd0; odd <= 1'b0; run <= 1'b0; ph <= 2'd0; ch <= 2'd0; j <= 3'd0;
            last <= 1'b0; z_valid <= 1'b0; fin <= 2'd0; acc <= 40'sd0;
            rnd <= 1'b0; chf <= 2'd0; accf <= 40'sd0;
            ra <= 16'sd0; rb <= 16'sd0; rc <= 18'sd0; sum <= 17'sd0; rcs <= 18'sd0; prod <= 35'sd0;
            zbuf <= 96'd0; z_data <= 96'd0;
        end else begin
            z_valid <= 1'b0;
            rnd <= 1'b0;
            if (x_valid) begin
                for (c = 0; c < 4; c = c + 1) begin
                    h[c][0] <= x_data[72 - 18 * c - 3 -: 16];     // channel c bits [15:0]
                    for (k = 1; k < NT; k = k + 1)
                        h[c][k] <= h[c][k-1];
                end
                if (ncnt != 5'd16) ncnt <= ncnt + 1'b1;
                odd <= ~odd;
                // output when the index of this input is odd and >= 11
                if (odd && ncnt >= 5'd11) begin
                    run <= 1'b1; ph <= 2'd0; ch <= 2'd0; j <= 3'd0; acc <= 40'sd0;
                end
            end else if (run) begin
                case (ph)
                    2'd0: begin                                  // select the pair and coefficient
                        ra <= h[ch][oa]; rb <= h[ch][ob]; rc <= coef(j);
                        last <= (j == 3'd5);
                        ph <= 2'd1;
                    end
                    2'd1: begin sum <= ra + rb; rcs <= rc; ph <= 2'd2; end
                    2'd2: begin prod <= sum * rcs; ph <= 2'd3; end
                    2'd3: begin
                        if (!last) begin
                            acc <= acc + prod;
                            j <= j + 1'b1; ph <= 2'd0;
                        end else begin
                            // last pair: add the centre tap (65536 * x16[n - 11]) and the rounding constant
                            accf <= acc + prod + ($signed({{24{h[ch][C][15]}}, h[ch][C]}) <<< 16) + 40'sd256;
                            rnd <= 1'b1; chf <= ch;
                            acc <= 40'sd0; j <= 3'd0;
                            if (ch == 2'd3) begin run <= 1'b0; fin <= 2'd1; end
                            else begin ch <= ch + 1'b1; ph <= 2'd0; end
                        end
                    end
                endcase
            end
            if (rnd) zbuf[95 - 24 * chf -: 24] <= sat24(accf >>> 9);
            if (fin == 2'd1) fin <= 2'd2;                       // last channel rounded this cycle
            else if (fin == 2'd2) begin z_data <= zbuf; z_valid <= 1'b1; fin <= 2'd0; end
        end
    end
endmodule
