// -----------------------------------------------------------------------------
// arty_neuro_top.v -- Digilent Arty A7-35T top level for the neuromorphic pipeline
//
//   CLK100MHZ -> clkgen_arty -> clk_core (100 MHz), clk_dvs (50 MHz)
//   dvs_event_gen (synthetic source, clk_dvs) -> neuro_top -> AER stream
//
// Controls:  sw[1:0] event rate (0:1k 1:10k 2:100k 3:burst)   sw[2] generator enable
//            sw[3]   force output backpressure (demonstrates FIFO overflow counting)
//            btn[0]  clear counters (CSR write CTRL.clear)     ck_rst (C2) global reset
// Indicators: led[0] spike activity (stretched)   led[1] overflow sticky
//             led[2] init/LUT busy                led[3] heartbeat (core clock alive)
//             led0_g event activity               led1_r = MMCM not locked
// Debug:     signals tagged (* mark_debug *) are picked up by vivado/insert_ila.tcl.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
`default_nettype none

module arty_neuro_top (
    input  wire       CLK100MHZ,
    input  wire       ck_rst,          // active-low reset button
    input  wire [3:0] sw,
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire [3:0] btn,             // btn[3:1] reserved
    /* verilator lint_on UNUSEDSIGNAL */
    output wire [3:0] led,
    output wire       led0_g,
    output wire       led1_r
);
    wire clk_core, clk_dvs, locked;
    clkgen_arty u_clk (.clk100_in(CLK100MHZ), .rst_n_in(ck_rst),
                       .clk_core(clk_core), .clk_dvs(clk_dvs), .locked(locked));
    wire arst_n = ck_rst & locked;

    // ---------------------------------------------------- synthetic DVS source
    wire rst_dvs_n;
    rst_sync u_rs_dvs (.clk(clk_dvs), .arst_n(arst_n), .rst_n(rst_dvs_n));
    wire [2:0] sw_dvs;
    cdc_sync2 #(.WIDTH(3)) u_sw_sync (.clk(clk_dvs), .rst_n(rst_dvs_n), .d(sw[2:0]), .q(sw_dvs));

    (* mark_debug = "true" *) wire       gen_valid;
    (* mark_debug = "true" *) wire [7:0] gen_x, gen_y;
    (* mark_debug = "true" *) wire       gen_pol;
    dvs_event_gen #(.CLK_HZ(50_000_000), .BURST_LEN(1024)) u_gen (
        .clk(clk_dvs), .rst_n(rst_dvs_n), .enable(sw_dvs[2]), .rate_sel(sw_dvs[1:0]),
        .ev_valid(gen_valid), .ev_x(gen_x), .ev_y(gen_y), .ev_pol(gen_pol));

    // ------------------------------------------------------ core-side control
    wire rst_core_n;
    rst_sync u_rs_core (.clk(clk_core), .arst_n(arst_n), .rst_n(rst_core_n));
    wire sw3_core, btn0_core;
    cdc_sync2 #(.WIDTH(2)) u_ctl_core (.clk(clk_core), .rst_n(rst_core_n),
                                       .d({sw[3], btn[0]}), .q({sw3_core, btn0_core}));
    reg btn0_q;
    always @(posedge clk_core or negedge rst_core_n)
        if (!rst_core_n) btn0_q <= 1'b0; else btn0_q <= btn0_core;
    wire clr_req = btn0_core & ~btn0_q;                   // rising edge

    // CSR: write CTRL.clear on button press; poll counters (visible on ILA)
    reg  [7:0]  csr_addr;
    reg         csr_we, csr_re;
    reg  [31:0] csr_wdata;
    /* verilator lint_off UNUSEDSIGNAL */   // ILA-only probe (mark_debug keeps it)
    (* mark_debug = "true", keep = "true" *) wire [31:0] csr_rdata;
    /* verilator lint_on UNUSEDSIGNAL */
    reg  [3:0]  poll_idx;
    always @(posedge clk_core or negedge rst_core_n) begin
        if (!rst_core_n) begin
            csr_addr <= 8'h00; csr_we <= 1'b0; csr_re <= 1'b0; csr_wdata <= 0; poll_idx <= 0;
        end else begin
            csr_we <= 1'b0; csr_re <= 1'b0;
            if (clr_req) begin
                csr_addr <= 8'h00; csr_wdata <= 32'h0000_0009; csr_we <= 1'b1; // enable|clear
            end else begin
                poll_idx <= poll_idx + 1'b1;
                csr_addr <= 8'h20 + {2'b00, poll_idx, 2'b00};   // 0x20..0x5C round-robin
                csr_re   <= 1'b1;
            end
        end
    end

    /* verilator lint_off UNUSEDSIGNAL */   // AER stream observed on the ILA only
    (* mark_debug = "true", keep = "true" *) wire        out_valid;
    (* mark_debug = "true", keep = "true" *) wire [31:0] out_data;
    /* verilator lint_on UNUSEDSIGNAL */
    wire out_ready = ~sw3_core;
    wire ind_spike, ind_overflow, ind_busy;

    neuro_top #(.US_DIV(50)) u_neuro (
        .clk_dvs(clk_dvs), .clk_core(clk_core), .arst_n(arst_n),
        .cam_valid(gen_valid), .cam_x(gen_x), .cam_y(gen_y), .cam_pol(gen_pol),
        .cam_ts(32'd0), .cam_ready(),
        .csr_addr(csr_addr), .csr_wdata(csr_wdata), .csr_we(csr_we), .csr_re(csr_re),
        .csr_rdata(csr_rdata),
        .out_valid(out_valid), .out_ready(out_ready), .out_data(out_data),
        .ind_spike(ind_spike), .ind_overflow(ind_overflow), .ind_busy(ind_busy));

    // ---------------------------------------------------------- indicators
    reg [22:0] spk_stretch, ev_stretch;
    reg [26:0] hb;
    wire gen_valid_core;   // activity indicator only (pulse-stretched in dvs domain)
    reg  [19:0] gen_stretch_dvs;
    always @(posedge clk_dvs or negedge rst_dvs_n)
        if (!rst_dvs_n) gen_stretch_dvs <= 0;
        else if (gen_valid) gen_stretch_dvs <= {20{1'b1}};
        else if (gen_stretch_dvs != 0) gen_stretch_dvs <= gen_stretch_dvs - 1'b1;
    cdc_sync2 u_act_sync (.clk(clk_core), .rst_n(rst_core_n),
                          .d(gen_stretch_dvs != 0), .q(gen_valid_core));

    always @(posedge clk_core or negedge rst_core_n) begin
        if (!rst_core_n) begin
            spk_stretch <= 0; ev_stretch <= 0; hb <= 0;
        end else begin
            hb <= hb + 1'b1;
            if (ind_spike) spk_stretch <= {23{1'b1}};
            else if (spk_stretch != 0) spk_stretch <= spk_stretch - 1'b1;
            if (gen_valid_core) ev_stretch <= {23{1'b1}};
            else if (ev_stretch != 0) ev_stretch <= ev_stretch - 1'b1;
        end
    end

    assign led[0] = (spk_stretch != 0);
    assign led[1] = ind_overflow;
    assign led[2] = ind_busy;
    assign led[3] = hb[26];
    assign led0_g = (ev_stretch != 0);
    assign led1_r = ~locked;
endmodule

`default_nettype wire
