// -----------------------------------------------------------------------------
// tb_lif_neuron.v -- Self-checking testbench for rtl/lif_neuron.v
//
// Replays vectors produced by python_reference/gen_neuron_vectors.py (bit-exact
// Python model). Every clock cycle the DUT outputs spike / v_mem / sat_pulse /
// acc_sat_pulse are compared against the model; mismatches are counted per
// segment (threshold crossing, leak, repeated spikes, reset, saturation ...).
// Additional built-in checks: spike only on a step cycle, outputs zero during
// and right after asynchronous reset.
// Plusargs: +VEC=<file> +SEG=<file> +vcd
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
`default_nettype none

module tb_lif_neuron;
    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg               rst_n = 1'b0, en = 1'b0, step = 1'b0, clear = 1'b0, in_valid = 1'b0;
    reg  signed [15:0] weight = 16'sd0;
    reg        [15:0] beta = 16'hF000;
    reg  signed [15:0] threshold = 16'sd1024, v_reset = 16'sd0;
    reg               reset_mode = 1'b0;
    wire              spike, sat_pulse, acc_sat_pulse;
    wire signed [15:0] v_mem;

    lif_neuron #(.V_W(16), .W_W(16), .ACC_W(20), .FRAC(16)) dut (
        .clk(clk), .rst_n(rst_n), .en(en), .step(step), .clear(clear),
        .in_valid(in_valid), .in_weight(weight),
        .cfg_beta(beta), .cfg_threshold(threshold), .cfg_v_reset(v_reset),
        .cfg_reset_mode(reset_mode),
        .spike(spike), .v_mem(v_mem), .sat_pulse(sat_pulse), .acc_sat_pulse(acc_sat_pulse));

    localparam integer MAXV = 65536;
    reg [95:0] vec [0:MAXV-1];
    reg [8*64-1:0] vecfile, segfile;
    integer i, errors, checks, seg, k, nspk;
    integer seg_err [0:63];
    integer seg_chk [0:63];
    reg [8*48-1:0] seg_name [0:63];
    integer fd, sid, r, fd_dump;
    reg [8*64-1:0] dumpfile;
    reg [8*48-1:0] nm;

    // --- independent protocol check: spike may only follow a step cycle
    reg step_q;
    always @(posedge clk) step_q <= step & en & ~clear & rst_n;
    always @(negedge clk) begin
        if (rst_n && spike && !step_q) begin
            $display("ASSERTION FAILED t=%0t: spike without step", $time);
            errors = errors + 1;
        end
    end

    initial begin
        if (!$value$plusargs("VEC=%s", vecfile)) vecfile = "simulation/vectors/lif_neuron_vectors.hex";
        if (!$value$plusargs("SEG=%s", segfile)) segfile = "simulation/vectors/lif_neuron_segments.txt";
        if ($test$plusargs("vcd")) begin
            $dumpfile("simulation/waves/tb_lif_neuron.vcd");
            $dumpvars(0, tb_lif_neuron);
        end
        for (k = 0; k < 64; k = k + 1) begin seg_err[k] = 0; seg_chk[k] = 0; seg_name[k] = "?"; end
        fd = $fopen(segfile, "r");
        if (fd != 0) begin
            while (!$feof(fd)) begin
                r = $fscanf(fd, "%d %s\n", sid, nm);
                if (r == 2) seg_name[sid] = nm;
            end
            $fclose(fd);
        end
        fd_dump = 0;
        if ($value$plusargs("DUMP=%s", dumpfile)) begin
            fd_dump = $fopen(dumpfile, "w");
            $fdisplay(fd_dump, "segment,step,spike,v_rtl,v_expected");
        end
        for (k = 0; k < MAXV; k = k + 1) vec[k] = {4'hF, 92'd0};
        $readmemh(vecfile, vec);

        errors = 0; checks = 0; seg = 0; nspk = 0;
        #12 rst_n = 1'b1;
        i = 0;
        while (vec[i][95:92] != 4'hF) begin
            case (vec[i][95:92])
                4'h3: seg = vec[i][7:0];
                4'h1: begin
                    beta       = vec[i][79:64];
                    threshold  = vec[i][63:48];
                    v_reset    = vec[i][47:32];
                    reset_mode = vec[i][0];
                end
                4'h2: begin       // asynchronous reset pulse between clock edges
                    rst_n = 1'b0;
                    #1;
                    checks = checks + 1; seg_chk[seg] = seg_chk[seg] + 1;
                    if (v_mem !== 16'sd0 || spike !== 1'b0) begin
                        $display("FAIL t=%0t seg=%0s: async reset did not clear (v=%0d spike=%b)",
                                 $time, seg_name[seg], v_mem, spike);
                        errors = errors + 1; seg_err[seg] = seg_err[seg] + 1;
                    end
                    #1 rst_n = 1'b1;
                end
                4'h0: begin
                    en       = vec[i][64];
                    step     = vec[i][65];
                    clear    = vec[i][66];
                    in_valid = vec[i][67];
                    weight   = vec[i][63:48];
                    @(posedge clk); #1;
                    checks = checks + 1; seg_chk[seg] = seg_chk[seg] + 1;
                    if (spike) nspk = nspk + 1;
                    if (fd_dump) $fdisplay(fd_dump, "%0d,%0d,%0d,%0d,%0d", seg, step, spike, v_mem, $signed(vec[i][31:16]));
                    if (spike !== vec[i][32] || v_mem !== vec[i][31:16] ||
                        sat_pulse !== vec[i][33] || acc_sat_pulse !== vec[i][34]) begin
                        errors = errors + 1; seg_err[seg] = seg_err[seg] + 1;
                        if (errors <= 20)
                            $display("FAIL t=%0t rec=%0d seg=%0s: got spk=%b v=%0d sat=%b asat=%b exp spk=%b v=%0d sat=%b asat=%b",
                                     $time, i, seg_name[seg], spike, v_mem, sat_pulse, acc_sat_pulse,
                                     vec[i][32], $signed(vec[i][31:16]), vec[i][33], vec[i][34]);
                    end
                end
                default: begin
                    $display("FAIL: bad record type at %0d", i); errors = errors + 1;
                end
            endcase
            i = i + 1;
        end

        if (fd_dump) $fclose(fd_dump);
        $display("---------------------------------------------------------------");
        $display(" tb_lif_neuron segment report");
        for (k = 0; k <= seg; k = k + 1)
            $display("  [%0s] %-32s checks=%0d errors=%0d",
                     (seg_err[k] == 0) ? "PASS" : "FAIL", seg_name[k], seg_chk[k], seg_err[k]);
        $display("  total checks=%0d  spikes observed=%0d  errors=%0d", checks, nspk, errors);
        if (errors == 0 && checks > 0) $display("TEST tb_lif_neuron: PASS");
        else                            $display("TEST tb_lif_neuron: FAIL");
        $finish;
    end
endmodule

`default_nettype wire
