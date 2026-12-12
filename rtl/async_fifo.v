// -----------------------------------------------------------------------------
// async_fifo.v  --  Dual-clock FIFO with Gray-coded pointers (synthesizable)
//
// Architecture (Cummings, "Simulation and Synthesis Techniques for Asynchronous
// FIFO Design", SNUG 2002), adapted for block-RAM inference:
//   * Binary + Gray pointers of AW+1 bits (extra MSB distinguishes full/empty).
//   * Gray pointers cross domains through 2-flop synchronizers: a Gray counter
//     changes exactly one bit per increment, so a synchronizer can only ever
//     capture the old or the new pointer -- never an invalid mixture.
//   * full  computed in the write domain against the synchronized read pointer;
//     empty computed in the read domain against the synchronized write pointer.
//     Both are pessimistic (late-releasing), never optimistic -> no overflow or
//     underflow is possible.
//   * Read port is first-word-fall-through (FWFT): rdata is valid whenever
//     !rempty. The RAM read is registered (BRAM-friendly) and addressed with
//     the *next* read pointer so the registered output already holds the head.
//     Because rempty deasserts only >= 2 rclk edges after the word was written,
//     the registered read always re-samples settled data.
//   * winc while wfull is ignored (data not written) and reported on
//     woverflow (1-cycle pulse) -- the caller counts it, nothing is silent.
//
// Reset: wrst_n and rrst_n must be asserted together (same source, released
// synchronously in their own domain by rst_sync). Resetting only one side
// while the other is active corrupts the pointer relationship.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
`default_nettype none

module async_fifo #(
    parameter integer DW = 32,
    parameter integer AW = 9          // depth = 2**AW
) (
    // write domain
    input  wire          wclk,
    input  wire          wrst_n,
    input  wire          winc,
    input  wire [DW-1:0] wdata,
    output reg           wfull,
    output wire          woverflow,   // winc attempted while full (pulse)
    output wire [AW:0]   wlevel,      // occupancy as seen from write side (>= true)
    // read domain
    input  wire          rclk,
    input  wire          rrst_n,
    input  wire          rinc,
    output wire [DW-1:0] rdata,
    output reg           rempty,
    output wire [AW:0]   rlevel       // occupancy as seen from read side (<= true)
);
    localparam integer DEPTH = 1 << AW;

    // ------------------------------------------------------------------ RAM
    reg [DW-1:0] mem [0:DEPTH-1];
    reg [DW-1:0] rdata_q;

    // ------------------------------------------------------------ helpers
    function [AW:0] bin2gray(input [AW:0] b);
        bin2gray = (b >> 1) ^ b;
    endfunction
    function [AW:0] gray2bin(input [AW:0] g);
        integer k;
        begin
            gray2bin[AW] = g[AW];
            for (k = AW-1; k >= 0; k = k - 1)
                gray2bin[k] = gray2bin[k+1] ^ g[k];
        end
    endfunction

    // ------------------------------------------------------- write domain
    reg  [AW:0] wbin, wptr;           // wptr = Gray
    wire [AW:0] rptr_wq;              // read Gray pointer synchronized to wclk
    wire        wpush      = winc & ~wfull;
    wire [AW:0] wbin_next  = wbin + {{AW{1'b0}}, wpush};
    wire [AW:0] wgray_next = bin2gray(wbin_next);
    wire        wfull_next = (wgray_next == {~rptr_wq[AW:AW-1], rptr_wq[AW-2:0]});

    always @(posedge wclk or negedge wrst_n) begin
        if (!wrst_n) begin
            wbin  <= {(AW+1){1'b0}};
            wptr  <= {(AW+1){1'b0}};
            wfull <= 1'b0;
        end else begin
            wbin  <= wbin_next;
            wptr  <= wgray_next;
            wfull <= wfull_next;
        end
    end

    always @(posedge wclk)
        if (wpush) mem[wbin[AW-1:0]] <= wdata;

    assign woverflow = winc & wfull;
    assign wlevel    = wbin - gray2bin(rptr_wq);

    // -------------------------------------------------------- read domain
    reg  [AW:0] rbin, rptr;
    wire [AW:0] wptr_rq;              // write Gray pointer synchronized to rclk
    wire        rpop       = rinc & ~rempty;
    wire [AW:0] rbin_next  = rbin + {{AW{1'b0}}, rpop};
    wire [AW:0] rgray_next = bin2gray(rbin_next);
    wire        rempty_next = (rgray_next == wptr_rq);

    always @(posedge rclk or negedge rrst_n) begin
        if (!rrst_n) begin
            rbin   <= {(AW+1){1'b0}};
            rptr   <= {(AW+1){1'b0}};
            rempty <= 1'b1;
        end else begin
            rbin   <= rbin_next;
            rptr   <= rgray_next;
            rempty <= rempty_next;
        end
    end

    // Registered, look-ahead read (infers simple-dual-port, dual-clock BRAM).
    always @(posedge rclk)
        rdata_q <= mem[rbin_next[AW-1:0]];

    assign rdata  = rdata_q;
    assign rlevel = gray2bin(wptr_rq) - rbin;

    // ----------------------------------------------------- synchronizers
    cdc_sync2 #(.STAGES(2), .WIDTH(AW+1)) u_sync_r2w (
        .clk(wclk), .rst_n(wrst_n), .d(rptr), .q(rptr_wq));
    cdc_sync2 #(.STAGES(2), .WIDTH(AW+1)) u_sync_w2r (
        .clk(rclk), .rst_n(rrst_n), .d(wptr), .q(wptr_rq));

endmodule

`default_nettype wire
