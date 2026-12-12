// -----------------------------------------------------------------------------
// clkgen_arty_sim.v -- SIMULATION-ONLY behavioural model of rtl/clkgen_arty.v
// Generates clk_core = 100 MHz and clk_dvs ~= 48.2 MHz with an incommensurate
// period so that the CDC paths see continuously drifting phase, as with truly
// asynchronous clocks. Never add this file to a synthesis file list.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
`default_nettype none
/* verilator lint_off UNUSEDSIGNAL */  // clk100_in unused by the behavioural model
/* verilator lint_off BLKSEQ */        // testbench-style clock generation
module clkgen_arty (
    input  wire clk100_in,
    input  wire rst_n_in,
    output wire clk_core,
    output wire clk_dvs,
    output wire locked
);
    reg c_core = 1'b0, c_dvs = 1'b0, lk = 1'b0;
    always #5     c_core = ~c_core;     // 100 MHz
    always #10.37 c_dvs  = ~c_dvs;      // ~48.2 MHz, incommensurate with core
    initial begin #200 lk = 1'b1; end
    assign clk_core = c_core;
    assign clk_dvs  = c_dvs;
    assign locked   = lk & rst_n_in;
endmodule
`default_nettype wire
