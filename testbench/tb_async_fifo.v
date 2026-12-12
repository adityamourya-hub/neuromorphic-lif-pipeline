// -----------------------------------------------------------------------------
// tb_async_fifo.v -- Self-checking CDC testbench for rtl/async_fifo.v
//
// Clock periods are plusargs so the regression sweeps several ratios
// (write faster / read faster / nearly equal, all incommensurate).
// Checks:
//   1. reset state                    (empty=1, full=0)
//   2. fill to exactly DEPTH words    (full asserts at DEPTH, not before)
//   3. overflow attempts while full   (woverflow pulses, data NOT stored)
//   4. drain                          (order + data integrity, empty at the end)
//   5. underflow attempts while empty (no pointer movement)
//   6. long random concurrent traffic with scoreboard (no loss/dup/reorder)
//   7. Gray-code CDC assertions       (source pointers change <= 1 bit per
//                                      source clock; synchronized pointers are
//                                      monotonic past values; lap invariants)
//   8. level sanity                   (0 <= level <= DEPTH)
// Plusargs: +WP=<ns> +RP=<ns> +N=<transfers> +SEED=<n> +vcd
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
`default_nettype none

module tb_async_fifo;
    localparam integer DW = 16, AW = 4, DEPTH = 1 << AW;

    real wp = 10.0, rp = 23.7;
    integer ntx = 20000, seed = 1;
    reg wclk = 1'b0, rclk = 1'b0;
    always #(wp/2.0) wclk = ~wclk;
    always #(rp/2.0) rclk = ~rclk;

    reg            wrst_n = 1'b0, rrst_n = 1'b0;
    reg            winc = 1'b0, rinc = 1'b0;
    reg  [DW-1:0]  wdata = 0;
    wire           wfull, rempty, woverflow;
    wire [DW-1:0]  rdata;
    wire [AW:0]    wlevel, rlevel;

    async_fifo #(.DW(DW), .AW(AW)) dut (
        .wclk(wclk), .wrst_n(wrst_n), .winc(winc), .wdata(wdata), .wfull(wfull),
        .woverflow(woverflow), .wlevel(wlevel),
        .rclk(rclk), .rrst_n(rrst_n), .rinc(rinc), .rdata(rdata), .rempty(rempty),
        .rlevel(rlevel));

    // ------------------------------------------------------------ scoreboard
    reg [DW-1:0] sb [0:65535];
    integer wr_idx = 0, rd_idx = 0, errors = 0, ovf_attempts = 0, ovf_pulses = 0;
    integer gray_checks = 0;

    always @(posedge wclk) if (wrst_n) begin
        if (winc && !wfull) begin sb[wr_idx[15:0]] = wdata; wr_idx = wr_idx + 1; end
        if (winc && wfull)  begin
            ovf_attempts = ovf_attempts + 1;
            if (woverflow) ovf_pulses = ovf_pulses + 1;
        end
        if (wlevel > DEPTH) begin $display("FAIL: wlevel %0d > DEPTH", wlevel); errors = errors + 1; end
    end
    always @(posedge rclk) if (rrst_n) begin
        if (rinc && !rempty) begin
            if (rd_idx >= wr_idx) begin
                $display("FAIL t=%0t: read with no outstanding write (underflow)", $time);
                errors = errors + 1;
            end else if (rdata !== sb[rd_idx[15:0]]) begin
                if (errors < 10) $display("FAIL t=%0t: rdata=%h expected=%h (idx %0d)",
                                          $time, rdata, sb[rd_idx[15:0]], rd_idx);
                errors = errors + 1;
            end
            rd_idx = rd_idx + 1;
        end
        if (rlevel > DEPTH) begin $display("FAIL: rlevel %0d > DEPTH", rlevel); errors = errors + 1; end
    end

    // ------------------------------------------------- Gray-code assertions
    // (a) Each SOURCE Gray pointer changes by at most one bit per source clock.
    // (b) A synchronized pointer is always a value the source really held:
    //     it moves monotonically (forward by 0..DEPTH codes per sample). NOTE:
    //     it may legitimately jump several codes when the source clock is
    //     faster -- "<= 1 bit per destination clock" is NOT a valid property.
    // (c) Safety invariants that make overflow/underflow impossible:
    //     0 <= wbin - bin(rptr_wq) <= DEPTH   (write side never laps the reader)
    //     0 <= bin(wptr_rq) - rbin <= DEPTH   (read side never passes the writer)
    localparam integer M = 1 << (AW+1);
    function integer popcount(input [AW:0] v);
        integer b; begin popcount = 0; for (b = 0; b <= AW; b = b + 1) popcount = popcount + v[b]; end
    endfunction
    function [AW:0] g2b(input [AW:0] g);
        integer b; begin g2b[AW] = g[AW]; for (b = AW-1; b >= 0; b = b - 1) g2b[b] = g2b[b+1] ^ g[b]; end
    endfunction
    function integer mdist(input [AW:0] a, input [AW:0] b);   // (a - b) mod M
        begin mdist = (a - b) & (M-1); end
    endfunction
    reg [AW:0] rq_prev, wq_prev, wptr_prev, rptr_prev;
    always @(posedge wclk) if (wrst_n) begin
        if (popcount(dut.wptr ^ wptr_prev) > 1) begin
            $display("ASSERTION FAILED t=%0t: wptr changed >1 bit per wclk", $time); errors = errors + 1; end
        if (mdist(g2b(dut.rptr_wq), g2b(rq_prev)) > DEPTH) begin
            $display("ASSERTION FAILED t=%0t: synchronized rptr moved backwards/invalid (%b -> %b)",
                     $time, rq_prev, dut.rptr_wq); errors = errors + 1; end
        if (mdist(dut.wbin, g2b(dut.rptr_wq)) > DEPTH) begin
            $display("ASSERTION FAILED t=%0t: write side lapped reader", $time); errors = errors + 1; end
        rq_prev = dut.rptr_wq; wptr_prev = dut.wptr; gray_checks = gray_checks + 1;
    end
    always @(posedge rclk) if (rrst_n) begin
        if (popcount(dut.rptr ^ rptr_prev) > 1) begin
            $display("ASSERTION FAILED t=%0t: rptr changed >1 bit per rclk", $time); errors = errors + 1; end
        if (mdist(g2b(dut.wptr_rq), g2b(wq_prev)) > DEPTH) begin
            $display("ASSERTION FAILED t=%0t: synchronized wptr moved backwards/invalid", $time);
            errors = errors + 1; end
        if (mdist(g2b(dut.wptr_rq), dut.rbin) > DEPTH) begin
            $display("ASSERTION FAILED t=%0t: read side passed writer", $time); errors = errors + 1; end
        wq_prev = dut.wptr_rq; rptr_prev = dut.rptr; gray_checks = gray_checks + 1;
    end

    // ----------------------------------------------------------- helpers
    task check(input cond, input [8*64-1:0] msg);
        begin if (!cond) begin $display("FAIL t=%0t: %0s", $time, msg); errors = errors + 1; end end
    endtask

    integer k, wcount, rand_w, rand_r, timeout;
    reg     rnd_mode = 1'b0;
    integer pw = 70, pr = 70;   // % probability of attempting write/read per cycle

    // random-mode drivers (change on the opposite edge -> clean setup)
    always @(negedge wclk) if (rnd_mode) begin
        winc  <= (($random(seed) & 32'h7fff_ffff) % 100) < pw && (wr_idx < ntx);
        wdata <= $random(seed);
    end
    always @(negedge rclk) if (rnd_mode)
        rinc <= (($random(seed) & 32'h7fff_ffff) % 100) < pr;

    initial begin
        if ($value$plusargs("WP=%f", wp)) ; if ($value$plusargs("RP=%f", rp)) ;
        if ($value$plusargs("N=%d", ntx)) ; if ($value$plusargs("SEED=%d", seed)) ;
        if ($test$plusargs("vcd")) begin
            $dumpfile("simulation/waves/tb_async_fifo.vcd"); $dumpvars(0, tb_async_fifo);
        end
        rq_prev = 0; wq_prev = 0; wptr_prev = 0; rptr_prev = 0;
        $display("tb_async_fifo: wclk=%0.2fns rclk=%0.2fns depth=%0d N=%0d", wp, rp, DEPTH, ntx);

        // ---- 1. reset
        #(3*wp + 3*rp);
        check(rempty === 1'b1 && wfull === 1'b0, "reset state empty=1 full=0");
        @(negedge wclk) wrst_n = 1'b1;
        @(negedge rclk) rrst_n = 1'b1;
        repeat (4) @(negedge rclk);

        // ---- 2. fill to full (reads disabled)
        wcount = 0;
        while (!wfull && wcount < 2*DEPTH) begin
            @(negedge wclk); winc = 1'b1; wdata = 16'hA000 + wcount[15:0];
            @(posedge wclk); #0.01; wcount = wcount + 1;
        end
        @(negedge wclk) winc = 1'b0;
        check(wcount == DEPTH, "full asserted after exactly DEPTH writes");
        check(wfull === 1'b1, "wfull high when full");

        // ---- 3. overflow attempts while full
        for (k = 0; k < 5; k = k + 1) begin
            @(negedge wclk) begin winc = 1'b1; wdata = 16'hDEAD; end
        end
        @(negedge wclk) winc = 1'b0;
        check(ovf_attempts == 5 && ovf_pulses == 5, "5 overflow attempts flagged on woverflow");
        check(wr_idx == DEPTH, "no data accepted while full");

        // ---- 4. drain
        repeat (4) @(negedge rclk);
        check(rempty === 1'b0, "not empty before drain");
        timeout = 0;
        while (!rempty && timeout < 4*DEPTH) begin
            @(negedge rclk) rinc = 1'b1;
            timeout = timeout + 1;
        end
        @(negedge rclk) rinc = 1'b0;
        check(rd_idx == DEPTH, "drained exactly DEPTH words in order");

        // ---- 5. underflow attempts while empty
        for (k = 0; k < 5; k = k + 1) @(negedge rclk) rinc = 1'b1;
        @(negedge rclk) rinc = 1'b0;
        check(rd_idx == DEPTH && rempty === 1'b1, "reads while empty ignored");
        repeat (6) @(negedge wclk);
        check(wfull === 1'b0 && wlevel == 0, "write side sees empty FIFO after drain");

        // ---- 6. random concurrent traffic (three probability phases)
        ntx = ntx + wr_idx;
        rnd_mode = 1'b1;
        pw = 70; pr = 90;  wait (wr_idx >= ntx/3);          // reader-dominated
        pw = 95; pr = 30;  wait (wr_idx >= (2*ntx)/3);      // writer-dominated -> full often
        pw = 60; pr = 60;  wait (wr_idx >= ntx);            // balanced
        @(negedge wclk) rnd_mode = 1'b0; winc = 1'b0;
        pr = 100; rnd_mode = 1'b0;
        timeout = 0;
        while (rd_idx < wr_idx && timeout < 100000) begin
            @(negedge rclk) rinc = 1'b1; timeout = timeout + 1;
        end
        @(negedge rclk) rinc = 1'b0;
        repeat (6) @(negedge rclk);
        check(rd_idx == wr_idx, "all written words read back");
        check(rempty === 1'b1, "empty at end");

        $display("  writes=%0d reads=%0d overflow_attempts=%0d gray_checks=%0d errors=%0d",
                 wr_idx, rd_idx, ovf_attempts, gray_checks, errors);
        if (errors == 0) $display("TEST tb_async_fifo (wclk=%0.2f rclk=%0.2f): PASS", wp, rp);
        else             $display("TEST tb_async_fifo (wclk=%0.2f rclk=%0.2f): FAIL", wp, rp);
        $finish;
    end

    initial begin #50_000_000; $display("TEST tb_async_fifo: FAIL (global timeout)"); $finish; end
endmodule

`default_nettype wire
