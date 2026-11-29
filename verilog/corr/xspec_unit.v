`timescale 1ns/1ps

// ============================================================
//  xspec_unit.v
//  One cross-spectrum per cycle (pipelined), two weightings:
//
//      G   = Xb * conj(Xa)                 (matches gs_det_tdoa.py:
//                                           G = X2 * conj(X1))
//    mode 0 (PHAT):
//      out = 32767 * G / |G|               (0 if G == 0 or below floor)
//    mode 1 (XCORR, gs_det_tdoa.xcorr_tdoa):
//      P   = G * w                         w = band weight |H(f)|^2, u16
//      out = clamp(round(P / 2^sh), +/-32767)   (convergent rounding)
//      out_mor = |P.re| | |P.im| (one's complement OR), used by xspec to
//      choose sh per pair in its first pass (largest bin -> < 2^15).
//
//  Floor: G is zeroed when  msb(|G|) + in_esum < cfg_floor, where
//  in_esum = BFP exponent of Xa's spectrum + that of Xb's spectrum.
//  msb + esum is floor(log2 |G|) in Q1.17 units of the unscaled
//  spectra. cfg_floor = 0 disables it (matches gs_det_tdoa.py).
//  Use it to stop PHAT from normalising rounding residue (e.g. a
//  dead microphone) up to full magnitude.
//
//  Pipeline (latency 7):
//    S1  complex multiply                  37-bit G
//    S2  one's-complement magnitude OR, leading-one position
//    S3  normalise G so its largest component sits in [2^16, 2^17)
//    S4  q = |Gn|^2                        in [2^32, 2^35]
//    S5  q = m * 2^(2e), e in {16,17}; ROM y = 1/sqrt(m)  (rsqrt1024.hex)
//    S6  Gn * y
//    S7  round (convergent) by e + 2, clamp to +/-32767
//
//  Phase comes only from Gn (both components scaled by the same
//  real factor), so the ~0.1 % ROM error affects magnitude only.
//  Output magnitude is ~32767 (0.25 FS), so a packed IFFT input
//  W = G_a + j*G_b stays below 0.5 FS (fft2048 input contract).
//
//  XCORR path: S2 P = G * w (2 x 37x17), S3 round / clamp / OR,
//  S4..S7 delay; the output mux picks the path by mode.
//
//  DSP use: S1 2 x "sum of two 18x18", S4 1 x "sum of two",
//           S6 2 x 18x18, XCORR S2 2 x 37x17 (2 DSP each) -> 8 Cyclone V DSP blocks.
// ============================================================
// Quartus: keep the delay registers as registers (an M10K shift register
// absorbs x3 and puts rnd_sh in front of the RAM input, too slow at 100 MHz)
(* altera_attribute = "-name AUTO_SHIFT_REGISTER_RECOGNITION OFF" *)
module xspec_unit #(
    parameter DW       = 18,
    parameter TAGW     = 14,
    parameter ROM_INIT = "rsqrt1024.hex",
    parameter PW       = 2*DW + 1 + 17       // P = G * w width (54), do not override
)(
    input  wire                 clk,
    input  wire                 rst_n,

    input  wire [6:0]           cfg_floor,
    input  wire                 mode,         // 0 PHAT, 1 XCORR

    input  wire                 in_v,
    input  wire [TAGW-1:0]      in_tag,
    input  wire [5:0]           in_esum,
    input  wire signed [DW-1:0] xa_re,
    input  wire signed [DW-1:0] xa_im,
    input  wire signed [DW-1:0] xb_re,
    input  wire signed [DW-1:0] xb_im,
    input  wire [15:0]          in_w,         // XCORR band weight
    input  wire [5:0]           in_sh,        // XCORR output shift

    output wire                 out_v,
    output wire [TAGW-1:0]      out_tag,
    output reg  signed [DW-1:0] g_re,
    output reg  signed [DW-1:0] g_im,
    output wire [PW-2:0]        out_mor,      // XCORR: |P| OR (valid with out_v)
    output wire                 busy
);
    localparam integer GW   = 2*DW + 1;        // 37: G width
    localparam integer MW   = 2*DW;            // 36: magnitude width
    localparam integer LAT  = 7;
    localparam integer OMAX = 32767;

    // ---------------- valid / tag pipeline ----------------
    reg [LAT-1:0]  v_sr;
    reg [TAGW-1:0] tag_sr [0:LAT-1];
    integer j;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) v_sr <= {LAT{1'b0}};
        else        v_sr <= {v_sr[LAT-2:0], in_v};
    end

    always @(posedge clk) begin
        tag_sr[0] <= in_tag;
        for (j = 1; j < LAT; j = j + 1)
            tag_sr[j] <= tag_sr[j-1];
    end

    assign out_v   = v_sr[LAT-1];
    assign out_tag = tag_sr[LAT-1];
    assign busy    = |v_sr;

    // ---------------- S1: G = Xb * conj(Xa) ----------------
    reg signed [GW-1:0] s1_re, s1_im;
    reg [5:0]           s1_esum;
    reg [15:0]          s1_w;
    reg [5:0]           s1_sh;
    always @(posedge clk) begin
        s1_re   <= xb_re * xa_re + xb_im * xa_im;
        s1_im   <= xb_im * xa_re - xb_re * xa_im;
        s1_esum <= in_esum;
        s1_w    <= in_w;
        s1_sh   <= in_sh;
    end

    // ---------------- XCORR path ----------------
    // S2: P = G * w
    reg signed [PW-1:0] x2_re, x2_im;
    reg [5:0]           x2_sh;
    wire signed [17:0]  w_s = {2'b00, s1_w};
    always @(posedge clk) begin
        x2_re <= s1_re * w_s;
        x2_im <= s1_im * w_s;
        x2_sh <= s1_sh;
    end

    // S3: round by sh, clamp, magnitude OR
    function [PW-2:0] magp;                      // one's-complement magnitude
        input [PW-1:0] v;
        magp = v[PW-1] ? ~v[PW-2:0] : v[PW-2:0];
    endfunction
    function [DW-1:0] rnd_sh;                    // convergent rounding by s, clamp
        input signed [PW-1:0] x;
        input [5:0]           s;
        reg   signed [PW:0]   t, h;
        begin
            t = x;
            if (s != 0) begin
                h = 1;
                h = (h <<< (s - 1)) - 1;
                t = t + h + ((x >>> s) & 1);
                t = t >>> s;
            end
            if (t >  OMAX)      rnd_sh =  OMAX;
            else if (t < -OMAX) rnd_sh = -OMAX;
            else                rnd_sh = t[DW-1:0];
        end
    endfunction
    // S2b: P registered once more (the 37x17 product spans two DSP blocks plus
    // an adder; rounding and clamping get a cycle of their own)
    reg signed [PW-1:0] x2b_re, x2b_im;
    reg [5:0]           x2b_sh;
    always @(posedge clk) begin
        x2b_re <= x2_re; x2b_im <= x2_im; x2b_sh <= x2_sh;
    end
    // rnd_sh over two stages (timing): add the rounding terms, then shift and clamp
    function signed [PW:0] rnd_add;              // t + h + ((x >>> s) & 1), s != 0
        input signed [PW-1:0] x;
        input [5:0]           s;
        reg   signed [PW:0]   t, h;
        begin
            t = x;
            if (s != 0) begin
                h = 1;
                h = (h <<< (s - 1)) - 1;
                t = t + h + ((x >>> s) & 1);
            end
            rnd_add = t;
        end
    endfunction
    function [DW-1:0] rnd_shc;                   // clamp(t >>> s)
        input signed [PW:0] t;
        input [5:0]         s;
        reg   signed [PW:0] u;
        begin
            u = t >>> s;
            if (u >  OMAX)      rnd_shc =  OMAX;
            else if (u < -OMAX) rnd_shc = -OMAX;
            else                rnd_shc = u[DW-1:0];
        end
    endfunction
    reg signed [PW:0]   x4_re, x4_im;            // S4: rounding terms added
    reg [5:0]           x4_sh;
    reg [PW-2:0]        x4_mor;
    always @(posedge clk) begin
        x4_re  <= rnd_add(x2b_re, x2b_sh);
        x4_im  <= rnd_add(x2b_im, x2b_sh);
        x4_sh  <= x2b_sh;
        x4_mor <= magp(x2b_re) | magp(x2b_im);
    end
    reg signed [DW-1:0] x3_re, x3_im;            // S5: shifted and clamped
    reg [PW-2:0]        x3_mor;
    always @(posedge clk) begin
        x3_re  <= rnd_shc(x4_re, x4_sh);
        x3_im  <= rnd_shc(x4_im, x4_sh);
        x3_mor <= x4_mor;
    end
    // S6 delay (to the PHAT latency)
    reg signed [DW-1:0] xd_re [0:0], xd_im [0:0];
    reg [PW-2:0]        xd_mor [0:0];
    always @(posedge clk) begin
        xd_re[0] <= x3_re;  xd_im[0] <= x3_im;  xd_mor[0] <= x3_mor;
    end
    reg [PW-2:0] o_mor;
    assign out_mor = o_mor;

    // ---------------- S2: magnitude, leading one ----------------
    function [MW-1:0] mag1;                     // one's-complement magnitude
        input [GW-1:0] v;
        mag1 = v[GW-1] ? ~v[MW-1:0] : v[MW-1:0];
    endfunction

    function [5:0] msb_pos;
        input [MW-1:0] v;
        integer i;
        begin
            msb_pos = 6'd0;
            for (i = 0; i < MW; i = i + 1)
                if (v[i]) msb_pos = i;
        end
    endfunction

    wire [MW-1:0] s1_mor = mag1(s1_re) | mag1(s1_im);
    wire [5:0]    s1_msb = msb_pos(s1_mor);
    wire [6:0]    s1_lvl = s1_msb + s1_esum;          // floor(log2 |G|)

    reg signed [GW-1:0] s2_re, s2_im;
    reg [5:0]           s2_msb;
    reg                 s2_zero;
    always @(posedge clk) begin
        s2_re   <= s1_re;
        s2_im   <= s1_im;
        s2_msb  <= s1_msb;
        s2_zero <= ((s1_re == 0) && (s1_im == 0)) || (s1_lvl < cfg_floor);
    end

    // ---------------- S3: normalise to [2^16, 2^17) ----------------
    wire signed [GW-1:0] s2_nre = (s2_msb >= 6'd16) ? (s2_re >>> (s2_msb - 6'd16))
                                                    : (s2_re <<< (6'd16 - s2_msb));
    wire signed [GW-1:0] s2_nim = (s2_msb >= 6'd16) ? (s2_im >>> (s2_msb - 6'd16))
                                                    : (s2_im <<< (6'd16 - s2_msb));

    reg signed [DW-1:0] s3_re, s3_im;
    reg                 s3_zero;
    always @(posedge clk) begin
        s3_re   <= s2_nre[DW-1:0];
        s3_im   <= s2_nim[DW-1:0];
        s3_zero <= s2_zero;
    end

    // ---------------- S4: q = |Gn|^2 ----------------
    reg [MW-1:0]        s4_q;
    reg signed [DW-1:0] s4_re, s4_im;
    reg                 s4_zero;
    always @(posedge clk) begin
        s4_q    <= s3_re * s3_re + s3_im * s3_im;
        s4_re   <= s3_re;
        s4_im   <= s3_im;
        s4_zero <= s3_zero;
    end

    // ---------------- S5: rsqrt ROM ----------------
    // q in [2^32, 2^35]; clamp 2^35 (both components = -2^17).
    wire [MW-1:0] qc  = s4_q[MW-1] ? {1'b0, {(MW-1){1'b1}}} : s4_q;
    wire          e17 = qc[34];                       // e = 16 + e17
    wire [9:0]    idx = e17 ? qc[35:26] : qc[33:24];  // floor(m * 256)

    (* romstyle = "M10K" *) reg [DW-1:0] rom [0:1023];
    initial $readmemh(ROM_INIT, rom);

    reg [DW-1:0]        s5_y;
    reg signed [DW-1:0] s5_re, s5_im;
    reg                 s5_e17, s5_zero;
    always @(posedge clk) begin
        s5_y    <= rom[idx];
        s5_re   <= s4_re;
        s5_im   <= s4_im;
        s5_e17  <= e17;
        s5_zero <= s4_zero;
    end

    // ---------------- S6: Gn * y ----------------
    wire signed [DW-1:0] y_s = s5_y;                  // < 2^17, positive

    reg signed [MW-1:0] s6_pr, s6_pi;
    reg                 s6_e17, s6_zero;
    always @(posedge clk) begin
        s6_pr   <= s5_re * y_s;
        s6_pi   <= s5_im * y_s;
        s6_e17  <= s5_e17;
        s6_zero <= s5_zero;
    end

    // ---------------- S7: round, clamp ----------------
    // Convergent rounding of x by s bits, clamp to +/-OMAX.
    function [DW-1:0] rnd_clamp;
        input signed [MW-1:0] x;
        input integer         s;
        reg   signed [MW:0]   t;
        begin
            t = x;
            t = t + ((1 <<< (s-1)) - 1) + ((x >>> s) & 1);
            t = t >>> s;
            if (t >  OMAX)     rnd_clamp =  OMAX;
            else if (t < -OMAX) rnd_clamp = -OMAX;
            else               rnd_clamp = t[DW-1:0];
        end
    endfunction

    always @(posedge clk) begin
        if (mode) begin
            g_re <= xd_re[0];
            g_im <= xd_im[0];
        end else begin
            g_re <= s6_zero ? {DW{1'b0}} : rnd_clamp(s6_pr, 18 + s6_e17);
            g_im <= s6_zero ? {DW{1'b0}} : rnd_clamp(s6_pi, 18 + s6_e17);
        end
        o_mor <= xd_mor[0];
    end
endmodule
