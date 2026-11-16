`timescale 1ns/1ps

// ============================================================
//  s1_tail.v
//  End of a shockwave's echo tail (gs_det_events.detect_shots): the first
//  2 ms step k from idx_hf + 10 ms after which the 50 Hz-4 kHz envelope
//  stays quiet (quiet flag from s1_stream) for 30 ms; capped at TAIL_MAX.
//
//  Spec: verilog/detect/readme.md; bit-true model: s1fe_model.py (S1FE.tail).
//
//  Streaming form: scan j from k; a loud sample at j moves k to the first
//  grid point (k0 + m*T2) after j and the scan continues there; the tail
//  ends when T30 quiet samples have been seen from k. Up to 4 tails are
//  tracked at once (round robin, one quiet-ring read per cycle).
// ============================================================
module s1_tail #(
    parameter integer IW = 40
)(
    input  wire              clk,
    input  wire              rst_n,
    input  wire              go,
    input  wire [IW-1:0]     go_idx,      // idx_hf of the SW event
    input  wire [IW-1:0]     aq,          // newest quiet index written
    input  wire              aq_ok,
    output wire [IW-1:0]     qaddr,       // combinational; data one cycle later
    input  wire              qdata,
    output reg               tl_valid,
    output reg  [IW-1:0]     tl_idx,
    output reg  [IW-1:0]     tl_tail,
    output reg  [1:0]        tl_cap,
    output reg  [7:0]        drop_cnt
);
`include "s1fe_cfg.vh"
    localparam integer KCAP = T2 * (TAIL_MAX / T2 + 1);   // first grid offset beyond TAIL_MAX

    reg          act [0:3];
    reg          adv [0:3];              // advancing k past a loud sample
    reg [IW-1:0] sk0 [0:3], sk [0:3], sj [0:3], sjl [0:3], sidx [0:3];
    reg [1:0]    rr;                     // round-robin pointer
    reg          pend;                   // a read was issued last cycle
    reg [1:0]    ps;                     // ... for this slot
    reg [IW-1:0] pj;

    // slot chosen this cycle: first active, non-advancing slot from rr with data available
    reg          sel_ok;
    reg [1:0]    sel;
    integer i;
    always @* begin
        sel_ok = 1'b0; sel = rr;
        for (i = 3; i >= 0; i = i - 1) begin : pick
            reg [1:0] s2;
            s2 = rr + i[1:0];
            if (act[s2] && !adv[s2] && aq_ok && $signed(sj[s2]) <= $signed(aq) && !(pend && ps == s2)) begin
                sel_ok = 1'b1; sel = s2;
            end
        end
    end
    assign qaddr = sj[sel];

    integer q;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (q = 0; q < 4; q = q + 1) begin act[q] <= 1'b0; adv[q] <= 1'b0; end
            rr <= 0; pend <= 1'b0; tl_valid <= 1'b0; drop_cnt <= 0;
        end else begin
            tl_valid <= 1'b0;
            // process last cycle's read
            begin : proc
                reg cmpl, stepped;
                cmpl = 1'b0; stepped = 1'b0;
                if (pend) begin
                    if (!qdata) begin
                        adv[ps] <= 1'b1; sjl[ps] <= pj;
                    end else if (pj - sk[ps] + 1 == T30) begin
                        act[ps] <= 1'b0; cmpl = 1'b1;
                        tl_valid <= 1'b1; tl_idx <= sidx[ps]; tl_tail <= sk[ps]; tl_cap <= 2'd0;
                    end else begin
                        sj[ps] <= pj + 1;
                    end
                end
                // one advancing slot per cycle: k += T2 (cap when k - k0 > TAIL_MAX)
                for (q = 0; q < 4; q = q + 1) begin
                    if (!stepped && act[q] && adv[q] && !(pend && ps == q)) begin
                        if (sk[q] + T2 - sk0[q] > TAIL_MAX) begin
                            if (!cmpl) begin
                                stepped = 1'b1;
                                act[q] <= 1'b0; adv[q] <= 1'b0;
                                tl_valid <= 1'b1; tl_idx <= sidx[q]; tl_tail <= sk0[q] + KCAP; tl_cap <= 2'd1;
                            end
                        end else begin
                            stepped = 1'b1;
                            sk[q] <= sk[q] + T2;
                            if ($signed(sk[q] + T2) > $signed(sjl[q])) begin
                                adv[q] <= 1'b0; sj[q] <= sk[q] + T2;
                            end
                        end
                    end
                end
            end
            // issue a read
            pend <= sel_ok; ps <= sel; pj <= sj[sel];
            if (sel_ok) rr <= sel + 1'b1;
            // launch
            if (go) begin : launch
                reg done; done = 1'b0;
                for (q = 0; q < 4; q = q + 1)
                    if (!done && !act[q] && !(pend && ps == q)) begin
                        done = 1'b1;
                        act[q] <= 1'b1; adv[q] <= 1'b0; sidx[q] <= go_idx;
                        sk0[q] <= go_idx + T10; sk[q] <= go_idx + T10; sj[q] <= go_idx + T10;
                    end
                if (!done) drop_cnt <= drop_cnt + 1'b1;
            end
        end
    end
endmodule
