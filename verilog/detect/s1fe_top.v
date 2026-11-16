`timescale 1ns/1ps

// ============================================================
//  s1fe_top.v
//  Stage-1 feature front end: the SW / MB event detector of
//  python/gs_det_events.py (Stage 1, method = classify) in the FPGA.
//
//  Spec: verilog/detect/readme.md. Bit-true model: s1fe_model.py.
//
//    x (4 x s24 per frame) -> s1_stream -> rings -> s1_cand -> FIFO
//                                             \-> s1_feat -> event records
//                                             \-> s1_tail -> tail records
//
//  Sample-rate dependent constants come from s1fe_cfg.vh (a copy of
//  s1fe_cfg_100k.vh, s1fe_cfg_48k.vh, ... written by gen_s1fe.py) and the
//  coefficient file named in it.
//
//  Ring writes: the value a stream produces at frame n belongs to the
//  aligned (Python) sample index n - D_x; it is written there. Rings:
//    HF, HF5, LF5 (2^RB), EC (2^RB_EC), BB (2^RB, 4 x signed F16), Q (2^RB_Q, 1 bit),
//    HF5D, LF5D (2^RB_N, decimated, for s1_cand), LFD (2^RB_D, decimated lf5).
// ============================================================
module s1fe_top #(
    parameter integer IW = 40
)(
    input  wire              clk,
    input  wire              rst_n,
    input  wire              x_valid,
    input  wire [95:0]       x_data,       // {ch0, ch1, ch2, ch3}, s24 each

    output wire              ev_valid,
    output wire [IW-1:0]     ev_idx,
    output wire              ev_kind,
    output wire [IW-1:0]     ev_idx_hf,
    output wire [IW-1:0]     ev_idx_lf,
    output wire signed [17:0] ev_snr_h,
    output wire signed [17:0] ev_snr_l,
    output wire signed [17:0] ev_crest,
    output wire [15:0]       ev_rise,
    output wire signed [17:0] ev_hfx,
    output wire signed [17:0] ev_prom,
    output wire [1:0]        ev_cls,
    output wire [IW-1:0]     ev_sw_on,
    output wire [IW-1:0]     ev_mb_pk,
    output wire [IW-1:0]     ev_mb_on,
    output wire [1:0]        ev_nrec,
    output wire              ev_stop,

    output wire              tl_valid,
    output wire [IW-1:0]     tl_idx,
    output wire [IW-1:0]     tl_tail,
    output wire [1:0]        tl_cap,

    output reg  [7:0]        cf_ovf_cnt,   // candidates dropped, FIFO full
    output wire [7:0]        tl_drop_cnt,
    output wire              cand_trig_lost,
    output wire              stream_busy,
    output wire              feat_busy,
    output wire [7:0]        late_cnt
);
`include "s1fe_cfg.vh"

    // ---------------------------------------------------------- number formats
    function [15:0] f16;             // unsigned pseudo-float
        input [47:0] v;
        integer i; reg [5:0] p; reg [47:0] t;
        begin
            p = 0;
            for (i = 0; i < 48; i = i + 1) if (v[i]) p = i;
            if (v < 48'd1024) f16 = v[15:0];
            else begin
                t = v >> (p - 10);
                f16 = {p - 6'd9, t[9:0]};
            end
        end
    endfunction
    function [15:0] sf16;            // signed: {sign, f16(|v|)[14:0]}
        input [30:0] v;
        reg [47:0] a; reg [15:0] t;
        begin
            a = v[30] ? {17'd0, -v} : {17'd0, v};
            t = f16(a);
            sf16 = {v[30], t[14:0]};
        end
    endfunction

    // ---------------------------------------------------------- stream
    wire              fr_done, fr_q;
    wire [IW-1:0]     fr_n;
    wire [47:0]       fr_hf, fr_hf5, fr_lf5, fr_ec, fr_bb;
    wire [123:0]      fr_raw;
    wire signed [31:0] nt0, nt1, nt2, nt3;

    s1_stream #(.IW(IW)) u_stream (
        .clk(clk), .rst_n(rst_n), .x_valid(x_valid), .x_data(x_data),
        .fr_done(fr_done), .fr_n(fr_n), .fr_hf(fr_hf), .fr_hf5(fr_hf5), .fr_lf5(fr_lf5),
        .fr_ec(fr_ec), .fr_bb(fr_bb), .fr_raw(fr_raw), .fr_nt0(nt0), .fr_nt1(nt1),
        .fr_nt2(nt2), .fr_nt3(nt3), .fr_q(fr_q), .busy(stream_busy));

    // aligned indices of this frame's values
    wire [IW-1:0] a_hf  = fr_n - D_HF;
    wire [IW-1:0] a_hf5 = fr_n - D_HF5;
    wire [IW-1:0] a_lf5 = fr_n - D_LF5;
    wire [IW-1:0] a_ec  = fr_n - D_EC;
    wire [IW-1:0] a_bbq = fr_n - D_BBQ;
    wire [IW-1:0] a_bbr = fr_n - D_BBR;
    wire [IW-1:0] a_all = fr_n - D_MAX;
    wire ok_hf  = fr_done && fr_n >= D_HF;
    wire ok_hf5 = fr_done && fr_n >= D_HF5;
    wire ok_lf5 = fr_done && fr_n >= D_LF5;
    wire ok_ec  = fr_done && fr_n >= D_EC;
    wire ok_bbq = fr_done && fr_n >= D_BBQ;
    wire ok_bbr = fr_done && fr_n >= D_BBR;
    wire dec_hf5 = ok_hf5 && a_hf5[DEC_SH-1:0] == 0;
    wire dec_lf5 = ok_lf5 && a_lf5[DEC_SH-1:0] == 0;
    wire [IW-1:0] d_hf5 = a_hf5 >> DEC_SH;
    wire [IW-1:0] d_lf5 = a_lf5 >> DEC_SH;

    // ---------------------------------------------------------- rings
    wire [2:0]    f_rsel;
    wire [IW-1:0] f_raddr;
    reg  [2:0]    f_rsel_d;
    wire [15:0]   q_hf, q_hf5, q_lf5, q_ec, q_lfd, q_hf5d, q_lf5d;
    wire [63:0]   q_bb;
    wire          q_q;
    wire [9:0]    c_raddr;
    wire          c_rkind;
    wire [IW-1:0] t_qaddr;

    s1_ram #(.AW(RB),    .DW(16)) r_hf  (.clk(clk), .we(ok_hf),  .waddr(a_hf[RB-1:0]),     .wdata(f16(fr_hf)),  .raddr(f_raddr[RB-1:0]),    .rdata(q_hf));
    s1_ram #(.AW(RB),    .DW(16)) r_hf5 (.clk(clk), .we(ok_hf5), .waddr(a_hf5[RB-1:0]),    .wdata(f16(fr_hf5)), .raddr(f_raddr[RB-1:0]),    .rdata(q_hf5));
    s1_ram #(.AW(RB),    .DW(16)) r_lf5 (.clk(clk), .we(ok_lf5), .waddr(a_lf5[RB-1:0]),    .wdata(f16(fr_lf5)), .raddr(f_raddr[RB-1:0]),    .rdata(q_lf5));
    s1_ram #(.AW(RB_EC), .DW(16)) r_ec  (.clk(clk), .we(ok_ec),  .waddr(a_ec[RB_EC-1:0]),  .wdata(f16(fr_ec)),  .raddr(f_raddr[RB_EC-1:0]), .rdata(q_ec));
    s1_ram #(.AW(RB),    .DW(64)) r_bb  (.clk(clk), .we(ok_bbr), .waddr(a_bbr[RB-1:0]),
        .wdata({sf16(fr_raw[123:93]), sf16(fr_raw[92:62]), sf16(fr_raw[61:31]), sf16(fr_raw[30:0])}),
        .raddr(f_raddr[RB-1:0]), .rdata(q_bb));
    s1_ram #(.AW(RB_D),  .DW(16)) r_lfd (.clk(clk), .we(dec_lf5), .waddr(d_lf5[RB_D-1:0]), .wdata(f16(fr_lf5)), .raddr(f_raddr[RB_D-1:0]),  .rdata(q_lfd));
    s1_ram #(.AW(RB_N),  .DW(16)) r_h5d (.clk(clk), .we(dec_hf5), .waddr(d_hf5[RB_N-1:0]), .wdata(f16(fr_hf5)), .raddr(c_raddr),           .rdata(q_hf5d));
    s1_ram #(.AW(RB_N),  .DW(16)) r_l5d (.clk(clk), .we(dec_lf5), .waddr(d_lf5[RB_N-1:0]), .wdata(f16(fr_lf5)), .raddr(c_raddr),           .rdata(q_lf5d));
    s1_ram #(.AW(RB_Q),  .DW(1))  r_q   (.clk(clk), .we(ok_bbq), .waddr(a_bbq[RB_Q-1:0]),  .wdata(fr_q),        .raddr(t_qaddr[RB_Q-1:0]),  .rdata(q_q));

    always @(posedge clk) f_rsel_d <= f_rsel;
    reg [63:0] f_rdata;
    always @* begin
        case (f_rsel_d)
            3'd0: f_rdata = {48'd0, q_hf};
            3'd1: f_rdata = {48'd0, q_hf5};
            3'd2: f_rdata = {48'd0, q_lf5};
            3'd3: f_rdata = {48'd0, q_ec};
            3'd4: f_rdata = q_bb;
            default: f_rdata = {48'd0, q_lfd};
        endcase
    end
    reg c_rkind_d;
    always @(posedge clk) c_rkind_d <= c_rkind;
    wire [15:0] c_rdata = c_rkind_d ? q_lf5d : q_hf5d;

    // ---------------------------------------------------------- candidates
    // block trigger: frames with (n - D_MAX) a multiple of DEC and T a multiple of B_CAND
    wire [IW-1:0] Tcnt = (a_all >> DEC_SH) + 1;
    wire trig = fr_done && fr_n >= D_MAX && a_all[DEC_SH-1:0] == 0 && Tcnt[5:0] == 0;

    wire              c_valid, c_kind;
    wire [IW-1:0]     c_idx;
    wire signed [31:0] c_nh, c_nl, c_ne;
    wire              cand_busy;
    s1_cand #(.IW(IW)) u_cand (
        .clk(clk), .rst_n(rst_n), .trig(trig), .trig_t(Tcnt), .nt_hf5(nt0), .nt_lf5(nt1), .nt_ec(nt2),
        .rd_addr(c_raddr), .rd_kind(c_rkind), .rd_data(c_rdata),
        .c_valid(c_valid), .c_idx(c_idx), .c_kind(c_kind), .c_nh(c_nh), .c_nl(c_nl), .c_ne(c_ne),
        .busy(cand_busy), .trig_lost(cand_trig_lost));

    // candidate FIFO (16, show-ahead)
    reg [IW+96:0] cf_mem [0:15];
    reg [4:0]     cf_wp, cf_rp;
    wire          cf_empty = (cf_wp == cf_rp);
    wire          cf_full  = (cf_wp[3:0] == cf_rp[3:0]) && (cf_wp[4] != cf_rp[4]);
    wire          cf_pop;
    wire [IW+96:0] cf_head = cf_mem[cf_rp[3:0]];
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin cf_wp <= 0; cf_rp <= 0; cf_ovf_cnt <= 0; end
        else begin
            if (c_valid) begin
                if (!cf_full) begin cf_mem[cf_wp[3:0]] <= {c_idx, c_kind, c_nh, c_nl, c_ne}; cf_wp <= cf_wp + 1'b1; end
                else cf_ovf_cnt <= cf_ovf_cnt + 1'b1;
            end
            if (cf_pop && !cf_empty) cf_rp <= cf_rp + 1'b1;
        end
    end

    // ---------------------------------------------------------- features
    reg [IW-1:0] a_now;
    reg          a_ok;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin a_now <= 0; a_ok <= 1'b0; end
        else if (fr_done && fr_n >= D_MAX) begin a_now <= a_all; a_ok <= 1'b1; end
    end

    wire tl_go;
    wire [IW-1:0] tl_go_idx;
    s1_feat #(.IW(IW)) u_feat (
        .clk(clk), .rst_n(rst_n), .a_now(a_now),
        .cf_empty(cf_empty || !a_ok), .cf_idx(cf_head[IW+96:97]), .cf_kind(cf_head[96]),
        .cf_nh(cf_head[95:64]), .cf_nl(cf_head[63:32]), .cf_ne(cf_head[31:0]), .cf_pop(cf_pop),
        .rsel(f_rsel), .raddr(f_raddr), .rdata(f_rdata),
        .ev_valid(ev_valid), .ev_idx(ev_idx), .ev_kind(ev_kind), .ev_idx_hf(ev_idx_hf), .ev_idx_lf(ev_idx_lf),
        .ev_snr_h(ev_snr_h), .ev_snr_l(ev_snr_l), .ev_crest(ev_crest), .ev_rise(ev_rise), .ev_hfx(ev_hfx),
        .ev_prom(ev_prom), .ev_cls(ev_cls), .ev_sw_on(ev_sw_on), .ev_mb_pk(ev_mb_pk), .ev_mb_on(ev_mb_on),
        .ev_nrec(ev_nrec), .ev_stop(ev_stop), .tl_go(tl_go), .tl_idx(tl_go_idx), .busy(feat_busy),
        .late_cnt(late_cnt));

    // ---------------------------------------------------------- tails
    reg [IW-1:0] aq;
    reg          aq_ok;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin aq <= 0; aq_ok <= 1'b0; end
        else if (ok_bbq) begin aq <= a_bbq; aq_ok <= 1'b1; end
    end
    s1_tail #(.IW(IW)) u_tail (
        .clk(clk), .rst_n(rst_n), .go(tl_go), .go_idx(tl_go_idx), .aq(aq), .aq_ok(aq_ok),
        .qaddr(t_qaddr), .qdata(q_q), .tl_valid(tl_valid), .tl_idx(tl_idx), .tl_tail(tl_tail),
        .tl_cap(tl_cap), .drop_cnt(tl_drop_cnt));
endmodule

// ============================================================
//  s1_ram: simple dual-port RAM, registered read (1 cycle), zero at power-up.
// ============================================================
module s1_ram #(
    parameter integer AW = 10,
    parameter integer DW = 16
)(
    input  wire          clk,
    input  wire          we,
    input  wire [AW-1:0] waddr,
    input  wire [DW-1:0] wdata,
    input  wire [AW-1:0] raddr,
    output reg  [DW-1:0] rdata
);
    reg [DW-1:0] mem [0:(1<<AW)-1];
    integer i;
    initial for (i = 0; i < (1<<AW); i = i + 1) mem[i] = {DW{1'b0}};
    always @(posedge clk) begin
        if (we) mem[waddr] <= wdata;
        rdata <= mem[raddr];
    end
endmodule
