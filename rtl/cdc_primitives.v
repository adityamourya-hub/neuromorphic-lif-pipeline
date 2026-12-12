// -----------------------------------------------------------------------------
// cdc_primitives.v  --  Clock-domain-crossing building blocks (synthesizable)
//
//   rst_sync      : asynchronous-assert / synchronous-deassert reset bridge
//   cdc_sync2     : N-flop level synchronizer for INDEPENDENT single-bit signals
//   cdc_pulse     : toggle-based pulse synchronizer (single events)
//   cdc_handshake : req/ack (4-phase-equivalent, toggle encoded) multi-bit bus
//                   transfer -- the safe way to move a coherent multi-bit value
//
// Why a plain 2-flop synchronizer is NOT sufficient for an arbitrary bus:
//   Each bit of a bus resolves metastability independently and the bits see
//   different routing skew. If several bits change at the same time, the
//   destination can capture a mixture of old and new bits (e.g. 0111 -> 1000
//   may be sampled as 1111 or 0000), a value that never existed in the source
//   domain. Safe multi-bit crossings therefore use (a) Gray coding when the
//   value changes by at most one bit per source clock (FIFO pointers), or (b) a
//   handshake that holds the bus stable while a single synchronized control
//   bit qualifies it (cdc_handshake below), or (c) an asynchronous FIFO.
//
// All synchronizer flops carry ASYNC_REG so Vivado places them in one slice
// and reports them in report_cdc. Constraints: see constraints/*.xdc.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
`default_nettype none

module rst_sync #(
    parameter integer STAGES = 2
) (
    input  wire clk,
    input  wire arst_n,    // asynchronous, active-low reset request
    output wire rst_n      // asserted asynchronously, released synchronously
);
    (* ASYNC_REG = "TRUE" *) reg [STAGES-1:0] sr;
    always @(posedge clk or negedge arst_n) begin
        if (!arst_n) sr <= {STAGES{1'b0}};
        else         sr <= {sr[STAGES-2:0], 1'b1};
    end
    assign rst_n = sr[STAGES-1];
endmodule

// Level synchronizer. WIDTH > 1 is allowed ONLY for (a) bits that are mutually
// independent, (b) quasi-static values (configuration written while the
// consumer is idle), or (c) Gray-coded values that change by at most one bit
// per source clock (async_fifo pointers). It gives no coherency guarantee for
// an arbitrary multi-bit bus -- use cdc_handshake or async_fifo for that.
module cdc_sync2 #(
    parameter integer STAGES    = 2,
    parameter integer WIDTH     = 1,
    parameter [WIDTH-1:0] RESET_VAL = {WIDTH{1'b0}}
) (
    input  wire             clk,
    input  wire             rst_n,
    input  wire [WIDTH-1:0] d,
    output wire [WIDTH-1:0] q
);
    // Flat shift register: stage k occupies bits [k*WIDTH +: WIDTH].
    (* ASYNC_REG = "TRUE" *) reg [STAGES*WIDTH-1:0] sr;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) sr <= {STAGES{RESET_VAL}};
        else        sr <= {sr[(STAGES-1)*WIDTH-1:0], d};
    end
    assign q = sr[STAGES*WIDTH-1 -: WIDTH];
endmodule

// Pulse synchronizer: a single-cycle pulse in src_clk produces a single-cycle
// pulse in dst_clk. Pulses must be separated by >= 3 dst_clk cycles + 1 src
// cycle, otherwise two pulses can merge (documented in docs/CDC.md).
module cdc_pulse (
    input  wire src_clk,
    input  wire src_rst_n,
    input  wire src_pulse,
    input  wire dst_clk,
    input  wire dst_rst_n,
    output wire dst_pulse
);
    reg src_tgl;
    always @(posedge src_clk or negedge src_rst_n)
        if (!src_rst_n)     src_tgl <= 1'b0;
        else if (src_pulse) src_tgl <= ~src_tgl;

    wire dst_tgl;
    cdc_sync2 #(.STAGES(2)) u_sync (.clk(dst_clk), .rst_n(dst_rst_n), .d(src_tgl), .q(dst_tgl));

    reg dst_tgl_q;
    always @(posedge dst_clk or negedge dst_rst_n)
        if (!dst_rst_n) dst_tgl_q <= 1'b0;
        else            dst_tgl_q <= dst_tgl;
    assign dst_pulse = dst_tgl ^ dst_tgl_q;
endmodule

// Multi-bit handshake synchronizer.
//   * src_send while !src_busy latches src_data and toggles req.
//   * The latched bus is held stable until ack returns, so the destination,
//     which only samples it after req has passed its own 2-flop synchronizer,
//     always sees a settled, coherent value.
//   * Latency ~ 2-3 dst cycles forward + 2-3 src cycles back.
// Constraint: set_max_delay -datapath_only on src_data_q -> dst_data paths.
module cdc_handshake #(
    parameter integer WIDTH = 32
) (
    input  wire             src_clk,
    input  wire             src_rst_n,
    input  wire             src_send,
    input  wire [WIDTH-1:0] src_data,
    output wire             src_busy,
    input  wire             dst_clk,
    input  wire             dst_rst_n,
    output reg  [WIDTH-1:0] dst_data,
    output reg              dst_valid   // 1-cycle pulse when dst_data updates
);
    reg             req_tgl;
    reg [WIDTH-1:0] src_data_q;
    wire            ack_sync;

    always @(posedge src_clk or negedge src_rst_n) begin
        if (!src_rst_n) begin
            req_tgl    <= 1'b0;
            src_data_q <= {WIDTH{1'b0}};
        end else if (src_send && !src_busy) begin
            src_data_q <= src_data;
            req_tgl    <= ~req_tgl;
        end
    end
    assign src_busy = (req_tgl != ack_sync);

    wire req_sync;
    cdc_sync2 #(.STAGES(2)) u_req (.clk(dst_clk), .rst_n(dst_rst_n), .d(req_tgl), .q(req_sync));
    reg  req_sync_q;
    always @(posedge dst_clk or negedge dst_rst_n) begin
        if (!dst_rst_n) begin
            req_sync_q <= 1'b0;
            dst_data   <= {WIDTH{1'b0}};
            dst_valid  <= 1'b0;
        end else begin
            req_sync_q <= req_sync;
            dst_valid  <= 1'b0;
            if (req_sync != req_sync_q) begin
                dst_data  <= src_data_q;   // stable: held by source until ack
                dst_valid <= 1'b1;
            end
        end
    end
    // Acknowledge = the request level as seen (and consumed) by the destination.
    cdc_sync2 #(.STAGES(2)) u_ack (.clk(src_clk), .rst_n(src_rst_n), .d(req_sync_q), .q(ack_sync));
endmodule

`default_nettype wire
