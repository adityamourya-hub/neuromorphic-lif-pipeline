// -----------------------------------------------------------------------------
// lif_neuron.v -- Single configurable discrete-time LIF neuron (synthesizable)
//
// Behaviour per clock (all synchronous, rst_n asynchronous active-low):
//   rst_n = 0          : V <= 0, acc <= 0, spike <= 0
//   clear = 1          : V <= 0, acc <= 0, spike <= 0     (synchronous clear)
//   en    = 0          : state held, spike <= 0, inputs ignored
//   en    = 1, step = 0: acc <= sat(acc + (in_valid ? in_weight : 0))
//   en    = 1, step = 1: (input of this cycle is included)
//                        I      = sat(acc + (in_valid ? in_weight : 0))
//                        S, sat = leak_integrate(V * beta, I)
//                        V, spk = fire(S)
//                        acc <= 0
//   "step" is the time-step strobe (e.g. 1 kHz tick); input events arriving
//   between strobes are accumulated (event accumulation), then leak, integrate,
//   threshold and reset are applied once per time step.
//
// Fixed-point details: see lif_datapath.v header.  acc is ACC_W-bit signed,
// saturating (acc_sat pulses when it clips).
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
`default_nettype none

module lif_neuron #(
    parameter integer V_W   = 16,    // membrane potential width (signed)
    parameter integer W_W   = 16,    // input event weight width (signed)
    parameter integer ACC_W = 20,    // input accumulator width (signed, >= W_W)
    parameter integer FRAC  = 16     // fractional bits of leak coefficient
) (
    input  wire                    clk,
    input  wire                    rst_n,
    input  wire                    en,
    input  wire                    step,
    input  wire                    clear,
    input  wire                    in_valid,
    input  wire signed [W_W-1:0]   in_weight,
    input  wire        [FRAC-1:0]  cfg_beta,        // leak coefficient, Q0.FRAC
    input  wire signed [V_W-1:0]   cfg_threshold,
    input  wire signed [V_W-1:0]   cfg_v_reset,
    input  wire                    cfg_reset_mode,  // 0 reset-to-value, 1 subtract
    output reg                     spike,
    output reg  signed [V_W-1:0]   v_mem,
    output reg                     sat_pulse,       // membrane saturation at this step
    output reg                     acc_sat_pulse    // accumulator saturation
);
    reg signed [ACC_W-1:0] acc;

    // ---- saturating accumulate of this cycle's input
    wire signed [ACC_W:0] acc_sum = {acc[ACC_W-1], acc} +
                                    (in_valid ? {{(ACC_W+1-W_W){in_weight[W_W-1]}}, in_weight}
                                              : {(ACC_W+1){1'b0}});
    wire acc_ovf = (acc_sum[ACC_W] != acc_sum[ACC_W-1]);
    wire signed [ACC_W-1:0] acc_in = !acc_ovf ? acc_sum[ACC_W-1:0] :
                                     acc_sum[ACC_W] ? {1'b1, {(ACC_W-1){1'b0}}}   // negative clip
                                                    : {1'b0, {(ACC_W-1){1'b1}}};  // positive clip

    // ---- leak: V * beta  (beta zero-extended to Q1.FRAC)
    wire signed [FRAC+1:0]     d_s  = {2'b00, cfg_beta};
    wire signed [V_W+FRAC+1:0] prod_full = v_mem * d_s;
    wire signed [V_W+FRAC:0]   prod = prod_full[V_W+FRAC:0];

    wire signed [V_W-1:0] v_int;
    wire                  sat;
    lif_leak_integrate #(.V_W(V_W), .IW(ACC_W), .FRAC(FRAC)) u_li (
        .prod(prod), .in_i(acc_in), .v_int(v_int), .sat(sat));

    wire signed [V_W-1:0] v_next;
    wire                  fire;
    lif_fire #(.V_W(V_W)) u_fire (
        .v_int(v_int), .threshold(cfg_threshold), .v_reset(cfg_v_reset),
        .reset_mode(cfg_reset_mode), .fire_en(1'b1), .v_next(v_next), .spike(fire));

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            v_mem <= {V_W{1'b0}};  acc <= {ACC_W{1'b0}};
            spike <= 1'b0;  sat_pulse <= 1'b0;  acc_sat_pulse <= 1'b0;
        end else if (clear) begin
            v_mem <= {V_W{1'b0}};  acc <= {ACC_W{1'b0}};
            spike <= 1'b0;  sat_pulse <= 1'b0;  acc_sat_pulse <= 1'b0;
        end else if (en) begin
            acc_sat_pulse <= acc_ovf;
            if (step) begin
                v_mem     <= v_next;
                spike     <= fire;
                sat_pulse <= sat;
                acc       <= {ACC_W{1'b0}};
            end else begin
                acc       <= acc_in;
                spike     <= 1'b0;
                sat_pulse <= 1'b0;
            end
        end else begin
            spike <= 1'b0;  sat_pulse <= 1'b0;  acc_sat_pulse <= 1'b0;
        end
    end
endmodule

`default_nettype wire
