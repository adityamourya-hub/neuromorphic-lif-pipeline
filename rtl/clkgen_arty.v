// -----------------------------------------------------------------------------
// clkgen_arty.v -- Clock generation for the Arty A7-35T (100 MHz oscillator)
//
//   clk_core = 100 MHz (LIF pipeline), clk_dvs = 50 MHz (event interface)
//   MMCM: VCO = 100 MHz * 10 / 1 = 1000 MHz ; CLKOUT0 /10 = 100 MHz ;
//         CLKOUT1 /20 = 50 MHz.
//
// Synthesizable: instantiates an MMCME2_BASE and BUFGs (Xilinx 7-series).
// The behavioural replacement used in simulation lives in
// testbench/models/clkgen_arty_sim.v (same module name, never synthesized).
//
// On hardware both clocks derive from one oscillator, i.e. they are related.
// The XDC nevertheless declares them asynchronous (set_clock_groups), which is
// the conservative choice: correctness relies only on the CDC structures, so a
// separate camera-provided clock can replace clk_dvs without RTL changes.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
`default_nettype none

module clkgen_arty (
    input  wire clk100_in,
    input  wire rst_n_in,
    output wire clk_core,
    output wire clk_dvs,
    output wire locked
);
    wire clkfb, clk0_u, clk1_u;
    MMCME2_BASE #(
        .BANDWIDTH("OPTIMIZED"), .CLKIN1_PERIOD(10.0),
        .DIVCLK_DIVIDE(1), .CLKFBOUT_MULT_F(10.0),
        .CLKOUT0_DIVIDE_F(10.0), .CLKOUT1_DIVIDE(20),
        .STARTUP_WAIT("FALSE")
    ) u_mmcm (
        .CLKIN1(clk100_in), .CLKFBIN(clkfb), .CLKFBOUT(clkfb), .CLKFBOUTB(),
        .CLKOUT0(clk0_u), .CLKOUT0B(), .CLKOUT1(clk1_u), .CLKOUT1B(),
        .CLKOUT2(), .CLKOUT2B(), .CLKOUT3(), .CLKOUT3B(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6(),
        .LOCKED(locked), .PWRDWN(1'b0), .RST(~rst_n_in));
    BUFG u_bufg0 (.I(clk0_u), .O(clk_core));
    BUFG u_bufg1 (.I(clk1_u), .O(clk_dvs));
endmodule

`default_nettype wire
