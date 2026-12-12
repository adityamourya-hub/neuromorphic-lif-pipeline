// -----------------------------------------------------------------------------
// dvs_event_rx.v -- DVS event-stream input interface (clk_dvs domain)
//
// This is the LOGICAL event interface of a Dynamic Vision Sensor, NOT a camera
// driver. It assumes events are presented on a parallel bus that is synchronous
// to clk_dvs (e.g. the output of a board-specific AER/MIPI/USB bridge). A real
// sensor needs an additional, board-specific PHY/handshake front-end (e.g. a
// 4-phase AER REQ/ACK receiver with its own synchronizers) -- out of scope here.
//
// Event fields: x, y, polarity, valid, optional sensor timestamp (us).
// A DVS cannot generally be stalled, so the interface is valid-driven:
//   * each cam_valid event is registered, timestamped and pushed into the
//     async FIFO that follows (burst buffering, CDC to the core clock);
//   * if the FIFO is full (or the interface is disabled) the event is
//     DROPPED BUT COUNTED (cnt_dropped) and overflow_sticky is set -- events are
//     never lost silently;
//   * cam_ready (= FIFO not full and enabled) is provided for sources that CAN
//     honour backpressure.
// Timestamp: sensor timestamp when cfg_use_sensor_ts=1, otherwise a local
// microsecond counter (US_DIV clk_dvs cycles per us).
// FIFO word layout: {ts[TS_W-1:0], pol, y[Y_W-1:0], x[X_W-1:0]}.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
`default_nettype none

module dvs_event_rx #(
    parameter integer X_W    = 8,
    parameter integer Y_W    = 8,
    parameter integer TS_W   = 32,
    parameter integer US_DIV = 50,                 // clk_dvs cycles per microsecond
    parameter integer AW     = 9,                  // FIFO address width (for level)
    parameter integer EV_W   = TS_W + 1 + Y_W + X_W
) (
    input  wire              clk,
    input  wire              rst_n,
    // camera event bus (synchronous to clk)
    input  wire              cam_valid,
    input  wire [X_W-1:0]    cam_x,
    input  wire [Y_W-1:0]    cam_y,
    input  wire              cam_pol,
    input  wire [TS_W-1:0]   cam_ts,
    output wire              cam_ready,
    // configuration (already synchronized into clk domain; quasi-static)
    input  wire              cfg_enable,
    input  wire              cfg_use_sensor_ts,
    input  wire              clear_counters,       // 1-cycle pulse
    // async FIFO write side
    output wire              fifo_winc,
    output wire [EV_W-1:0]   fifo_wdata,
    input  wire              fifo_wfull,
    input  wire [AW:0]       fifo_wlevel,
    // status (clk domain)
    output reg  [31:0]       cnt_accepted,
    output reg  [31:0]       cnt_dropped,
    output reg  [AW:0]       fifo_hwm,             // high-water mark
    output reg               overflow_sticky,
    output reg  [TS_W-1:0]   local_us
);
    // ---- input register stage (IOB-friendly)
    reg            v_q, pol_q;
    reg [X_W-1:0]  x_q;
    reg [Y_W-1:0]  y_q;
    reg [TS_W-1:0] ts_q;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            v_q <= 1'b0; pol_q <= 1'b0; x_q <= 0; y_q <= 0; ts_q <= 0;
        end else begin
            v_q <= cam_valid;  pol_q <= cam_pol;  x_q <= cam_x;  y_q <= cam_y;
            ts_q <= cam_ts;
        end
    end

    // ---- local microsecond time base
    localparam integer PW = (US_DIV > 1) ? $clog2(US_DIV) : 1;
    localparam [PW-1:0] PRESC_LAST = US_DIV - 1;
    reg [PW-1:0] presc;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            presc <= 0; local_us <= 0;
        end else if (presc == PRESC_LAST) begin
            presc <= 0; local_us <= local_us + 1'b1;
        end else begin
            presc <= presc + 1'b1;
        end
    end

    // ---- accept / drop
    wire accept = v_q &  cfg_enable & ~fifo_wfull;
    wire drop   = v_q & (~cfg_enable | fifo_wfull);
    assign fifo_winc  = accept;
    assign fifo_wdata = {(cfg_use_sensor_ts ? ts_q : local_us), pol_q, y_q, x_q};
    assign cam_ready  = cfg_enable & ~fifo_wfull;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cnt_accepted <= 0; cnt_dropped <= 0; fifo_hwm <= 0; overflow_sticky <= 1'b0;
        end else if (clear_counters) begin
            cnt_accepted <= 0; cnt_dropped <= 0; fifo_hwm <= 0; overflow_sticky <= 1'b0;
        end else begin
            if (accept) cnt_accepted <= cnt_accepted + 1'b1;
            if (drop)   cnt_dropped  <= cnt_dropped  + 1'b1;
            if (v_q & cfg_enable & fifo_wfull) overflow_sticky <= 1'b1;
            if (fifo_wlevel > fifo_hwm) fifo_hwm <= fifo_wlevel;
        end
    end
endmodule

`default_nettype wire
