// -----------------------------------------------------------------------------
// neuro_top.v -- Neuromorphic event-driven inference pipeline (synthesizable)
//
//   clk_dvs domain                 |  clk_core domain
//   cam bus -> dvs_event_rx -> [async_fifo] -> event_decoder -> lif_core
//                |  (stats)        |           -> spike_encoder -> AER out
//                +-- cdc_handshake -+-> neuro CSR (config/status)
//   CSR cfg  --cdc_sync2/cdc_pulse-->  dvs domain
//
// CSR map (byte addresses, 32-bit, core domain, 1-cycle read latency):
//   0x00 CTRL       [0] enable  [1] reset_mode(0=to v_reset,1=subtract)
//                   [2] use_sensor_ts  [3] clear_counters (W1, self-clear)
//                   [4] beta_load (W1, self-clear; also implied by BETA write)
//   0x04 BETA       [15:0] leak coefficient, unsigned Q0.16
//   0x08 THRESHOLD  [15:0] signed      0x0C V_RESET [15:0] signed
//   0x10 W_ON       [15:0] signed      0x14 W_OFF   [15:0] signed
//   0x18 TICK_SHIFT [3:0]  leak tick = timestamp_us >> TICK_SHIFT
//   0x20 EV_RX      events accepted into the FIFO          (dvs domain, via CDC)
//   0x24 EV_DROP    events dropped (FIFO full / disabled)  (dvs domain, via CDC)
//   0x28 EV_PROC    events retired by the LIF core
//   0x2C SPIKES     spikes emitted
//   0x30 EV_OOR     out-of-range events discarded
//   0x34 SAT        membrane saturation events
//   0x38 BP_STALL   cycles stalled by output backpressure
//   0x3C LAT_LAST   last ingress->spike latency (core cycles)
//   0x40 LAT_MAX    max  ingress->spike latency (core cycles)
//   0x44 STATUS     [0] overflow_sticky [1] init_busy [2] lut_busy
//                   [3] fifo_empty [4] out_valid [5] pipe_empty
//   0x48 FIFO_HWM   FIFO high-water mark (write side)
//   0x4C HAZ_STALL  cycles lost to same-neuron RAW interlock
//   0x50 ID         0x4E455552 ("NEUR")
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
`default_nettype none

module neuro_top #(
    parameter integer X_W        = 8,
    parameter integer Y_W        = 8,
    parameter integer TS_W       = 32,
    parameter integer FIFO_AW    = 9,         // 512-event CDC/burst buffer
    parameter integer SENSOR_W   = 128,
    parameter integer SENSOR_H   = 128,
    parameter integer POOL_SHIFT = 3,
    parameter integer V_W        = 16,
    parameter integer W_W        = 16,
    parameter integer TICK_W     = 16,
    parameter integer FRAC       = 16,
    parameter integer DT_W       = 8,
    parameter integer US_DIV     = 50,        // clk_dvs cycles per us
    parameter integer OUT_AW     = 4,
    // reset values of the configuration registers
    parameter [15:0]  RST_BETA        = 16'hF000,   // 0.9375 per tick
    parameter [15:0]  RST_THRESHOLD   = 16'd1024,
    parameter [15:0]  RST_V_RESET     = 16'd0,
    parameter [15:0]  RST_W_ON        = 16'd256,
    parameter [15:0]  RST_W_OFF       = 16'hFF80,   // -128
    parameter [3:0]   RST_TICK_SHIFT  = 4'd10,      // ~1.024 ms tick
    parameter         RST_ENABLE      = 1'b1,
    parameter         RST_RESET_MODE  = 1'b0,
    parameter         RST_USE_SENS_TS = 1'b0
) (
    input  wire              clk_dvs,
    input  wire              clk_core,
    input  wire              arst_n,
    // DVS event bus (clk_dvs)
    input  wire              cam_valid,
    input  wire [X_W-1:0]    cam_x,
    input  wire [Y_W-1:0]    cam_y,
    input  wire              cam_pol,
    input  wire [TS_W-1:0]   cam_ts,
    output wire              cam_ready,
    // CSR bus (clk_core)
    input  wire [7:0]        csr_addr,
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire [31:0]       csr_wdata,    // [31:16] reserved
    /* verilator lint_on UNUSEDSIGNAL */
    input  wire              csr_we,
    input  wire              csr_re,
    output reg  [31:0]       csr_rdata,
    // AER spike output (clk_core)
    output wire              out_valid,
    input  wire              out_ready,
    output wire [31:0]       out_data,
    // board-level indicators (clk_core)
    output wire              ind_spike,
    output wire              ind_overflow,
    output wire              ind_busy
);
    localparam integer GRID_X    = (SENSOR_W + (1 << POOL_SHIFT) - 1) >> POOL_SHIFT;
    localparam integer GRID_Y    = (SENSOR_H + (1 << POOL_SHIFT) - 1) >> POOL_SHIFT;
    localparam integer N_NEURONS = GRID_X * GRID_Y;
    localparam integer NIDX_W    = (N_NEURONS > 1) ? $clog2(N_NEURONS) : 1;
    localparam integer EV_W      = TS_W + 1 + Y_W + X_W;
    localparam integer STAMP_W   = 32;
    localparam integer STAT_W    = 32 + 32 + (FIFO_AW + 1) + 1;

    // ================================================================ resets
    wire rst_core_n, rst_dvs_n;
    rst_sync u_rst_core (.clk(clk_core), .arst_n(arst_n), .rst_n(rst_core_n));
    rst_sync u_rst_dvs  (.clk(clk_dvs),  .arst_n(arst_n), .rst_n(rst_dvs_n));

    // ============================================================ CSR (core)
    reg                    r_enable, r_reset_mode, r_use_sts;
    reg  [15:0]            r_beta, r_thresh, r_vreset, r_won, r_woff;
    reg  [3:0]             r_tick_shift;
    reg                    p_clear, p_beta_load;     // self-clearing pulses
    reg  [STAMP_W-1:0]     now;
    reg  [31:0]            c_proc, c_spk, c_oor, c_sat, c_bp, c_haz;

    // ======================================================= CDC: core -> dvs
    wire [1:0] dvs_cfg;
    cdc_sync2 #(.STAGES(2), .WIDTH(2)) u_cfg_sync (
        .clk(clk_dvs), .rst_n(rst_dvs_n), .d({r_use_sts, r_enable}), .q(dvs_cfg));
    wire dvs_clear;
    cdc_pulse u_clr_pulse (
        .src_clk(clk_core), .src_rst_n(rst_core_n), .src_pulse(p_clear),
        .dst_clk(clk_dvs),  .dst_rst_n(rst_dvs_n),  .dst_pulse(dvs_clear));

    // ===================================================== DVS input (dvs)
    wire              f_winc, f_wfull;
    wire [EV_W-1:0]   f_wdata;
    wire [FIFO_AW:0]  f_wlevel;
    wire [31:0]       d_acc, d_drop;
    wire [FIFO_AW:0]  d_hwm;
    wire              d_ovf;

    dvs_event_rx #(.X_W(X_W), .Y_W(Y_W), .TS_W(TS_W), .US_DIV(US_DIV), .AW(FIFO_AW)) u_rx (
        .clk(clk_dvs), .rst_n(rst_dvs_n),
        .cam_valid(cam_valid), .cam_x(cam_x), .cam_y(cam_y), .cam_pol(cam_pol),
        .cam_ts(cam_ts), .cam_ready(cam_ready),
        .cfg_enable(dvs_cfg[0]), .cfg_use_sensor_ts(dvs_cfg[1]), .clear_counters(dvs_clear),
        .fifo_winc(f_winc), .fifo_wdata(f_wdata), .fifo_wfull(f_wfull), .fifo_wlevel(f_wlevel),
        .cnt_accepted(d_acc), .cnt_dropped(d_drop), .fifo_hwm(d_hwm),
        .overflow_sticky(d_ovf), .local_us());

    // ================================================= async FIFO (CDC)
    wire              f_rempty, f_rinc;
    wire [EV_W-1:0]   f_rdata;
    async_fifo #(.DW(EV_W), .AW(FIFO_AW)) u_fifo (
        .wclk(clk_dvs),  .wrst_n(rst_dvs_n),  .winc(f_winc), .wdata(f_wdata),
        .wfull(f_wfull), .woverflow(), .wlevel(f_wlevel),
        .rclk(clk_core), .rrst_n(rst_core_n), .rinc(f_rinc), .rdata(f_rdata),
        .rempty(f_rempty), .rlevel());

    // ================================================== stats CDC: dvs -> core
    wire [STAT_W-1:0] stat_core;
    wire              stat_busy;
    cdc_handshake #(.WIDTH(STAT_W)) u_stat_cdc (
        .src_clk(clk_dvs), .src_rst_n(rst_dvs_n), .src_send(~stat_busy),
        .src_data({d_ovf, d_hwm, d_drop, d_acc}), .src_busy(stat_busy),
        .dst_clk(clk_core), .dst_rst_n(rst_core_n), .dst_data(stat_core), .dst_valid());
    wire [31:0]      s_acc  = stat_core[31:0];
    wire [31:0]      s_drop = stat_core[63:32];
    wire [FIFO_AW:0] s_hwm  = stat_core[64 +: FIFO_AW+1];
    wire             s_ovf  = stat_core[STAT_W-1];

    // ===================================================== decoder (core)
    wire              e_valid, e_ready;
    wire [NIDX_W-1:0] e_nidx;
    wire signed [W_W-1:0] e_w;
    wire [TICK_W-1:0] e_tick;
    wire [STAMP_W-1:0] e_stamp;
    wire              oor_pulse;
    wire              f_rinc_ready;
    event_decoder #(.X_W(X_W), .Y_W(Y_W), .TS_W(TS_W), .W_W(W_W), .TICK_W(TICK_W),
                    .STAMP_W(STAMP_W), .SENSOR_W(SENSOR_W), .SENSOR_H(SENSOR_H),
                    .POOL_SHIFT(POOL_SHIFT), .NIDX_W(NIDX_W)) u_dec (
        .clk(clk_core), .rst_n(rst_core_n),
        .in_valid(~f_rempty), .in_ready(f_rinc_ready), .in_data(f_rdata),
        .cfg_enable(r_enable), .cfg_tick_shift(r_tick_shift),
        .cfg_w_on(r_won), .cfg_w_off(r_woff), .now(now),
        .out_valid(e_valid), .out_ready(e_ready), .out_nidx(e_nidx), .out_weight(e_w),
        .out_tick(e_tick), .out_stamp(e_stamp), .oor_pulse(oor_pulse));
    assign f_rinc = f_rinc_ready & ~f_rempty;

    // ===================================================== LIF core (core)
    wire              sp_valid, sp_ready;
    wire [NIDX_W-1:0] sp_nidx;
    wire [TICK_W-1:0] sp_tick;
    wire [STAMP_W-1:0] sp_stamp;
    wire init_busy, lut_busy, pipe_empty, ev_retired, sat_pulse, haz_stall, bp_stall;
    lif_core #(.N_NEURONS(N_NEURONS), .NIDX_W(NIDX_W), .V_W(V_W), .W_W(W_W),
               .TICK_W(TICK_W), .FRAC(FRAC), .DT_W(DT_W), .STAMP_W(STAMP_W)) u_core (
        .clk(clk_core), .rst_n(rst_core_n),
        .cfg_beta(r_beta), .cfg_beta_load(p_beta_load), .cfg_threshold(r_thresh),
        .cfg_v_reset(r_vreset), .cfg_reset_mode(r_reset_mode),
        .ev_valid(e_valid), .ev_ready(e_ready), .ev_nidx(e_nidx), .ev_weight(e_w),
        .ev_tick(e_tick), .ev_stamp(e_stamp),
        .sp_valid(sp_valid), .sp_ready(sp_ready), .sp_nidx(sp_nidx), .sp_tick(sp_tick),
        .sp_stamp(sp_stamp),
        .init_busy(init_busy), .lut_busy(lut_busy), .pipe_empty(pipe_empty),
        .ev_retired(ev_retired), .sat_pulse(sat_pulse),
        .hazard_stall(haz_stall), .bp_stall(bp_stall));

    // ================================================= encoder (core)
    wire        spike_pulse;
    wire [31:0] lat_last, lat_max;
    spike_encoder #(.NIDX_W(NIDX_W), .TICK_W(TICK_W), .STAMP_W(STAMP_W), .OUT_AW(OUT_AW)) u_enc (
        .clk(clk_core), .rst_n(rst_core_n), .clear_stats(p_clear), .now(now),
        .sp_valid(sp_valid), .sp_ready(sp_ready), .sp_nidx(sp_nidx), .sp_tick(sp_tick),
        .sp_stamp(sp_stamp),
        .out_valid(out_valid), .out_ready(out_ready), .out_data(out_data),
        .spike_pulse(spike_pulse), .lat_last(lat_last), .lat_max(lat_max), .out_level());

    // ================================================ CSR registers & counters
    always @(posedge clk_core or negedge rst_core_n) begin
        if (!rst_core_n) begin
            r_enable <= RST_ENABLE;  r_reset_mode <= RST_RESET_MODE;  r_use_sts <= RST_USE_SENS_TS;
            r_beta <= RST_BETA;  r_thresh <= RST_THRESHOLD;  r_vreset <= RST_V_RESET;
            r_won <= RST_W_ON;   r_woff <= RST_W_OFF;        r_tick_shift <= RST_TICK_SHIFT;
            p_clear <= 1'b0;  p_beta_load <= 1'b0;
        end else begin
            p_clear <= 1'b0;  p_beta_load <= 1'b0;
            if (csr_we) begin
                case (csr_addr)
                    8'h00: begin
                        r_enable     <= csr_wdata[0];
                        r_reset_mode <= csr_wdata[1];
                        r_use_sts    <= csr_wdata[2];
                        p_clear      <= csr_wdata[3];
                        p_beta_load  <= csr_wdata[4];
                    end
                    8'h04: begin r_beta <= csr_wdata[15:0]; p_beta_load <= 1'b1; end
                    8'h08: r_thresh     <= csr_wdata[15:0];
                    8'h0C: r_vreset     <= csr_wdata[15:0];
                    8'h10: r_won        <= csr_wdata[15:0];
                    8'h14: r_woff       <= csr_wdata[15:0];
                    8'h18: r_tick_shift <= csr_wdata[3:0];
                    default: ;
                endcase
            end
        end
    end

    always @(posedge clk_core or negedge rst_core_n) begin
        if (!rst_core_n) begin
            now <= 0;
            c_proc <= 0; c_spk <= 0; c_oor <= 0; c_sat <= 0; c_bp <= 0; c_haz <= 0;
        end else begin
            now <= now + 1'b1;
            if (p_clear) begin
                c_proc <= 0; c_spk <= 0; c_oor <= 0; c_sat <= 0; c_bp <= 0; c_haz <= 0;
            end else begin
                if (ev_retired)  c_proc <= c_proc + 1'b1;
                if (spike_pulse) c_spk  <= c_spk  + 1'b1;
                if (oor_pulse)   c_oor  <= c_oor  + 1'b1;
                if (sat_pulse)   c_sat  <= c_sat  + 1'b1;
                if (bp_stall)    c_bp   <= c_bp   + 1'b1;
                if (haz_stall)   c_haz  <= c_haz  + 1'b1;
            end
        end
    end

    always @(posedge clk_core or negedge rst_core_n) begin
        if (!rst_core_n) begin
            csr_rdata <= 32'd0;
        end else if (csr_re) begin
            case (csr_addr)
                8'h00: csr_rdata <= {27'd0, 2'b00, r_use_sts, r_reset_mode, r_enable};
                8'h04: csr_rdata <= {16'd0, r_beta};
                8'h08: csr_rdata <= {{16{r_thresh[15]}}, r_thresh};
                8'h0C: csr_rdata <= {{16{r_vreset[15]}}, r_vreset};
                8'h10: csr_rdata <= {{16{r_won[15]}},    r_won};
                8'h14: csr_rdata <= {{16{r_woff[15]}},   r_woff};
                8'h18: csr_rdata <= {28'd0, r_tick_shift};
                8'h20: csr_rdata <= s_acc;
                8'h24: csr_rdata <= s_drop;
                8'h28: csr_rdata <= c_proc;
                8'h2C: csr_rdata <= c_spk;
                8'h30: csr_rdata <= c_oor;
                8'h34: csr_rdata <= c_sat;
                8'h38: csr_rdata <= c_bp;
                8'h3C: csr_rdata <= lat_last;
                8'h40: csr_rdata <= lat_max;
                8'h44: csr_rdata <= {26'd0, pipe_empty, out_valid, f_rempty, lut_busy, init_busy, s_ovf};
                8'h48: csr_rdata <= {{(31-FIFO_AW){1'b0}}, s_hwm};
                8'h4C: csr_rdata <= c_haz;
                8'h50: csr_rdata <= 32'h4E45_5552;
                default: csr_rdata <= 32'd0;
            endcase
        end
    end

    assign ind_spike    = spike_pulse;
    assign ind_overflow = s_ovf;
    assign ind_busy     = init_busy | lut_busy;
endmodule

`default_nettype wire
