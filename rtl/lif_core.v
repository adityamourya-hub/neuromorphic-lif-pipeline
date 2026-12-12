// -----------------------------------------------------------------------------
// lif_core.v -- Event-driven, time-multiplexed LIF neuron array (synthesizable)
//
// N_NEURONS neurons share ONE pipelined LIF datapath. Neuron state lives in a
// single-port-write / single-port-read RAM: {last_tick[TICK_W], V[V_W]}.
//
// Event-driven ("lazy") leak
//   Between input events a neuron receives no input, so its potential only
//   decays: V(t1) = V(t0) * beta^(t1-t0). Because round-toward-zero leak can
//   never increase |V|, a neuron can only cross threshold when an input event
//   arrives -> evaluating it ONLY on events is exact (not an approximation) and
//   no per-tick sweep over idle neurons is needed (sparse workload => sparse
//   work).  beta^dt comes from a 2**DT_W-entry LUT computed in hardware:
//       LUT[0] = 1.0 ; LUT[k] = (LUT[k-1] * beta) >> FRAC   (truncating)
//   dt = (tick - last_tick) mod 2**TICK_W, saturated to 2**DT_W-1.
//
// Pipeline (one event per cycle when no hazard):
//   ISSUE  read state RAM[nidx]                  (ev_valid & ev_ready)
//   S1     state available; dt; LUT read
//   S2     product V * LUT[dt]                   (DSP48 friendly)
//   S3     leak (round toward zero) + integrate + saturate
//   S4     threshold / spike / reset; write state RAM; spike -> output register
//
// Hazards: an event whose neuron is in flight in S1..S4 is held at ISSUE until
//   that older event has written back (read-after-write interlock, <= 4 cycles).
// Backpressure: if the spike output register is full and not accepted, the
//   whole pipeline freezes (adv=0); RAM/LUT read registers are enable-gated so
//   nothing is lost or duplicated.
// Init: after reset the state RAM is swept to zero (N cycles) and the LUT is
//   computed (2**DT_W cycles); cfg_beta_load recomputes the LUT after draining
//   the pipeline. ev_ready is low while busy (upstream FIFO buffers events).
// Limitation: a neuron idle for >= 2**TICK_W ticks aliases dt (documented).
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
`default_nettype none

module lif_core #(
    parameter integer N_NEURONS = 256,
    parameter integer NIDX_W    = 8,
    parameter integer V_W       = 16,
    parameter integer W_W       = 16,
    parameter integer TICK_W    = 16,
    parameter integer FRAC      = 16,
    parameter integer DT_W      = 8,
    parameter integer STAMP_W   = 32
) (
    input  wire                    clk,
    input  wire                    rst_n,
    // configuration
    input  wire        [FRAC-1:0]  cfg_beta,
    input  wire                    cfg_beta_load,   // pulse: recompute LUT
    input  wire signed [V_W-1:0]   cfg_threshold,
    input  wire signed [V_W-1:0]   cfg_v_reset,
    input  wire                    cfg_reset_mode,
    // event input (valid/ready)
    input  wire                    ev_valid,
    output wire                    ev_ready,
    input  wire [NIDX_W-1:0]       ev_nidx,
    input  wire signed [W_W-1:0]   ev_weight,
    input  wire [TICK_W-1:0]       ev_tick,
    input  wire [STAMP_W-1:0]      ev_stamp,
    // spike output (valid/ready)
    output reg                     sp_valid,
    input  wire                    sp_ready,
    output reg  [NIDX_W-1:0]       sp_nidx,
    output reg  [TICK_W-1:0]       sp_tick,
    output reg  [STAMP_W-1:0]      sp_stamp,
    // status
    output wire                    init_busy,
    output wire                    lut_busy,
    output wire                    pipe_empty,
    output reg                     ev_retired,      // pulse: an event completed S4
    output reg                     sat_pulse,       // pulse: saturation on retired event
    output wire                    hazard_stall,    // cycle lost to RAW interlock
    output wire                    bp_stall         // cycle lost to output backpressure
);
    localparam integer SW      = TICK_W + V_W;      // state word
    localparam integer LUT_N   = 1 << DT_W;
    localparam integer DW      = FRAC + 1;          // Q1.FRAC decay factor
    localparam integer PW      = V_W + FRAC + 1;    // product width
    localparam [NIDX_W:0] INIT_LAST = N_NEURONS - 1;
    localparam [DT_W:0]   LUT_LAST  = LUT_N - 1;
    localparam [TICK_W-1:0] DT_MAX  = LUT_N - 1;      // requires TICK_W >= DT_W

    // ------------------------------------------------------------ storage
    reg [SW-1:0] state_mem [0:N_NEURONS-1];
    reg [DW-1:0] lut_mem   [0:LUT_N-1];
    reg [SW-1:0] ram_q;
    reg [DW-1:0] lut_q;

    // ------------------------------------------------------- stage regs
    reg                  s1_v, s2_v, s3_v, s4_v;
    reg [NIDX_W-1:0]     s1_n, s2_n, s3_n, s4_n;
    reg signed [W_W-1:0] s1_w, s2_w, s3_w;
    reg [TICK_W-1:0]     s1_t, s2_t, s3_t, s4_t;
    reg [STAMP_W-1:0]    s1_s, s2_s, s3_s, s4_s;
    reg signed [V_W-1:0] s2_vold;
    reg signed [PW-1:0]  s3_prod;
    reg signed [V_W-1:0] s4_vint;
    reg                  s4_sat;

    // ------------------------------------------------------- control
    wire adv = ~(sp_valid & ~sp_ready);            // pipeline may advance
    assign pipe_empty = ~(s1_v | s2_v | s3_v | s4_v);

    wire hazard = (s1_v && s1_n == ev_nidx) || (s2_v && s2_n == ev_nidx) ||
                  (s3_v && s3_n == ev_nidx) || (s4_v && s4_n == ev_nidx);

    assign ev_ready     = adv & ~hazard & ~init_busy & ~lut_busy;
    wire   issue        = ev_valid & ev_ready;
    assign hazard_stall = ev_valid & adv & hazard & ~init_busy & ~lut_busy;
    assign bp_stall     = ~adv;

    // ---------------------------------------------------- init sweep FSM
    reg              init_run;
    reg [NIDX_W:0]   init_idx;
    assign init_busy = init_run;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            init_run <= 1'b1;
            init_idx <= {(NIDX_W+1){1'b0}};
        end else if (init_run) begin
            if (init_idx == INIT_LAST) init_run <= 1'b0;
            init_idx <= init_idx + 1'b1;
        end
    end

    // ------------------------------------------------- leak LUT builder
    localparam [1:0] L_IDLE = 2'd0, L_DRAIN = 2'd1, L_RUN = 2'd2;
    reg [1:0]       lut_st;
    reg [DT_W:0]    lut_k;
    reg [FRAC-1:0]  beta_q;
    reg [DW-1:0]    d_prev;
    wire [DW+FRAC-1:0] d_mul  = d_prev * beta_q;
    wire [DW-1:0]      d_next = d_mul[DW+FRAC-1:FRAC];       // truncating >> FRAC
    assign lut_busy = (lut_st != L_IDLE);

    reg lut_pend;      // a (re)load request not yet served -- never lost
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            lut_st <= L_RUN;   lut_k <= {(DT_W+1){1'b0}};  lut_pend <= 1'b0;
            beta_q <= {FRAC{1'b0}};  d_prev <= {1'b1, {FRAC{1'b0}}};
        end else begin
            if (cfg_beta_load) lut_pend <= 1'b1;
            case (lut_st)
                L_IDLE:  if (lut_pend) lut_st <= L_DRAIN;
                L_DRAIN: if (pipe_empty) begin
                             lut_st <= L_RUN;  lut_k <= {(DT_W+1){1'b0}};
                         end
                L_RUN: begin
                    if (lut_k == 0) begin
                        beta_q <= cfg_beta;                     // latch for this build
                        d_prev <= {1'b1, {FRAC{1'b0}}};
                        if (!cfg_beta_load) lut_pend <= 1'b0;   // request served
                    end else begin
                        d_prev <= d_next;
                    end
                    lut_k <= lut_k + 1'b1;
                    if (lut_k == LUT_LAST) lut_st <= L_IDLE;
                end
                default: lut_st <= L_IDLE;
            endcase
        end
    end
    // LUT write port (entry k written in cycle k of L_RUN)
    wire [DW-1:0] lut_wdata = (lut_k == 0) ? {1'b1, {FRAC{1'b0}}} : d_next;
    always @(posedge clk)
        if (lut_st == L_RUN) lut_mem[lut_k[DT_W-1:0]] <= lut_wdata;
    // NOTE: in cycle k (k>=1) d_prev holds LUT[k-1] and beta_q holds the latched
    // beta, so d_next = LUT[k-1]*beta >> FRAC = LUT[k].

    // -------------------------------------------------------- S1: dt / LUT
    wire [TICK_W-1:0] last_tick = ram_q[SW-1:V_W];
    wire signed [V_W-1:0] v_old = ram_q[V_W-1:0];
    wire [TICK_W-1:0] dt_full   = s1_t - last_tick;          // modulo 2**TICK_W
    wire [DT_W-1:0]   dt_sat    = (dt_full > DT_MAX) ? {DT_W{1'b1}} : dt_full[DT_W-1:0];

    // -------------------------------------------------------- S2: multiply
    wire signed [DW:0]   d_s   = {1'b0, lut_q};
    wire signed [PW:0]   prod_full = s2_vold * d_s;

    // -------------------------------------------------------- S3: leak+int
    wire signed [V_W-1:0] s3_vint_c;
    wire                  s3_sat_c;
    lif_leak_integrate #(.V_W(V_W), .IW(W_W), .FRAC(FRAC)) u_li (
        .prod(s3_prod), .in_i(s3_w), .v_int(s3_vint_c), .sat(s3_sat_c));

    // -------------------------------------------------------- S4: fire
    wire signed [V_W-1:0] v_next;
    wire                  fire;
    lif_fire #(.V_W(V_W)) u_fire (
        .v_int(s4_vint), .threshold(cfg_threshold), .v_reset(cfg_v_reset),
        .reset_mode(cfg_reset_mode), .fire_en(1'b1), .v_next(v_next), .spike(fire));

    // ---------------------------------------------- RAM ports (BRAM style)
    wire              st_we    = init_run | (adv & s4_v);
    wire [NIDX_W-1:0] st_waddr = init_run ? init_idx[NIDX_W-1:0] : s4_n;
    wire [SW-1:0]     st_wdata = init_run ? {SW{1'b0}} : {s4_t, v_next};
    always @(posedge clk) begin
        if (st_we) state_mem[st_waddr] <= st_wdata;
        if (adv)   ram_q <= state_mem[ev_nidx];       // read is enable-gated
        if (adv)   lut_q <= lut_mem[dt_sat];
    end

    // ------------------------------------------------------ pipeline regs
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            s1_v <= 1'b0; s2_v <= 1'b0; s3_v <= 1'b0; s4_v <= 1'b0;
            s1_n <= 0; s2_n <= 0; s3_n <= 0; s4_n <= 0;
            s1_w <= 0; s2_w <= 0; s3_w <= 0;
            s1_t <= 0; s2_t <= 0; s3_t <= 0; s4_t <= 0;
            s1_s <= 0; s2_s <= 0; s3_s <= 0; s4_s <= 0;
            s2_vold <= 0; s3_prod <= 0; s4_vint <= 0; s4_sat <= 1'b0;
            sp_valid <= 1'b0; sp_nidx <= 0; sp_tick <= 0; sp_stamp <= 0;
            ev_retired <= 1'b0; sat_pulse <= 1'b0;
        end else begin
            ev_retired <= adv & s4_v;
            sat_pulse  <= adv & s4_v & s4_sat;
            if (adv) begin
                // ISSUE -> S1
                s1_v <= issue;
                s1_n <= ev_nidx;  s1_w <= ev_weight;  s1_t <= ev_tick;  s1_s <= ev_stamp;
                // S1 -> S2
                s2_v <= s1_v;
                s2_n <= s1_n;  s2_w <= s1_w;  s2_t <= s1_t;  s2_s <= s1_s;
                s2_vold <= v_old;
                // S2 -> S3
                s3_v <= s2_v;
                s3_n <= s2_n;  s3_w <= s2_w;  s3_t <= s2_t;  s3_s <= s2_s;
                s3_prod <= prod_full[PW-1:0];
                // S3 -> S4
                s4_v <= s3_v;
                s4_n <= s3_n;  s4_t <= s3_t;  s4_s <= s3_s;
                s4_vint <= s3_vint_c;  s4_sat <= s3_sat_c;
                // S4 -> spike output register
                sp_valid <= s4_v & fire;
                sp_nidx  <= s4_n;  sp_tick <= s4_t;  sp_stamp <= s4_s;
            end
        end
    end
endmodule

`default_nettype wire
