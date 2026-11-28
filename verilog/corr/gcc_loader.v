`timescale 1ns/1ps

// ============================================================
//  gcc_loader.v
//  Copy one 4-channel window from a capture ring into the two FFT
//  input buffers, tapered, packed and bit-reversed, zero-padded to 2048.
//
//  Spec: verilog/docs/fpga_blocks.md section 3.2
//
//    Z0[bitrev(n)] = t(n)*ch0[n] + j*t(n)*ch1[n]
//    Z1[bitrev(n)] = t(n)*ch2[n] + j*t(n)*ch3[n]      n = 0 .. 2047
//    ch_i[n] = ring[(ld_base + n) mod 2^RAW]  for n < ld_len, else 0
//
//  All 4 channels come from the SAME ring address (shared-reference
//  windowing, as gs_det_tdoa.py): one ring word holds all 4.
//
//  Taper t(n): Tukey(0.2) as gs_det_tdoa.xcorr_tdoa. With p = min(n, len-1-n)
//  and i = (p * ld_tstep) >> 16:
//      t = taper256[i] / 32768   (i < 256),   1.0   (i >= 256)
//  y = (x * t_q15 + 2^14) >>> 15 (round half up). ld_tstep = 0: no taper.
//  See gen_corr_rom.py for taper256.hex and the tstep formula.
//
//  Input range: ring samples come from fe_cond with |x| < 2^15, inside
//  the fft2048 input contract (|x| < 2^16); the taper only shrinks them.
//
//  Cycles: 2048 + RL + 4 = 2,054   (20.5 us @ 100 MHz)
//  (v3, timing: the ring data is registered here, effective latency RL + 1;
//   len - 1 - n is kept as a down-counter)
// ============================================================
module gcc_loader #(
    parameter N          = 2048,
    parameter LOG2N      = 11,
    parameter RAW        = 13,           // ring address width (widest ring)
    parameter RL         = 2,            // ring read latency
    parameter TAPER_INIT = "taper256.hex"
)(
    input  wire              clk,
    input  wire              rst_n,

    input  wire              ld_start,
    input  wire [RAW-1:0]    ld_base,      // ring address of window sample 0
    input  wire [LOG2N:0]    ld_len,       // window length, 1 .. 2048
    input  wire [23:0]       ld_tstep,     // taper step, 0 = off
    output reg               ld_busy,
    output reg               ld_done,

    output wire [RAW-1:0]    ring_raddr,
    input  wire [71:0]       ring_rdata,

    output reg               z_we,
    output reg  [LOG2N-1:0]  z_waddr,      // bit-reversed
    output reg  [35:0]       z0_wdata,
    output reg  [35:0]       z1_wdata
);
    function [LOG2N-1:0] bitrev;
        input [LOG2N-1:0] v;
        integer i;
        for (i = 0; i < LOG2N; i = i + 1)
            bitrev[i] = v[LOG2N-1-i];
    endfunction

    localparam integer RLE = RL + 1;          // ring latency incl. the input register
    reg [71:0] rd_q;                           // ring data, registered
    always @(posedge clk) rd_q <= ring_rdata;

    (* romstyle = "M10K" *) reg [15:0] trom [0:255];
    initial $readmemh(TAPER_INIT, trom);

    reg [LOG2N:0]   n;                      // 0 .. N
    reg             issuing;
    reg [LOG2N:0]   ld_len_r;
    reg [LOG2N:0]   n_rev;                  // ld_len_r - 1 - n (mod 2^(LOG2N+1))
    reg [RAW-1:0]   base_r;
    reg [23:0]      tstep_r;

    wire            in_win = (n < ld_len_r);
    wire [LOG2N:0]  p      = (n <= n_rev) ? n : n_rev;
    wire [35:0]     pi_    = p * tstep_r;
    wire            t_one  = (tstep_r == 24'd0) || (pi_[35:24] != 12'd0);
    wire [7:0]      t_idx  = pi_[23:16];

    // zero-extend n before taking RAW bits: RAW (13) can exceed n's width (LOG2N+1 = 12)
    wire [RAW+LOG2N:0] n_ext = n;
    assign ring_raddr = base_r + n_ext[RAW-1:0];

    // delay line for (valid, in-window, n, taper) to match ring latency
    reg [RLE-1:0]       v_sr, w_sr, one_sr;
    reg [LOG2N-1:0]     n_sr [0:RLE-1];
    reg [15:0]          t_rd;                // taper ROM output (1 cycle)
    reg [15:0]          t_sr [0:RLE-2];
    integer k;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) v_sr <= {RLE{1'b0}};
        else        v_sr <= {v_sr[RLE-2:0], issuing};
    end

    always @(posedge clk) begin
        w_sr    <= {w_sr[RLE-2:0], in_win};
        one_sr  <= {one_sr[RLE-2:0], t_one};
        n_sr[0] <= n[LOG2N-1:0];
        t_rd    <= trom[t_idx];
        for (k = 1; k < RLE; k = k + 1)
            n_sr[k] <= n_sr[k-1];
        t_sr[0] <= t_rd;
        for (k = 1; k < RLE - 1; k = k + 1)
            t_sr[k] <= t_sr[k-1];
    end

    wire [15:0] t_cur = t_sr[RLE-2];
    wire signed [16:0] tq = one_sr[RLE-1] ? 17'sd32768 : {1'b0, t_cur};

    function [17:0] tap;
        input signed [17:0] x;
        input signed [16:0] t;
        reg signed [35:0] pr;
        begin
            pr  = x * t + 36'sd16384;
            tap = pr[32:15];
        end
    endfunction

    // output register stage (taper multiply)
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) z_we <= 1'b0;
        else        z_we <= v_sr[RLE-1];
    end
    always @(posedge clk) begin
        z_waddr  <= bitrev(n_sr[RLE-1]);
        z0_wdata <= w_sr[RLE-1] ? {tap(rd_q[71:54], tq), tap(rd_q[53:36], tq)} : 36'd0;
        z1_wdata <= w_sr[RLE-1] ? {tap(rd_q[35:18], tq), tap(rd_q[17:0],  tq)} : 36'd0;
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            n        <= {(LOG2N+1){1'b0}};
            issuing  <= 1'b0;
            ld_busy  <= 1'b0;
            ld_done  <= 1'b0;
            ld_len_r <= {(LOG2N+1){1'b0}};
            base_r   <= {RAW{1'b0}};
            tstep_r  <= 24'd0;
        end else begin
            ld_done <= 1'b0;
            if (ld_start && !ld_busy) begin
                base_r   <= ld_base;
                ld_len_r <= ld_len;
                n_rev    <= ld_len - 1'b1;
                tstep_r  <= ld_tstep;
                n        <= {(LOG2N+1){1'b0}};
                issuing  <= 1'b1;
                ld_busy  <= 1'b1;
            end else if (issuing) begin
                if (n == N - 1) issuing <= 1'b0;
                n     <= n + 1'b1;
                n_rev <= n_rev - 1'b1;
            end else if (ld_busy && v_sr == {RLE{1'b0}} && !z_we) begin
                ld_busy <= 1'b0;
                ld_done <= 1'b1;
            end
        end
    end
endmodule
