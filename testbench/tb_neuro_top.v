// -----------------------------------------------------------------------------
// tb_neuro_top.v -- System-level self-checking testbench for rtl/neuro_top.v
//
// Two asynchronous clocks (clk_core 100 MHz, clk_dvs period = +DVS_PERIOD).
// Layered checking (all automatic, any mismatch -> FAIL):
//   L0  DVS interface : every registered camera event is either written to the
//       FIFO with the correct packed fields or dropped; TB counts both.
//   L1  CDC integrity : sequence popped from the async FIFO == sequence written.
//   L2  Decoder       : decoded (nidx, weight, tick) == reference decode of the
//       popped word; out-of-range events filtered and counted.
//   L3  LIF core      : spikes at the AER output == behavioural LIF model driven
//       by the decoded stream (bit-exact, same LUT); final state RAM == model.
//   L4  CSR           : hardware counters == TB counts for every scenario.
// Scenarios: csr defaults/rw, reference rate (10 k ev/s), max rate, same-neuron
//   hazards, burst + backpressure + FIFO overflow, random backpressure,
//   out-of-range events, leak reconfiguration mid-traffic, subtract reset mode,
//   reset mid-stream, clear counters, interface disable.
// Logs for the independent Python check (python_reference/check_core_trace.py):
//   simulation/logs/core_events.log, spikes.log, final_state.log
// Plusargs: +DVS_PERIOD=<ns> +SEED=<n> +vcd
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
`default_nettype none

module tb_neuro_top;
    // ------------------------------------------------------------- clocks
    real dvs_period = 20.74;
    integer seed = 11;
    reg clk_core = 1'b0, clk_dvs = 1'b0;
    always #5.0 clk_core = ~clk_core;
    always #(dvs_period/2.0) clk_dvs = ~clk_dvs;

    // ---------------------------------------------------------------- DUT
    reg         arst_n = 1'b0;
    reg         cam_valid = 1'b0, cam_pol = 1'b0;
    reg  [7:0]  cam_x = 0, cam_y = 0;
    reg  [31:0] cam_ts = 0;
    wire        cam_ready;
    reg  [7:0]  csr_addr = 0;
    reg  [31:0] csr_wdata = 0;
    reg         csr_we = 1'b0, csr_re = 1'b0;
    wire [31:0] csr_rdata;
    wire        out_valid;
    reg         out_ready = 1'b1;
    wire [31:0] out_data;
    wire        ind_spike, ind_overflow, ind_busy;

    neuro_top #(.US_DIV(50)) dut (
        .clk_dvs(clk_dvs), .clk_core(clk_core), .arst_n(arst_n),
        .cam_valid(cam_valid), .cam_x(cam_x), .cam_y(cam_y), .cam_pol(cam_pol),
        .cam_ts(cam_ts), .cam_ready(cam_ready),
        .csr_addr(csr_addr), .csr_wdata(csr_wdata), .csr_we(csr_we), .csr_re(csr_re),
        .csr_rdata(csr_rdata),
        .out_valid(out_valid), .out_ready(out_ready), .out_data(out_data),
        .ind_spike(ind_spike), .ind_overflow(ind_overflow), .ind_busy(ind_busy));

    // ------------------------------------------------------ bookkeeping
    integer errors = 0, scen = 0;
    integer scen_err [0:31];
    reg [8*40-1:0] scen_name [0:31];
    integer tb_drv = 0, tb_acc = 0, tb_drop = 0, tb_oor = 0, tb_proc = 0, tb_spk = 0, tb_exp_spk = 0;
    integer fd_ev, fd_sp, fd_fs;

    task fail(input [8*96-1:0] msg);
        begin
            errors = errors + 1; scen_err[scen] = scen_err[scen] + 1;
            if (errors <= 40) $display("FAIL t=%0t [%0s] %0s", $time, scen_name[scen], msg);
        end
    endtask

    // --------------------------------------------------- generic queues
    localparam integer QN = 65536;
    // driven camera events
    reg  [7:0]  dq_x [0:QN-1];  reg [7:0] dq_y [0:QN-1];  reg dq_p [0:QN-1];  reg [31:0] dq_ts [0:QN-1];
    integer dq_w = 0, dq_r = 0;
    // CDC queue: words written into the async FIFO
    reg [48:0] cq [0:QN-1];  integer cq_w = 0, cq_r = 0;
    // decoder expectation queue
    reg [7:0]  eq_n [0:QN-1]; reg [15:0] eq_wt [0:QN-1]; reg [15:0] eq_t [0:QN-1];
    integer eq_w = 0, eq_r = 0;
    // expected spikes
    reg [7:0]  sq_n [0:QN-1]; reg [15:0] sq_t [0:QN-1];
    integer sq_w = 0, sq_r = 0;

    // ---------------------------------------------- behavioural LIF model
    integer m_v [0:255];  integer m_t [0:255];  integer m_lut [0:255];
    integer k;
    function integer sx16(input [15:0] v); begin sx16 = {{16{v[15]}}, v}; end endfunction
    function integer leak_f(input integer v, input integer d);
        reg signed [63:0] p, vv, dd;
        begin
            vv = v; dd = d; p = vv * dd;
            if (p < 0) leak_f = (p + 65535) >>> 16; else leak_f = p >>> 16;
        end
    endfunction
    task model_build_lut(input [15:0] beta);
        reg [63:0] t;
        begin
            m_lut[0] = 65536;
            for (k = 1; k < 256; k = k + 1) begin t = m_lut[k-1] * beta; m_lut[k] = t >> 16; end
        end
    endtask
    task model_reset;
        begin for (k = 0; k < 256; k = k + 1) begin m_v[k] = 0; m_t[k] = 0; end end
    endtask
    // returns 1 if spike
    function model_step(input integer n, input integer w, input integer tick,
                        input integer th, input integer vr, input integer mode);
        integer dt, s, li;
        begin
            dt = (tick - m_t[n]) & 16'hFFFF;
            if (dt > 255) dt = 255;
            li = leak_f(m_v[n], m_lut[dt]);
            s  = li + w;
            if (s > 32767) s = 32767;
            if (s < -32768) s = -32768;
            if (s >= th) begin
                model_step = 1'b1;
                if (mode) begin m_v[n] = (s - th > 32767) ? 32767 : (s - th); end
                else m_v[n] = vr;
            end else begin
                model_step = 1'b0; m_v[n] = s;
            end
            m_t[n] = tick & 16'hFFFF;
        end
    endfunction

    // ------------------------------------------------------ monitors
    // L0: DVS-side accept/drop (dvs clock domain)
    always @(posedge clk_dvs) begin
        if (dut.rst_dvs_n && dut.u_rx.v_q) begin
            if (dq_r >= dq_w) fail("registered camera event with no driven event");
            else begin
                if (dut.f_winc) begin
                    if (dut.f_wdata[7:0] !== dq_x[dq_r % QN] || dut.f_wdata[15:8] !== dq_y[dq_r % QN] ||
                        dut.f_wdata[16] !== dq_p[dq_r % QN] ||
                        (dut.dvs_cfg[1] && dut.f_wdata[48:17] !== dq_ts[dq_r % QN]))
                        fail("FIFO write word does not match driven camera event");
                    cq[cq_w % QN] = dut.f_wdata; cq_w = cq_w + 1; tb_acc = tb_acc + 1;
                end else begin
                    tb_drop = tb_drop + 1;
                    if (!dut.f_wfull && dut.dvs_cfg[0]) fail("event dropped while FIFO not full and enabled");
                end
                dq_r = dq_r + 1;
            end
        end
    end

    // L1 + L2: FIFO pop -> CDC compare -> expected decode (core clock domain)
    reg [7:0]  px, py; reg pp; reg [31:0] pts; reg [31:0] ptick;
    always @(posedge clk_core) begin
        if (dut.rst_core_n && dut.f_rinc) begin
            if (cq_r >= cq_w) fail("FIFO pop with no written word (CDC underflow)");
            else if (dut.f_rdata !== cq[cq_r % QN]) fail("CDC: popped word differs from written word");
            cq_r = cq_r + 1;
            px = dut.f_rdata[7:0]; py = dut.f_rdata[15:8]; pp = dut.f_rdata[16]; pts = dut.f_rdata[48:17];
            if (px >= 128 || py >= 128) tb_oor = tb_oor + 1;
            else begin
                ptick = pts >> dut.r_tick_shift;
                eq_n[eq_w % QN]  = {py[6:3], px[6:3]};
                eq_wt[eq_w % QN] = pp ? dut.r_won : dut.r_woff;
                eq_t[eq_w % QN]  = ptick[15:0];
                eq_w = eq_w + 1;
            end
        end
    end

    // L2 + L3: core issue handshake -> decode compare -> model
    reg spk;
    always @(posedge clk_core) begin
        if (dut.rst_core_n && dut.u_core.ev_valid && dut.u_core.ev_ready) begin
            if (eq_r >= eq_w) fail("core consumed an event the decoder model did not expect");
            else if (dut.u_core.ev_nidx !== eq_n[eq_r % QN] || dut.u_core.ev_weight !== eq_wt[eq_r % QN] ||
                     dut.u_core.ev_tick !== eq_t[eq_r % QN])
                fail("decoder output mismatch (nidx/weight/tick)");
            eq_r = eq_r + 1;
            tb_proc = tb_proc + 1;
            $fdisplay(fd_ev, "E %0d %0d %0d", dut.u_core.ev_nidx, sx16(dut.u_core.ev_weight), dut.u_core.ev_tick);
            spk = model_step(dut.u_core.ev_nidx, sx16(dut.u_core.ev_weight), dut.u_core.ev_tick,
                             sx16(dut.r_thresh), sx16(dut.r_vreset), dut.r_reset_mode);
            if (spk) begin
                sq_n[sq_w % QN] = dut.u_core.ev_nidx; sq_t[sq_w % QN] = dut.u_core.ev_tick;
                sq_w = sq_w + 1; tb_exp_spk = tb_exp_spk + 1;
            end
        end
    end

    // L3: AER output handshake -> expected spike queue
    always @(posedge clk_core) begin
        if (dut.rst_core_n && out_valid && out_ready) begin
            if (sq_r >= sq_w) fail("unexpected spike at AER output");
            else if (out_data[7:0] !== sq_n[sq_r % QN] || out_data[31:16] !== sq_t[sq_r % QN] ||
                     out_data[15:8] !== 8'h00)
                fail("AER spike word mismatch");
            sq_r = sq_r + 1; tb_spk = tb_spk + 1;
            $fdisplay(fd_sp, "S %0d %0d", out_data[7:0], out_data[31:16]);
        end
    end

    // model follows LUT rebuilds and resets of the DUT. The model LUT is
    // rebuilt on the LAST build cycle (lut_k == 255), when no event can issue,
    // so the first event issued afterwards is guaranteed to see the new LUT.
    always @(posedge clk_core) begin
        if (dut.rst_core_n && dut.u_core.lut_st == 2'd2 && dut.u_core.lut_k == 9'd255) begin
            model_build_lut(dut.u_core.beta_q);
            $fdisplay(fd_ev, "B %0d", dut.u_core.beta_q);
        end
    end
    always @(negedge dut.rst_core_n) begin
        model_reset;
        cq_r = cq_w; eq_r = eq_w; sq_r = sq_w;   // in-flight data is discarded by reset
        $fdisplay(fd_ev, "R");
        $fdisplay(fd_sp, "R");
    end
    always @(negedge dut.rst_dvs_n) begin dq_r = dq_w; cq_w = cq_r; end

    // X checks on outputs
    always @(posedge clk_core) if (dut.rst_core_n) begin
        if (^out_valid === 1'bx || (out_valid && ^out_data === 1'bx)) fail("X on AER output");
        if (^cam_ready === 1'bx) fail("X on cam_ready");
    end

    // ---------------------------------------------------------- tasks
    task csr_write(input [7:0] a, input [31:0] d);
        begin
            @(negedge clk_core); csr_addr = a; csr_wdata = d; csr_we = 1'b1;
            @(negedge clk_core); csr_we = 1'b0;
            if (a == 8'h08 || a == 8'h0C || a == 8'h00)
                $fdisplay(fd_ev, "C %0d %0d %0d", sx16(dut.r_thresh), sx16(dut.r_vreset), dut.r_reset_mode);
        end
    endtask
    task csr_read(input [7:0] a, output [31:0] d);
        begin
            @(negedge clk_core); csr_addr = a; csr_re = 1'b1;
            @(negedge clk_core); csr_re = 1'b0; d = csr_rdata;
        end
    endtask
    task expect_csr(input [7:0] a, input [31:0] e, input [8*40-1:0] what);
        reg [31:0] d;
        begin
            csr_read(a, d);
            if (d !== e) begin
                $display("      CSR %0s @0x%02h = %0d (0x%08h), expected %0d", what, a, d, d, e);
                fail("CSR value mismatch");
            end
        end
    endtask
    // drive one camera event at the next negedge, then idle `gap` dvs cycles
    task ev(input [7:0] x, input [7:0] y, input p, input [31:0] ts, input integer gap);
        integer g;
        begin
            @(negedge clk_dvs);
            cam_valid = 1'b1; cam_x = x; cam_y = y; cam_pol = p; cam_ts = ts;
            dq_x[dq_w % QN] = x; dq_y[dq_w % QN] = y; dq_p[dq_w % QN] = p; dq_ts[dq_w % QN] = ts;
            dq_w = dq_w + 1; tb_drv = tb_drv + 1;
            if (gap > 0) begin
                @(negedge clk_dvs); cam_valid = 1'b0;
                for (g = 1; g < gap; g = g + 1) @(negedge clk_dvs);
            end
        end
    endtask
    task ev_end; begin @(negedge clk_dvs); cam_valid = 1'b0; end endtask

    task wait_idle(input integer max_cycles);
        integer c;
        begin
            c = 0;
            while (c < max_cycles && !(dq_r == dq_w && dut.f_rempty && !dut.e_valid &&
                   dut.u_core.pipe_empty && !dut.sp_valid && !out_valid &&
                   !dut.u_core.lut_busy && !dut.u_core.init_busy)) begin
                @(negedge clk_core); c = c + 1;
            end
            if (c >= max_cycles) fail("timeout waiting for pipeline idle");
            repeat (40) @(negedge clk_core);       // let the stats handshake settle
        end
    endtask

    reg [31:0] ctrl_shadow;
    integer vcd_scen = -1;
    task begin_scenario(input [8*40-1:0] name);
        begin
            scen = scen + 1; scen_name[scen] = name; scen_err[scen] = 0;
            $display("[%0t] scenario %0d: %0s", $time, scen, name);
            if (scen == vcd_scen) $dumpon; else if (scen == vcd_scen + 1) $dumpoff;
            csr_write(8'h00, ctrl_shadow | 32'h8);  // clear counters
            tb_drv = 0; tb_acc = 0; tb_drop = 0; tb_oor = 0; tb_proc = 0; tb_spk = 0; tb_exp_spk = 0;
            repeat (40) @(negedge clk_core);
        end
    endtask
    task check_counters;
        begin
            expect_csr(8'h20, tb_acc,  "EV_RX");
            expect_csr(8'h24, tb_drop, "EV_DROP");
            expect_csr(8'h28, tb_proc, "EV_PROC");
            expect_csr(8'h2C, tb_spk,  "SPIKES");
            expect_csr(8'h30, tb_oor,  "EV_OOR");
            if (tb_drv != tb_acc + tb_drop) fail("event conservation: driven != accepted + dropped");
            if (tb_acc != tb_proc + tb_oor) fail("event conservation: accepted != processed + oor");
            if (tb_spk != tb_exp_spk)       fail("spike count != model spike count");
            $display("      driven=%0d accepted=%0d dropped=%0d oor=%0d processed=%0d spikes=%0d",
                     tb_drv, tb_acc, tb_drop, tb_oor, tb_proc, tb_spk);
        end
    endtask

    // ------------------------------------------------------- stimulus
    integer i, j, n_bp, base_ts, gap_cycles, r;
    reg [31:0] d, hwm, latm, latl, haz, bp;
    reg [7:0]  rx, ry;

    initial begin
        if ($value$plusargs("DVS_PERIOD=%f", dvs_period)) ;
        if ($value$plusargs("SEED=%d", seed)) ;
        if ($test$plusargs("vcd")) begin
            $dumpfile("simulation/waves/tb_neuro_top.vcd"); $dumpvars(0, tb_neuro_top);
        end
        if ($value$plusargs("VCD_SCEN=%d", vcd_scen)) begin      // figure generation
            $dumpfile("simulation/waves/neuro_scenario.vcd");
            $dumpvars(1, dut.u_core);  $dumpvars(1, dut.u_fifo);  $dumpvars(1, dut.u_rx);
            $dumpvars(1, dut.u_dec);   $dumpvars(1, dut.u_enc);   $dumpvars(1, dut);
            $dumpoff;
        end
        fd_ev = $fopen("simulation/logs/core_events.log", "w");
        fd_sp = $fopen("simulation/logs/spikes.log", "w");
        fd_fs = $fopen("simulation/logs/final_state.log", "w");
        scen_name[0] = "setup"; scen_err[0] = 0;
        model_reset; model_build_lut(16'hF000);
        $display("tb_neuro_top: clk_core=10.00ns clk_dvs=%0.2fns seed=%0d", dvs_period, seed);

        // ===================== reset, defaults, CSR read/write
        #100 arst_n = 1'b1;
        ctrl_shadow = 32'h1;                     // enable=1, mode=0, use_sensor_ts=0
        scen = 1; scen_name[1] = "reset_defaults_csr"; scen_err[1] = 0;
        $display("[%0t] scenario 1: reset_defaults_csr", $time);
        @(negedge clk_core);
        if (dut.u_core.init_busy !== 1'b1) fail("init sweep not active after reset");
        wait_idle(5000);
        expect_csr(8'h50, 32'h4E455552, "ID");
        expect_csr(8'h00, 32'h1,     "CTRL");
        expect_csr(8'h04, 32'hF000,  "BETA");
        expect_csr(8'h08, 32'd1024,  "THRESHOLD");
        expect_csr(8'h10, 32'd256,   "W_ON");
        expect_csr(8'h14, 32'hFFFFFF80, "W_OFF");
        expect_csr(8'h18, 32'd10,    "TICK_SHIFT");
        expect_csr(8'h44, 32'h0000_0028, "STATUS idle");  // pipe_empty | fifo_empty
        csr_write(8'h10, 32'd300);   expect_csr(8'h10, 32'd300, "W_ON rw");
        csr_write(8'h14, 32'hFFFF_FF9C); expect_csr(8'h14, 32'hFFFF_FF9C, "W_OFF rw");
        csr_write(8'h0C, 32'hFFFF_FFF6); expect_csr(8'h0C, 32'hFFFF_FFF6, "V_RESET rw");
        csr_write(8'h0C, 32'd0);
        csr_write(8'h10, 32'd256); csr_write(8'h14, 32'hFFFF_FF80);
        expect_csr(8'h7C, 32'd0, "unmapped reads 0");

        // ===================== reference workload: 10 k ev/s, local timestamps
        begin_scenario("reference_rate_10k_ev_per_s");
        gap_cycles = $rtoi(100000.0 / dvs_period);   // 100 us between events
        for (i = 0; i < 160; i = i + 1)
            ev(8'd8*(i % 8) + 3, 8'd20, (i % 9) != 0, 32'd0, gap_cycles);
        wait_idle(200000);
        check_counters;
        if (tb_spk == 0) fail("reference workload produced no spikes");
        csr_read(8'h3C, latl); csr_read(8'h40, latm);
        $display("      latency last=%0d max=%0d core cycles (ingress->spike)", latl, latm);
        if (latm < 5 || latm > 40) fail("unloaded pipeline latency outside 5..40 cycles");

        // ===================== maximum event rate (one event per DVS clock)
        ctrl_shadow = 32'h5;                     // use sensor timestamps from here on
        csr_write(8'h00, ctrl_shadow);
        begin_scenario("max_rate_back_to_back");
        base_ts = 100000;
        for (i = 0; i < 400; i = i + 1) begin
            r = $random(seed);
            ev(r[5:0], r[13:8], r[20] | r[21], base_ts + i*3, 0);   // 64 neurons, 75% ON
        end
        ev_end;
        wait_idle(20000);
        check_counters;
        if (dvs_period >= 10.0 && tb_drop != 0) fail("drops at max rate although core is faster than DVS clock");
        csr_read(8'h48, hwm); $display("      FIFO high-water mark = %0d", hwm);

        // ===================== same-neuron RAW hazards
        begin_scenario("same_neuron_hazard_interlock");
        for (i = 0; i < 64; i = i + 1) ev(8'd5, 8'd5, (i % 4) != 3, 200000 + i, 0);
        for (i = 0; i < 64; i = i + 1) ev(8'd5 + (i % 2)*8, 8'd5, 1'b1, 200100 + i, 0);
        ev_end;
        wait_idle(20000);
        check_counters;
        csr_read(8'h4C, haz); $display("      hazard stall cycles = %0d", haz);
        if (haz == 0) fail("RAW interlock never engaged");

        // ===================== burst + backpressure -> FIFO overflow
        begin_scenario("burst_backpressure_overflow");
        csr_write(8'h08, 32'd200);               // low threshold: many spikes
        out_ready = 1'b0;
        for (i = 0; i < 1500; i = i + 1) ev(8'd16 + (i % 4)*8, 8'd40, 1'b1, 300000 + i, 0);
        ev_end;
        repeat (200) @(negedge clk_core);
        csr_read(8'h44, d);
        if (d[0] !== 1'b1) fail("overflow_sticky not set after burst into full FIFO");
        if (ind_overflow !== 1'b1) fail("overflow indicator not set");
        csr_read(8'h38, bp); if (bp == 0) fail("backpressure stall counter is zero");
        out_ready = 1'b1;
        wait_idle(50000);
        check_counters;
        if (tb_drop == 0) fail("burst into a stalled pipeline produced no (counted) drops");
        csr_read(8'h48, hwm); $display("      FIFO high-water mark = %0d (depth 512)", hwm);
        if (hwm != 512) fail("FIFO high-water mark should reach full depth");

        // ===================== random backpressure on the AER output
        begin_scenario("random_backpressure");
        n_bp = 0;
        fork
            begin
                for (i = 0; i < 900; i = i + 1) begin
                    r = $random(seed);
                    ev(r[6:0] & 7'h1F, r[14:8] & 7'h1F, r[20] | r[21], 400000 + i*2, r[25:24] == 0 ? 2 : 0);
                end
                ev_end;
            end
            begin
                for (j = 0; j < 30000; j = j + 1) begin
                    @(negedge clk_core); out_ready = ($random(seed) & 3) != 0;
                    if (!out_ready) n_bp = n_bp + 1;
                end
                out_ready = 1'b1;
            end
        join
        wait_idle(50000);
        check_counters;

        // ===================== out-of-range events
        begin_scenario("out_of_range_events");
        csr_write(8'h08, 32'd1024);
        for (i = 0; i < 300; i = i + 1) begin
            r = $random(seed);
            ev(8'd116 + (r[4:0] % 24), 8'd116 + (r[12:8] % 24), r[16], 500000 + i*5, 1);
        end
        wait_idle(20000);
        check_counters;
        if (tb_oor == 0) fail("no out-of-range events were generated");

        // ===================== leak reconfiguration while traffic is queued
        begin_scenario("leak_reconfig_midstream");
        fork
            begin
                for (i = 0; i < 600; i = i + 1)
                    ev(8'd64 + (i % 3)*8, 8'd64, (i % 5) != 0, 600000 + i*40, 0);
                ev_end;
            end
            begin
                repeat (300) @(negedge clk_core);
                csr_write(8'h04, 32'h0000_C000);   // beta 0.75: LUT rebuild with drain
                repeat (400) @(negedge clk_core);
                csr_write(8'h04, 32'h0000_FF00);   // beta 0.996
            end
        join
        wait_idle(50000);
        check_counters;
        expect_csr(8'h04, 32'h0000_FF00, "BETA");

        // ===================== subtract reset mode
        begin_scenario("subtract_reset_mode");
        ctrl_shadow = 32'h7;                     // enable | subtract | sensor ts
        csr_write(8'h00, ctrl_shadow);
        csr_write(8'h08, 32'd700);
        for (i = 0; i < 400; i = i + 1) begin
            r = $random(seed);
            ev(r[3:0] + 8'd32, r[11:8] + 8'd32, r[16] | r[17] | r[18], 700000 + i*7, r[22]);
        end
        ev_end;
        wait_idle(20000);
        check_counters;

        // ===================== reset in the middle of buffered traffic
        begin_scenario("reset_midstream");
        out_ready = 1'b0;
        for (i = 0; i < 600; i = i + 1) ev(8'd8*(i % 16), 8'd8*(i % 7), 1'b1, 800000 + i, 0);
        ev_end;
        repeat (100) @(negedge clk_core);
        #3.3 arst_n = 1'b0;                      // asynchronous, between edges
        repeat (5) @(negedge clk_core);
        out_ready = 1'b1;
        #7.1 arst_n = 1'b1;
        ctrl_shadow = 32'h1;                     // CSRs back at reset values
        tb_drv = 0; tb_acc = 0; tb_drop = 0; tb_oor = 0; tb_proc = 0; tb_spk = 0; tb_exp_spk = 0;
        @(negedge clk_core); @(negedge clk_core); @(negedge clk_core);
        if (dut.u_core.init_busy !== 1'b1) fail("init sweep not restarted by reset");
        wait_idle(5000);
        expect_csr(8'h28, 0, "EV_PROC after reset");
        expect_csr(8'h20, 0, "EV_RX after reset");
        expect_csr(8'h44, 32'h28, "STATUS after reset");
        if (out_valid !== 1'b0) fail("AER output not empty after reset");
        for (i = 0; i < 100; i = i + 1) ev(8'd8*(i % 4), 8'd0, 1'b1, 32'd0, 3);
        wait_idle(20000);
        check_counters;

        // ===================== clear counters (both clock domains)
        begin_scenario("clear_counters");
        for (i = 0; i < 50; i = i + 1) ev(8'd1, 8'd1, 1'b1, 0, 2);
        wait_idle(20000);
        check_counters;
        csr_write(8'h00, ctrl_shadow | 32'h8);
        repeat (60) @(negedge clk_core);
        expect_csr(8'h20, 0, "EV_RX cleared"); expect_csr(8'h28, 0, "EV_PROC cleared");
        expect_csr(8'h2C, 0, "SPIKES cleared"); expect_csr(8'h40, 0, "LAT_MAX cleared");

        // ===================== interface disable
        begin_scenario("interface_disable");
        csr_write(8'h00, 32'h0);                 // enable=0
        repeat (20) @(negedge clk_core);
        for (i = 0; i < 20; i = i + 1) ev(8'd2, 8'd2, 1'b1, 0, 1);
        repeat (50) @(negedge clk_core);
        if (cam_ready !== 1'b0) fail("cam_ready high while disabled");
        ctrl_shadow = 32'h1; csr_write(8'h00, ctrl_shadow);
        // CTRL.enable reaches the DVS domain through a 2-flop synchronizer:
        // allow >= 3 clk_dvs cycles before relying on it (documented CDC latency).
        repeat (4) @(negedge clk_dvs);
        for (i = 0; i < 20; i = i + 1) ev(8'd2, 8'd2, 1'b1, 0, 1);
        wait_idle(20000);
        check_counters;
        if (tb_drop != 20) fail("events while disabled must be refused and counted (20)");

        // ===================== final state comparison
        scen = scen + 1; scen_name[scen] = "final_state_ram_vs_model"; scen_err[scen] = 0;
        for (k = 0; k < 256; k = k + 1) begin
            $fdisplay(fd_fs, "F %0d %0d %0d", k, sx16(dut.u_core.state_mem[k][15:0]),
                      dut.u_core.state_mem[k][31:16]);
            if (sx16(dut.u_core.state_mem[k][15:0]) != m_v[k] || dut.u_core.state_mem[k][31:16] != (m_t[k] & 16'hFFFF)) begin
                $display("      neuron %0d: rtl v=%0d t=%0d model v=%0d t=%0d", k,
                         sx16(dut.u_core.state_mem[k][15:0]), dut.u_core.state_mem[k][31:16], m_v[k], m_t[k]);
                fail("final neuron state mismatch");
            end
        end
        if (sq_r != sq_w) fail("expected spikes never emitted");

        // ===================== report
        $fclose(fd_ev); $fclose(fd_sp); $fclose(fd_fs);
        $display("---------------------------------------------------------------");
        $display(" tb_neuro_top scenario report (clk_dvs=%0.2f ns)", dvs_period);
        for (k = 1; k <= scen; k = k + 1)
            $display("  [%0s] %0s", scen_err[k] == 0 ? "PASS" : "FAIL", scen_name[k]);
        $display("  total errors=%0d", errors);
        if (errors == 0) $display("TEST tb_neuro_top (clk_dvs=%0.2f): PASS", dvs_period);
        else             $display("TEST tb_neuro_top (clk_dvs=%0.2f): FAIL", dvs_period);
        $finish;
    end

    initial begin #200_000_000; $display("TEST tb_neuro_top: FAIL (global timeout)"); $finish; end
endmodule

`default_nettype wire
