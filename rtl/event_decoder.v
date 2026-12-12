// -----------------------------------------------------------------------------
// event_decoder.v -- Event decode stage (core clock domain, synthesizable)
//
//   * Pops events from the CDC FIFO (FWFT: in_valid = !rempty, pop = take).
//   * Bounds check: x >= SENSOR_W or y >= SENSOR_H -> event discarded and
//     reported on oor_pulse (error counter), never forwarded.
//   * Spatial pooling map: neuron = (y >> POOL_SHIFT) * GRID_X + (x >> POOL_SHIFT)
//     (default 128x128 sensor, 8x8 receptive fields -> 16x16 = 256 neurons).
//   * Synaptic weight by polarity: ON -> cfg_w_on, OFF -> cfg_w_off (signed).
//   * Leak tick = (timestamp_us >> cfg_tick_shift) mod 2**TICK_W.
//   * Ingress stamp = free-running core cycle counter (latency tracking).
//   * Output register with valid/ready; in_ready = enable & (out empty | taken).
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
`default_nettype none

module event_decoder #(
    parameter integer X_W        = 8,
    parameter integer Y_W        = 8,
    parameter integer TS_W       = 32,
    parameter integer W_W        = 16,
    parameter integer TICK_W     = 16,
    parameter integer STAMP_W    = 32,
    parameter integer SENSOR_W   = 128,
    parameter integer SENSOR_H   = 128,
    parameter integer POOL_SHIFT = 3,
    parameter integer NIDX_W     = 8,
    parameter integer EV_W       = TS_W + 1 + Y_W + X_W
) (
    input  wire                  clk,
    input  wire                  rst_n,
    // from CDC FIFO
    input  wire                  in_valid,
    output wire                  in_ready,
    input  wire [EV_W-1:0]       in_data,
    // config
    input  wire                  cfg_enable,
    input  wire [3:0]            cfg_tick_shift,
    input  wire signed [W_W-1:0] cfg_w_on,
    input  wire signed [W_W-1:0] cfg_w_off,
    input  wire [STAMP_W-1:0]    now,
    // to LIF core
    output reg                   out_valid,
    input  wire                  out_ready,
    output reg  [NIDX_W-1:0]     out_nidx,
    output reg  signed [W_W-1:0] out_weight,
    output reg  [TICK_W-1:0]     out_tick,
    output reg  [STAMP_W-1:0]    out_stamp,
    // error monitoring
    output reg                   oor_pulse
);
    localparam integer GRID_X = (SENSOR_W + (1 << POOL_SHIFT) - 1) >> POOL_SHIFT;
    localparam [X_W:0] SW_LIM = SENSOR_W;
    localparam [Y_W:0] SH_LIM = SENSOR_H;

    wire [X_W-1:0]  ex  = in_data[X_W-1:0];
    wire [Y_W-1:0]  ey  = in_data[X_W+Y_W-1:X_W];
    wire            ep  = in_data[X_W+Y_W];
    wire [TS_W-1:0] ets = in_data[EV_W-1:X_W+Y_W+1];

    wire in_range = ({1'b0, ex} < SW_LIM) && ({1'b0, ey} < SH_LIM);
    wire [X_W-1:0] gx = ex >> POOL_SHIFT;
    wire [Y_W-1:0] gy = ey >> POOL_SHIFT;
    /* verilator lint_off UNUSEDSIGNAL */
    wire [31:0]    nidx_full = gy * GRID_X + {{(32-X_W){1'b0}}, gx};   // upper bits unused by design
    /* verilator lint_on UNUSEDSIGNAL */
    wire [TS_W-1:0] ts_shift = ets >> cfg_tick_shift;

    assign in_ready = cfg_enable & (~out_valid | out_ready);
    wire take = in_valid & in_ready;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            out_valid <= 1'b0; out_nidx <= 0; out_weight <= 0; out_tick <= 0;
            out_stamp <= 0; oor_pulse <= 1'b0;
        end else begin
            oor_pulse <= 1'b0;
            if (out_valid & out_ready) out_valid <= 1'b0;
            if (take) begin
                if (in_range) begin
                    out_valid  <= 1'b1;
                    out_nidx   <= nidx_full[NIDX_W-1:0];
                    out_weight <= ep ? cfg_w_on : cfg_w_off;
                    out_tick   <= ts_shift[TICK_W-1:0];
                    out_stamp  <= now;
                end else begin
                    oor_pulse  <= 1'b1;
                end
            end
        end
    end
endmodule

`default_nettype wire
