// -----------------------------------------------------------------------------
// dvs_event_gen.v -- Synthesizable synthetic DVS event source (clk_dvs domain)
//
// Used ONLY for on-board demonstration on the Arty A7 (which has no event
// camera). It emulates a vertical edge sweeping across a 128x128 sensor:
// events cluster around the bar position (ON polarity on the leading edge,
// OFF on the trailing edge) with LFSR-driven y and jitter, so pooled neurons
// along the bar integrate enough events to spike.
//
// rate_sel: 0 -> ~1 k ev/s, 1 -> ~10 k ev/s (reference workload),
//           2 -> ~100 k ev/s, 3 -> burst mode (BURST_LEN back-to-back events
//           every ~10 ms, used to demonstrate FIFO absorption / overflow).
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
`default_nettype none

module dvs_event_gen #(
    parameter integer CLK_HZ    = 50_000_000,
    parameter integer BURST_LEN = 1024
) (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       enable,
    input  wire [1:0] rate_sel,
    output reg        ev_valid,
    output reg  [7:0] ev_x,
    output reg  [7:0] ev_y,
    output reg        ev_pol
);
    localparam integer P_1K   = CLK_HZ / 1_000;
    localparam integer P_10K  = CLK_HZ / 10_000;
    localparam integer P_100K = CLK_HZ / 100_000;
    localparam integer P_BURST_GAP = CLK_HZ / 100;          // 10 ms
    localparam integer P_BAR  = CLK_HZ / 200;               // bar moves 1 px / 5 ms

    reg [31:0] lfsr;
    reg [31:0] cnt;
    reg [31:0] bar_cnt;
    reg [6:0]  bar_x;
    reg [15:0] burst_left;

    wire [31:0] period = (rate_sel == 2'd0) ? P_1K :
                         (rate_sel == 2'd1) ? P_10K :
                         (rate_sel == 2'd2) ? P_100K : P_BURST_GAP;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            lfsr <= 32'hACE1_2468;  cnt <= 0;  bar_cnt <= 0;  bar_x <= 0;
            burst_left <= 0;  ev_valid <= 1'b0;  ev_x <= 0;  ev_y <= 0;  ev_pol <= 1'b0;
        end else begin
            // Galois LFSR, taps 32,22,2,1
            lfsr <= {lfsr[30:0], 1'b0} ^ (lfsr[31] ? 32'h0040_0007 : 32'h0);
            // bar motion
            if (bar_cnt >= P_BAR - 1) begin bar_cnt <= 0; bar_x <= bar_x + 1'b1; end
            else bar_cnt <= bar_cnt + 1'b1;

            ev_valid <= 1'b0;
            if (enable) begin
                if (burst_left != 0) begin
                    burst_left <= burst_left - 1'b1;
                    ev_valid   <= 1'b1;
                end else if (cnt >= period - 1) begin
                    cnt <= 0;
                    if (rate_sel == 2'd3) burst_left <= BURST_LEN[15:0];
                    else                  ev_valid   <= 1'b1;
                end else begin
                    cnt <= cnt + 1'b1;
                end
                // event payload (used when ev_valid is set this cycle)
                ev_pol <= lfsr[7];
                ev_x   <= {1'b0, bar_x + {4'd0, lfsr[2:0]} - (lfsr[7] ? 7'd0 : 7'd4)};
                ev_y   <= {1'b0, lfsr[14:8]};
            end
        end
    end
endmodule

`default_nettype wire
