// -----------------------------------------------------------------------------
// spike_encoder.v -- Output event encoding + latency tracking (synthesizable)
//
// Packs each spike into a 32-bit AER-style output word
//     out_data = {tick[15:0], 8'h00, neuron_index[7:0]}   (NIDX_W <= 16)
// and buffers it in a small synchronous FIFO (valid/ready output stream).
// sp_ready = !fifo_full  -> backpressure propagates into the LIF pipeline.
// Latency = cycles from decoder ingress (sp_stamp) to encoding.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
`default_nettype none

module spike_encoder #(
    parameter integer NIDX_W  = 8,
    parameter integer TICK_W  = 16,
    parameter integer STAMP_W = 32,
    parameter integer OUT_AW  = 4
) (
    input  wire                clk,
    input  wire                rst_n,
    input  wire                clear_stats,
    input  wire [STAMP_W-1:0]  now,
    // from LIF core
    input  wire                sp_valid,
    output wire                sp_ready,
    input  wire [NIDX_W-1:0]   sp_nidx,
    input  wire [TICK_W-1:0]   sp_tick,
    input  wire [STAMP_W-1:0]  sp_stamp,
    // AER output stream
    output wire                out_valid,
    input  wire                out_ready,
    output wire [31:0]         out_data,
    // status
    output reg                 spike_pulse,
    output reg  [31:0]         lat_last,
    output reg  [31:0]         lat_max,
    output wire [OUT_AW:0]     out_level
);
    wire full;
    wire take = sp_valid & ~full;
    assign sp_ready = ~full;

    wire [15:0] tick16 = sp_tick[15:0];
    wire [15:0] nidx16 = {{(16-NIDX_W){1'b0}}, sp_nidx};

    sync_fifo #(.DW(32), .AW(OUT_AW)) u_fifo (
        .clk(clk), .rst_n(rst_n), .clr(1'b0),
        .wr_en(take), .wr_data({tick16, nidx16}), .full(full),
        .rd_en(out_valid & out_ready), .rd_data(out_data), .empty(),
        .valid(out_valid), .level(out_level));

    wire [STAMP_W-1:0] lat = now - sp_stamp;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            spike_pulse <= 1'b0; lat_last <= 0; lat_max <= 0;
        end else begin
            spike_pulse <= take;
            if (clear_stats) begin
                lat_last <= 0; lat_max <= 0;
            end else if (take) begin
                lat_last <= lat;
                if (lat > lat_max) lat_max <= lat;
            end
        end
    end
endmodule

// Synchronous FWFT FIFO (distributed-RAM sized).
module sync_fifo #(
    parameter integer DW = 32,
    parameter integer AW = 4
) (
    input  wire          clk,
    input  wire          rst_n,
    input  wire          clr,
    input  wire          wr_en,
    input  wire [DW-1:0] wr_data,
    output wire          full,
    input  wire          rd_en,
    output wire [DW-1:0] rd_data,
    output wire          empty,
    output wire          valid,
    output reg  [AW:0]   level
);
    localparam integer DEPTH = 1 << AW;
    localparam [AW:0]  FULL_LVL = DEPTH;
    reg [DW-1:0] mem [0:DEPTH-1];
    reg [AW-1:0] wp, rp;
    wire do_wr = wr_en & ~full;
    wire do_rd = rd_en & ~empty;
    assign full    = (level == FULL_LVL);
    assign empty   = (level == 0);
    assign valid   = ~empty;
    assign rd_data = mem[rp];
    always @(posedge clk) if (do_wr) mem[wp] <= wr_data;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wp <= 0; rp <= 0; level <= 0;
        end else if (clr) begin
            wp <= 0; rp <= 0; level <= 0;
        end else begin
            if (do_wr) wp <= wp + 1'b1;
            if (do_rd) rp <= rp + 1'b1;
            level <= level + {{AW{1'b0}}, do_wr} - {{AW{1'b0}}, do_rd};
        end
    end
endmodule

`default_nettype wire
