`timescale 1ns/1ps
// ============================================================
// gsl_mbox — result mailbox for the processor (v2, s1fe events)
//
//  Serialises gsl_core's event and tail records, job dispatches, late jobs
//  and engine results (with their lag windows) into a ring of 32-bit words
//  that the processor reads over Avalon-MM. Message format: c1_interface.md
//  section 4. Header: [31:28] type, [27:16] length (words), [15:0] id.
//
//    type 1 EV    16 words   s1fe event (payload packed by gsl_mm)
//    type 2 TL     5 words   s1fe SW echo-tail end
//    type 3 JOB    2 words   job dispatched to the engine
//    type 4 LATE   2 words   job dropped (window overwritten / bad start)
//    type 5 RES   19 + 6 * (2 (L + E) + 1) words   engine result + lag window
//
//  - Each source has a holding register; s1fe events are >= 0.3 ms apart
//    (feature engine) and results >= 0.65 ms, while the longest message takes
//    ~2,000 cycles, so an event never arrives while its own source is still
//    pending. If it ever did, it is dropped and counted. Late jobs have a
//    4-deep queue (several can fire on consecutive cycles).
//  - The lag window is staged during the peak search (lw_we) and copied
//    into the ring when the result arrives.
//  - A message is written completely or dropped (no space): never torn.
//    The write pointer seen by the processor moves only after the last word.
//  - Fixed priority when several sources are pending: late, result, job,
//    event, tail. Events that happen within the same few microseconds can
//    therefore appear in a different order than they occurred.
// ============================================================
module gsl_mbox #(
    parameter integer AW = 13                  // ring = 2^AW words
)(
    input  wire          clk,
    input  wire          rst_n,
    input  wire          clr,                  // soft reset

    input  wire          ev_v,
    input  wire [15:0]   ev_id,
    input  wire [479:0]  ev_w,                 // 15 payload words, word i at [32i +: 32]

    input  wire          tl_v,
    input  wire [127:0]  tl_w,                 // 4 payload words

    input  wire          job_v,
    input  wire [15:0]   job_id,
    input  wire [31:0]   job_w,

    input  wire          late_v,
    input  wire [15:0]   late_id,
    input  wire [31:0]   late_w,

    input  wire          res_v,
    input  wire [15:0]   res_id,
    input  wire [31:0]   res_w1,               // {type, err, host, band, .., E[20:16], .., L[6:0]}
    input  wire [6:0]    res_maxlag,
    input  wire [4:0]    res_lwext,
    input  wire [47:0]   res_lag,
    input  wire [107:0]  res_pk,
    input  wire [107:0]  res_side,
    input  wire [9:0]    res_exp_z,
    input  wire [14:0]   res_exp_r,
    input  wire [35:0]   res_sh,

    input  wire          lw_we,
    input  wire [8:0]    lw_idx,
    input  wire [107:0]  lw_data,

    // processor side
    input  wire [AW-1:0] rd_addr,              // ring read address (1-cycle latency)
    output reg  [31:0]   rd_data,
    input  wire [AW-1:0] rd_ptr,               // processor's read pointer
    output reg  [AW-1:0] wr_ptr,               // published write pointer
    output wire [AW-1:0] level,
    output reg  [31:0]   drop_cnt,
    output reg           drop_sticky
);
    localparam integer N = 1 << AW;
    localparam [2:0] T_EV = 3'd1, T_TL = 3'd2, T_JOB = 3'd3, T_LATE = 3'd4, T_RES = 3'd5;

    // ---------------- ring RAM ----------------
    reg [31:0] ring [0:N-1];
    reg        rwe;
    reg [AW-1:0] rwa;
    reg [31:0] rwd;
    always @(posedge clk) begin
        if (rwe) ring[rwa] <= rwd;
        rd_data <= ring[rd_addr];
    end

    assign level = wr_ptr - rd_ptr;
    wire [AW:0] free = N - 1 - {1'b0, level};

    // ---------------- lag-window staging RAM ----------------
    reg [107:0] lwram [0:511];
    reg [8:0]   lwa;
    reg [107:0] lwq;
    always @(posedge clk) begin
        if (lw_we) lwram[lw_idx] <= lw_data;
        lwq <= lwram[lwa];
    end

    // ---------------- holding registers ----------------
    reg         p_ev, p_tl, p_job, p_res;
    reg [15:0]  h_ev_id, h_job_id, h_res_id;
    reg [479:0] h_ev_w;
    reg [127:0] h_tl_w;
    reg [31:0]  h_job_w, h_res_w1;
    reg [47:0]  h_res_lag;
    reg [107:0] h_res_pk, h_res_side;
    reg [24:0]  h_res_exp;
    reg [35:0]  h_res_sh;
    reg [8:0]   h_res_LE;                      // L + E
    // late queue
    reg [15:0]  lq_id [0:3];
    reg [31:0]  lq_w  [0:3];
    reg [2:0]   lq_w_p, lq_r;
    wire        lq_empty = (lq_w_p == lq_r), lq_full = (lq_w_p - lq_r == 3'd4);

    // ---------------- packer ----------------
    localparam [2:0] S_IDLE = 3'd0, S_FIX = 3'd1, S_LWRD = 3'd2, S_LWWR = 3'd3, S_DONE = 3'd4;
    reg [2:0]   st;
    reg [2:0]   sel;
    reg [4:0]   k;
    reg [4:0]   nfix;
    reg [11:0]  mlen;
    reg [AW-1:0] wa;
    reg [8:0]   m, mlast;
    reg [2:0]   pp;
    reg [15:0]  cur_late_id;
    reg [31:0]  cur_late_w;

    wire [11:0] res_len_of_h = 12'd19 + 12'd6 * ({2'd0, h_res_LE, 1'b0} + 12'd1);

    function [31:0] sx18;
        input [17:0] v;
        sx18 = {{14{v[17]}}, v};
    endfunction

    reg [31:0] fw;
    always @* begin
        fw = 32'd0;
        case (sel)
            T_EV:   fw = (k == 5'd0) ? {4'd1, 12'd16, h_ev_id} : h_ev_w[32*(k-1) +: 32];
            T_TL:   fw = (k == 5'd0) ? {4'd2, 12'd5, 16'd0}    : h_tl_w[32*(k-1) +: 32];
            T_JOB:  fw = (k == 5'd0) ? {4'd3, 12'd2, h_job_id} : h_job_w;
            T_LATE: fw = (k == 5'd0) ? {4'd4, 12'd2, cur_late_id} : cur_late_w;
            T_RES: case (k)
                5'd0:  fw = {4'd5, mlen, h_res_id};
                5'd1:  fw = h_res_w1;
                5'd2:  fw = {7'd0, h_res_exp};
                5'd3:  fw = h_res_lag[31:0];
                5'd4:  fw = {16'd0, h_res_lag[47:32]};
                5'd5:  fw = sx18(h_res_pk[18*0 +: 18]);
                5'd6:  fw = sx18(h_res_pk[18*1 +: 18]);
                5'd7:  fw = sx18(h_res_pk[18*2 +: 18]);
                5'd8:  fw = sx18(h_res_pk[18*3 +: 18]);
                5'd9:  fw = sx18(h_res_pk[18*4 +: 18]);
                5'd10: fw = sx18(h_res_pk[18*5 +: 18]);
                5'd11: fw = {14'd0, h_res_side[18*0 +: 18]};
                5'd12: fw = {14'd0, h_res_side[18*1 +: 18]};
                5'd13: fw = {14'd0, h_res_side[18*2 +: 18]};
                5'd14: fw = {14'd0, h_res_side[18*3 +: 18]};
                5'd15: fw = {14'd0, h_res_side[18*4 +: 18]};
                5'd16: fw = {14'd0, h_res_side[18*5 +: 18]};
                5'd17: fw = {8'd0, h_res_sh[23:0]};
                default: fw = {20'd0, h_res_sh[35:24]};
            endcase
            default: fw = 32'd0;
        endcase
    end

    always @* lwa = m;

    reg [2:0]  nsel;
    reg [11:0] nlen;
    always @* begin
        nsel = 3'd0; nlen = 12'd0;
        if      (!lq_empty) begin nsel = T_LATE; nlen = 12'd2;  end
        else if (p_res)     begin nsel = T_RES;  nlen = res_len_of_h; end
        else if (p_job)     begin nsel = T_JOB;  nlen = 12'd2;  end
        else if (p_ev)      begin nsel = T_EV;   nlen = 12'd16; end
        else if (p_tl)      begin nsel = T_TL;   nlen = 12'd5;  end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            p_ev <= 1'b0; p_tl <= 1'b0; p_job <= 1'b0; p_res <= 1'b0;
            lq_w_p <= 3'd0; lq_r <= 3'd0;
            st <= S_IDLE; rwe <= 1'b0; wr_ptr <= {AW{1'b0}};
            drop_cnt <= 32'd0; drop_sticky <= 1'b0;
        end else if (clr) begin
            p_ev <= 1'b0; p_tl <= 1'b0; p_job <= 1'b0; p_res <= 1'b0;
            lq_w_p <= 3'd0; lq_r <= 3'd0;
            st <= S_IDLE; rwe <= 1'b0; wr_ptr <= {AW{1'b0}};
            drop_cnt <= 32'd0; drop_sticky <= 1'b0;
        end else begin
            rwe <= 1'b0;

            // ---- capture (a busy source drops and counts) ----
            if (ev_v) begin
                if (p_ev) begin drop_cnt <= drop_cnt + 1'b1; drop_sticky <= 1'b1; end
                else begin p_ev <= 1'b1; h_ev_id <= ev_id; h_ev_w <= ev_w; end
            end
            if (tl_v) begin
                if (p_tl) begin drop_cnt <= drop_cnt + 1'b1; drop_sticky <= 1'b1; end
                else begin p_tl <= 1'b1; h_tl_w <= tl_w; end
            end
            if (job_v) begin
                if (p_job) begin drop_cnt <= drop_cnt + 1'b1; drop_sticky <= 1'b1; end
                else begin p_job <= 1'b1; h_job_id <= job_id; h_job_w <= job_w; end
            end
            if (res_v) begin
                if (p_res) begin drop_cnt <= drop_cnt + 1'b1; drop_sticky <= 1'b1; end
                else begin
                    p_res <= 1'b1; h_res_id <= res_id; h_res_w1 <= res_w1;
                    h_res_lag <= res_lag; h_res_pk <= res_pk; h_res_side <= res_side;
                    h_res_exp <= {res_exp_r, res_exp_z}; h_res_sh <= res_sh;
                    h_res_LE <= {2'd0, res_maxlag} + {4'd0, res_lwext};
                end
            end
            if (late_v) begin
                if (lq_full) begin drop_cnt <= drop_cnt + 1'b1; drop_sticky <= 1'b1; end
                else begin lq_id[lq_w_p[1:0]] <= late_id; lq_w[lq_w_p[1:0]] <= late_w; lq_w_p <= lq_w_p + 1'b1; end
            end

            // ---- packer ----
            case (st)
                S_IDLE: if (nsel != 3'd0) begin
                    if ({{(AW+1){1'b0}}, nlen} > {12'd0, free}) begin
                        drop_cnt <= drop_cnt + 1'b1; drop_sticky <= 1'b1;
                        case (nsel)
                            T_LATE: lq_r <= lq_r + 1'b1;
                            T_RES:  p_res <= 1'b0;
                            T_JOB:  p_job <= 1'b0;
                            T_EV:   p_ev  <= 1'b0;
                            default: p_tl <= 1'b0;
                        endcase
                    end else begin
                        sel  <= nsel;
                        mlen <= nlen;
                        k    <= 5'd0;
                        wa   <= wr_ptr;
                        nfix <= (nsel == T_EV) ? 5'd16 : (nsel == T_TL) ? 5'd5 :
                                (nsel == T_RES) ? 5'd19 : 5'd2;
                        if (nsel == T_LATE) begin
                            cur_late_id <= lq_id[lq_r[1:0]];
                            cur_late_w  <= lq_w[lq_r[1:0]];
                        end
                        st   <= S_FIX;
                    end
                end

                S_FIX: begin
                    rwe <= 1'b1; rwa <= wa; rwd <= fw;
                    wa  <= wa + 1'b1;
                    k   <= k + 1'b1;
                    if (k == nfix - 1'b1) begin
                        if (sel == T_RES) begin
                            m     <= 9'd0;
                            mlast <= {h_res_LE[7:0], 1'b0};    // 2 (L + E)
                            st    <= S_LWRD;
                        end else
                            st <= S_DONE;
                    end
                end

                S_LWRD: begin
                    pp <= 3'd0;
                    st <= S_LWWR;
                end

                S_LWWR: begin
                    rwe <= 1'b1; rwa <= wa; rwd <= sx18(lwq[18*pp +: 18]);
                    wa  <= wa + 1'b1;
                    if (pp == 3'd5) begin
                        if (m == mlast) st <= S_DONE;
                        else begin m <= m + 1'b1; st <= S_LWRD; end
                    end else
                        pp <= pp + 1'b1;
                end

                S_DONE: begin
                    wr_ptr <= wa;
                    case (sel)
                        T_LATE: lq_r <= lq_r + 1'b1;
                        T_RES:  p_res <= 1'b0;
                        T_JOB:  p_job <= 1'b0;
                        T_EV:   p_ev  <= 1'b0;
                        default: p_tl <= 1'b0;
                    endcase
                    st <= S_IDLE;
                end

                default: st <= S_IDLE;
            endcase
        end
    end

    integer ii;
    initial for (ii = 0; ii < N; ii = ii + 1) ring[ii] = 32'd0;
endmodule
