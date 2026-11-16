// ============================================================
//  tb_gcc_engine.v  -- correlation engine unit test
//
//  Data-driven: corr_check.py prepare writes
//    cj_jobs.txt        line 1: number of jobs
//                       then:   id type band start len maxlag lwext tstep mode lo hi floor
//    cj_ring_<id>.hex   ring image for that job (8192 x 72 bit SW, 4096 MB)
//  For each job the testbench writes the ring image, issues the job, waits
//  for res_valid and dumps the result and the lag-window stream to
//  cj_out_<id>.txt for  corr_check.py check  (bit-exact vs corr_model.py).
// ============================================================
`timescale 1ns/1ps

module tb_gcc_engine;

    localparam integer JOB_BUDGET = 200000;      // 2 ms @ 100 MHz

    reg clk = 1'b0;
    always #5 clk = ~clk;
    reg rst_n = 1'b0;

    // ---------------- rings ----------------
    reg         sw_we = 1'b0, mb_we = 1'b0;
    reg  [12:0] ring_waddr = 13'd0;
    reg  [71:0] ring_wdata = 72'd0;
    wire [12:0] sw_raddr;
    wire [11:0] mb_raddr;
    wire [71:0] sw_rdata, mb_rdata;

    cap_ring #(.AW(13)) u_sw_ring (.clk(clk), .we(sw_we), .waddr(ring_waddr), .wdata(ring_wdata),
                                   .raddr(sw_raddr), .rdata(sw_rdata));
    cap_ring #(.AW(12)) u_mb_ring (.clk(clk), .we(mb_we), .waddr(ring_waddr[11:0]), .wdata(ring_wdata),
                                   .raddr(mb_raddr), .rdata(mb_rdata));

    // ---------------- DUT ----------------
    reg         job_valid = 1'b0, job_type = 1'b0, mode = 1'b1;
    reg  [1:0]  job_band = 2'd0;
    reg  [15:0] job_id = 16'd0;
    reg  [12:0] job_start = 13'd0;
    reg  [11:0] job_len = 12'd0;
    reg  [6:0]  job_maxlag = 7'd0;
    reg  [4:0]  job_lwext = 5'd0;
    reg  [23:0] job_tstep = 24'd0;
    reg  [10:0] sw_lo = 11'd0, sw_hi = 11'd1024, mb_lo = 11'd0, mb_hi = 11'd1024;
    reg  [6:0]  sw_floor = 7'd0, mb_floor = 7'd0;
    wire        job_ready, busy;

    wire         res_valid, res_type, res_err, res_host;
    wire [1:0]   res_band;
    wire [15:0]  res_id;
    wire [47:0]  res_lag;
    wire [107:0] res_pk, res_side, lw_data;
    wire [9:0]   res_exp_z;
    wire [14:0]  res_exp_r;
    wire [35:0]  res_sh;
    wire         lw_we;
    wire [8:0]   lw_idx;
    wire [35:0]  dbg_rdata;

    gcc_engine #(.SW_RAW(13)) dut (
        .clk(clk), .rst_n(rst_n),
        .job_valid(job_valid), .job_ready(job_ready), .job_type(job_type), .job_band(job_band),
        .job_host(1'b0), .job_id(job_id), .job_start(job_start), .job_len(job_len),
        .job_maxlag(job_maxlag), .job_lwext(job_lwext), .job_tstep(job_tstep),
        .cfg_mode(mode),
        .cfg_sw_band_lo(sw_lo), .cfg_sw_band_hi(sw_hi), .cfg_sw_floor(sw_floor),
        .cfg_mb_band_lo(mb_lo), .cfg_mb_band_hi(mb_hi), .cfg_mb_floor(mb_floor),
        .sw_ring_raddr(sw_raddr), .sw_ring_rdata(sw_rdata),
        .mb_ring_raddr(mb_raddr), .mb_ring_rdata(mb_rdata),
        .res_valid(res_valid), .res_type(res_type), .res_band(res_band), .res_host(res_host),
        .res_id(res_id), .res_lag(res_lag), .res_pk(res_pk), .res_side(res_side),
        .res_exp_z(res_exp_z), .res_exp_r(res_exp_r), .res_sh(res_sh), .res_err(res_err),
        .lw_we(lw_we), .lw_idx(lw_idx), .lw_data(lw_data),
        .dbg_re(1'b0), .dbg_sel(3'd0), .dbg_raddr(11'd0), .dbg_rdata(dbg_rdata),
        .busy(busy)
    );

    reg [107:0] lw_mem [0:511];
    integer     lw_count;
    always @(posedge clk)
        if (lw_we) begin
            lw_mem[lw_idx] <= lw_data;
            lw_count = lw_count + 1;
        end

    integer conflicts;
    always @(posedge clk)
        if (dut.cl_conflict) conflicts = conflicts + 1;

    reg  [71:0] ring_img [0:8191];
    integer fails, cycles;
    integer j_id, j_type, j_band, j_start, j_len, j_maxlag, j_lwext, j_tstep, j_mode, j_lo, j_hi, j_floor;
    reg [8*32:1] fname;

    function integer s18; input [17:0] v; s18 = $signed(v); endfunction
    function integer s8;  input [7:0]  v; s8  = $signed(v); endfunction

    task run_one;
        integer fd, a, j, m, depth;
        begin
            depth = (j_type == 0) ? 8192 : 4096;
            $sformat(fname, "cj_ring_%0d.hex", j_id);
            $readmemh(fname, ring_img, 0, depth - 1);
            for (a = 0; a < depth; a = a + 1) begin
                @(negedge clk);
                ring_waddr = a; ring_wdata = ring_img[a];
                sw_we = (j_type == 0); mb_we = (j_type == 1);
            end
            @(negedge clk);
            sw_we = 1'b0; mb_we = 1'b0;
            lw_count = 0;
            while (!job_ready) @(negedge clk);
            job_valid = 1'b1; job_id = j_id; job_type = j_type; job_band = j_band;
            job_start = j_start; job_len = j_len; job_maxlag = j_maxlag; job_lwext = j_lwext;
            job_tstep = j_tstep;
            mode = j_mode;
            if (j_type == 0) begin sw_lo = j_lo; sw_hi = j_hi; sw_floor = j_floor; end
            else             begin mb_lo = j_lo; mb_hi = j_hi; mb_floor = j_floor; end
            @(negedge clk);
            job_valid = 1'b0;
            cycles = 1;
            while (!res_valid) begin
                @(negedge clk);
                cycles = cycles + 1;
                if (cycles > 5 * JOB_BUDGET) begin
                    $display("FATAL: res_valid timeout"); $finish;
                end
            end
            $sformat(fname, "cj_out_%0d.txt", j_id);
            fd = $fopen(fname, "w");
            $fdisplay(fd, "C %0d %0d %0d %0d %0d %0d", cycles, res_err, res_id, res_type, res_band, lw_count);
            $fdisplay(fd, "E %0d %0d %0d %0d %0d", res_exp_z[4:0], res_exp_z[9:5],
                      res_exp_r[4:0], res_exp_r[9:5], res_exp_r[14:10]);
            for (j = 0; j < 6; j = j + 1)
                $fdisplay(fd, "P %0d %0d %0d %0d", s8(res_lag[j*8 +: 8]), s18(res_pk[j*18 +: 18]),
                          $unsigned(res_side[j*18 +: 18]), res_sh[j*6 +: 6]);
            for (m = 0; m <= 2 * (j_maxlag + j_lwext); m = m + 1)
                $fdisplay(fd, "W %0d %0d %0d %0d %0d %0d",
                          s18(lw_mem[m][17:0]),  s18(lw_mem[m][35:18]), s18(lw_mem[m][53:36]),
                          s18(lw_mem[m][71:54]), s18(lw_mem[m][89:72]), s18(lw_mem[m][107:90]));
            $fclose(fd);
            $display("  job %0d (%0s band %0d mode %0d): %0d cycles = %0.3f ms", j_id,
                     j_type ? "MB" : "SW", j_band, j_mode, cycles, cycles / 100000.0);
            if (cycles > JOB_BUDGET || res_err) fails = fails + 1;
        end
    endtask

    integer jf, njobs, i, r;
    initial begin
        fails = 0; conflicts = 0;
        jf = $fopen("cj_jobs.txt", "r");
        if (jf == 0) begin
            $display("FATAL: cj_jobs.txt not found -- run: python3 corr_check.py prepare"); $finish;
        end
        r = $fscanf(jf, "%d\n", njobs);
        repeat (5) @(negedge clk);
        rst_n = 1'b1;
        repeat (5) @(negedge clk);
        for (i = 0; i < njobs; i = i + 1) begin
            r = $fscanf(jf, "%d %d %d %d %d %d %d %d %d %d %d %d\n", j_id, j_type, j_band, j_start,
                        j_len, j_maxlag, j_lwext, j_tstep, j_mode, j_lo, j_hi, j_floor);
            run_one;
        end
        $fclose(jf);
        if (conflicts) fails = fails + 1;
        if (fails == 0) $display(" RTL run complete, no errors (now: python3 corr_check.py check)");
        else            $display(" %0d job(s) with errors / conflicts", fails);
        $finish;
    end
endmodule
