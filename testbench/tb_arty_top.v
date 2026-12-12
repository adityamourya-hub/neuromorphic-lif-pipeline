// -----------------------------------------------------------------------------
// tb_arty_top.v -- Board-level smoke test of rtl/arty_neuro_top.v
//
// Uses testbench/models/clkgen_arty_sim.v in place of the MMCM. Runs the
// synthetic DVS generator at ~100 k ev/s for 4 ms of simulated time and checks:
//   * MMCM-lock / reset sequencing releases the design
//   * events flow end-to-end (accepted == processed, no drops, no OOR)
//   * the pooled bar stimulus produces spikes; spike LED is driven
//   * btn[0] clears the counters through the CSR path
//   * sw[3] (forced backpressure) leads to counted overflow, LED[1] lights
//   * no X on any LED output after reset
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
`default_nettype none

module tb_arty_top;
    reg        clk100 = 1'b0;
    always #5 clk100 = ~clk100;
    reg        ck_rst = 1'b0;
    reg  [3:0] sw  = 4'b0110;            // generator on, ~100 k ev/s, no backpressure
    reg  [3:0] btn = 4'b0000;
    wire [3:0] led;
    wire       led0_g, led1_r;
    integer    errors = 0;

    arty_neuro_top dut (.CLK100MHZ(clk100), .ck_rst(ck_rst), .sw(sw), .btn(btn),
                        .led(led), .led0_g(led0_g), .led1_r(led1_r));

    task fail(input [8*80-1:0] m); begin errors = errors + 1; $display("FAIL t=%0t: %0s", $time, m); end endtask

    always @(posedge dut.clk_core) if (dut.rst_core_n)
        if (^led === 1'bx || ^led0_g === 1'bx || ^led1_r === 1'bx) begin
            fail("X on LED outputs"); $finish;
        end

    reg seen_spike_led = 1'b0;
    always @(posedge dut.clk_core) if (led[0]) seen_spike_led <= 1'b1;

    initial begin
        if ($test$plusargs("vcd")) begin
            $dumpfile("simulation/waves/tb_arty_top.vcd"); $dumpvars(0, tb_arty_top);
        end
        #1000 ck_rst = 1'b1;
        #1000;
        if (led1_r !== 1'b0) fail("led1_r should indicate MMCM locked");
        #4_000_000;                                   // 4 ms of traffic
        $display("  accepted=%0d dropped=%0d processed=%0d spikes=%0d oor=%0d",
                 dut.u_neuro.d_acc, dut.u_neuro.d_drop, dut.u_neuro.c_proc,
                 dut.u_neuro.c_spk, dut.u_neuro.c_oor);
        if (dut.u_neuro.d_acc < 300)  fail("too few events accepted at ~100 k ev/s");
        if (dut.u_neuro.d_drop != 0)  fail("unexpected drops without backpressure");
        if (dut.u_neuro.c_oor  != 0)  fail("generator produced out-of-range events");
        if (dut.u_neuro.c_proc + 2 < dut.u_neuro.d_acc) fail("events not processed");
        if (dut.u_neuro.c_spk == 0)   fail("bar stimulus produced no spikes");
        if (!seen_spike_led)          fail("spike LED never lit");

        // clear counters via button
        btn[0] = 1'b1; #2000; btn[0] = 1'b0; #2000;
        if (dut.u_neuro.c_proc > 5) fail("btn[0] did not clear core counters");

        // forced backpressure -> overflow must be detected and counted
        sw[3] = 1'b1;
        #8_000_000;
        $display("  backpressure: accepted=%0d dropped=%0d overflow_led=%b",
                 dut.u_neuro.d_acc, dut.u_neuro.d_drop, led[1]);
        if (dut.u_neuro.d_drop == 0) fail("no counted drops under forced backpressure");
        if (led[1] !== 1'b1)         fail("overflow LED not lit");

        if (errors == 0) $display("TEST tb_arty_top: PASS");
        else             $display("TEST tb_arty_top: FAIL");
        $finish;
    end
endmodule

`default_nettype wire
