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
    function [5:0] msb48;            // index of the highest set bit (0 for 0)
        input [47:0] v;
        integer i;
        begin
            msb48 = 0;
            for (i = 0; i < 48; i = i + 1) if (v[i]) msb48 = i;
        end
    endfunction
    function [15:0] f16p;            // f16(v) given p = msb48(v)
        input [47:0] v;
        input [5:0]  p;
        reg [47:0] t;
        begin
            if (v < 48'd1024) f16p = v[15:0];
            else begin
                t = v >> (p - 10);
                f16p = {p - 6'd9, t[9:0]};
            end
        end
    endfunction
    function [14:0] f15p;            // f16p(a)[14:0] of a 31-bit magnitude
        input [30:0] a;
        input [5:0]  p;
        reg [15:0] t;
        begin
            t = f16p({17'd0, a}, p);
            f15p = t[14:0];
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

    // aligned indices of this frame's values, registered: the ring writes happen
    // one cycle after fr_done (timing), and a_now / aq / the candidate trigger
    // follow them, so nothing reads a ring entry before it is written
    reg  [IW-1:0] a_hf, a_hf5, a_lf5, a_ec, a_bbq, a_bbr, a_all;
    reg           ok_hf, ok_hf5, ok_lf5, ok_ec, ok_bbq, ok_bbr, ok_all;
    always @(posedge clk) begin
        a_hf  <= fr_n - D_HF;   a_hf5 <= fr_n - D_HF5; a_lf5 <= fr_n - D_LF5;
        a_ec  <= fr_n - D_EC;   a_bbq <= fr_n - D_BBQ; a_bbr <= fr_n - D_BBR;
        a_all <= fr_n - D_MAX;
    end
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            ok_hf <= 1'b0; ok_hf5 <= 1'b0; ok_lf5 <= 1'b0; ok_ec <= 1'b0;
            ok_bbq <= 1'b0; ok_bbr <= 1'b0; ok_all <= 1'b0;
        end else begin
            ok_hf  <= fr_done && fr_n >= D_HF;
            ok_hf5 <= fr_done && fr_n >= D_HF5;
            ok_lf5 <= fr_done && fr_n >= D_LF5;
            ok_ec  <= fr_done && fr_n >= D_EC;
            ok_bbq <= fr_done && fr_n >= D_BBQ;
            ok_bbr <= fr_done && fr_n >= D_BBR;
            ok_all <= fr_done && fr_n >= D_MAX;
        end
    end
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

    // ring write data, in two stages (leading one, then shift): s1_stream sets
    // fr_* one cycle before fr_done and holds them until the next frame, and the
    // ring writes happen one cycle after fr_done. fr_raw is set early in the
    // frame, so sf16 gets three stages (magnitude, leading one, shift).
    reg [47:0] v_hf, v_hf5, v_lf5, v_ec;
    reg [5:0]  p_hf, p_hf5, p_lf5, p_ec;
    reg [15:0] w_hf, w_hf5, w_lf5, w_ec;
    reg [63:0] w_bb;
    reg [30:0] bb_a [0:3], bb_a2 [0:3];
    reg [5:0]  bb_p [0:3];
    reg [3:0]  bb_s, bb_s2;
    integer bi;
    always @(posedge clk) begin
        v_hf  <= fr_hf;  p_hf  <= msb48(fr_hf);
        v_hf5 <= fr_hf5; p_hf5 <= msb48(fr_hf5);
        v_lf5 <= fr_lf5; p_lf5 <= msb48(fr_lf5);
        v_ec  <= fr_ec;  p_ec  <= msb48(fr_ec);
        w_hf  <= f16p(v_hf,  p_hf);
        w_hf5 <= f16p(v_hf5, p_hf5);
        w_lf5 <= f16p(v_lf5, p_lf5);
        w_ec  <= f16p(v_ec,  p_ec);
        for (bi = 0; bi < 4; bi = bi + 1) begin
            bb_s[bi]  <= fr_raw[bi*31 + 30];
            bb_a[bi]  <= fr_raw[bi*31 + 30] ? -fr_raw[bi*31 +: 31] : fr_raw[bi*31 +: 31];
            bb_s2[bi] <= bb_s[bi];
            bb_a2[bi] <= bb_a[bi];
            bb_p[bi]  <= msb48({17'd0, bb_a[bi]});
        end
        w_bb  <= {bb_s2[3], f15p(bb_a2[3], bb_p[3]), bb_s2[2], f15p(bb_a2[2], bb_p[2]),
                  bb_s2[1], f15p(bb_a2[1], bb_p[1]), bb_s2[0], f15p(bb_a2[0], bb_p[0])};
    end

    s1_ram #(.AW(RB),    .DW(16)) r_hf  (.clk(clk), .we(ok_hf),  .waddr(a_hf[RB-1:0]),     .wdata(w_hf),  .raddr(f_raddr[RB-1:0]),    .rdata(q_hf));
    s1_ram #(.AW(RB),    .DW(16)) r_hf5 (.clk(clk), .we(ok_hf5), .waddr(a_hf5[RB-1:0]),    .wdata(w_hf5), .raddr(f_raddr[RB-1:0]),    .rdata(q_hf5));
    s1_ram #(.AW(RB),    .DW(16)) r_lf5 (.clk(clk), .we(ok_lf5), .waddr(a_lf5[RB-1:0]),    .wdata(w_lf5), .raddr(f_raddr[RB-1:0]),    .rdata(q_lf5));
    s1_ram #(.AW(RB_EC), .DW(16)) r_ec  (.clk(clk), .we(ok_ec),  .waddr(a_ec[RB_EC-1:0]),  .wdata(w_ec),  .raddr(f_raddr[RB_EC-1:0]), .rdata(q_ec));
    s1_ram #(.AW(RB),    .DW(64)) r_bb  (.clk(clk), .we(ok_bbr), .waddr(a_bbr[RB-1:0]),
        .wdata(w_bb),
        .raddr(f_raddr[RB-1:0]), .rdata(q_bb));
    s1_ram #(.AW(RB_D),  .DW(16)) r_lfd (.clk(clk), .we(dec_lf5), .waddr(d_lf5[RB_D-1:0]), .wdata(w_lf5), .raddr(f_raddr[RB_D-1:0]),  .rdata(q_lfd));
    s1_ram #(.AW(RB_N),  .DW(16)) r_h5d (.clk(clk), .we(dec_hf5), .waddr(d_hf5[RB_N-1:0]), .wdata(w_hf5), .raddr(c_raddr),           .rdata(q_hf5d));
    s1_ram #(.AW(RB_N),  .DW(16)) r_l5d (.clk(clk), .we(dec_lf5), .waddr(d_lf5[RB_N-1:0]), .wdata(w_lf5), .raddr(c_raddr),           .rdata(q_lf5d));
    s1_ram #(.AW(RB_Q),  .DW(1))  r_q   (.clk(clk), .we(ok_bbq), .waddr(a_bbq[RB_Q-1:0]),  .wdata(fr_q),  .raddr(t_qaddr[RB_Q-1:0]),  .rdata(q_q));

    // ring read data: the ring-select mux output is registered, so s1_feat and
    // s1_cand get their data two cycles after the address (timing: RAM output +
    // depth mux + ring-select mux + feature logic did not fit one 10 ns cycle)
    always @(posedge clk) f_rsel_d <= f_rsel;
    reg [63:0] f_rdata;
    always @(posedge clk) begin
        case (f_rsel_d)
            3'd0: f_rdata <= {48'd0, q_hf};
            3'd1: f_rdata <= {48'd0, q_hf5};
            3'd2: f_rdata <= {48'd0, q_lf5};
            3'd3: f_rdata <= {48'd0, q_ec};
            3'd4: f_rdata <= q_bb;
            default: f_rdata <= {48'd0, q_lfd};
        endcase
    end
    reg c_rkind_d;
    reg [15:0] c_rdata;
    always @(posedge clk) begin
        c_rkind_d <= c_rkind;
        c_rdata   <= c_rkind_d ? q_lf5d : q_hf5d;
    end

    // ---------------------------------------------------------- candidates
    // block trigger: frames with (n - D_MAX) a multiple of DEC and T a multiple of B_CAND
    // (registered, timing: s1_cand starts one cycle after fr_done; the noise
    //  trackers nt* it snapshots are held until the next frame)
    wire [IW-1:0] Tcnt_c = (a_all >> DEC_SH) + 1;
    reg  [IW-1:0] Tcnt;
    reg           trig;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin trig <= 1'b0; Tcnt <= 0; end
        else begin
            trig <= ok_all && a_all[DEC_SH-1:0] == 0 && Tcnt_c[5:0] == 0;
            Tcnt <= Tcnt_c;
        end
    end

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
        else if (ok_all) begin a_now <= a_all; a_ok <= 1'b1; end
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
