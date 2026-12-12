// -----------------------------------------------------------------------------
// lif_datapath.v -- Fixed-point Leaky Integrate-and-Fire arithmetic
//
// NUMERIC CONTRACT (mirrored bit-exactly by python_reference/lif_model.py)
//   V (membrane)  : signed two's complement, V_W bits, integer "potential units".
//   D (decay)     : unsigned Q1.FRAC (FRAC+1 bits), 0 <= D <= 1.0 (= 1<<FRAC).
//                   Single-step neuron: D = beta (Q0.FRAC). Event-driven core:
//                   D = beta^dt from leak LUT.
//   prod          : V * D, signed, V_W+FRAC+1 bits (exact, no overflow possible).
//   Leak          : V_leak = prod / 2^FRAC rounded TOWARD ZERO
//                   (prod >= 0: prod >>> FRAC ; prod < 0: (prod + 2^FRAC - 1) >>> FRAC).
//                   Round-toward-zero guarantees |V_leak| <= |V|: the leak can
//                   never push the potential away from rest or across threshold,
//                   and both polarities decay symmetrically.
//   Integrate     : S = V_leak + I (I signed, IW bits), computed at full width
//                   and SATURATED to [-2^(V_W-1), 2^(V_W-1)-1]; sat=1 flags it.
//   Fire          : spike = fire_en && (S >= threshold)  (signed compare).
//   Reset         : reset_mode=0 -> V_next = v_reset         ("reset to value")
//                   reset_mode=1 -> V_next = sat(S - threshold) ("subtract")
//                   no spike     -> V_next = S
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
`default_nettype none

module lif_leak_integrate #(
    parameter integer V_W  = 16,
    parameter integer IW   = 16,     // input (weight / accumulated current) width
    parameter integer FRAC = 16
) (
    input  wire signed [V_W+FRAC:0] prod,    // V * D
    input  wire signed [IW-1:0]     in_i,    // synaptic input to integrate
    output wire signed [V_W-1:0]    v_int,   // leaked + integrated, saturated
    output wire                     sat      // saturation occurred
);
    localparam integer PW = V_W + FRAC + 1;
    localparam integer SW = ((V_W > IW) ? V_W : IW) + 2;

    // ---- leak with round-toward-zero
    wire signed [PW-1:0] bias    = prod[PW-1] ? {{(PW-FRAC){1'b0}}, {FRAC{1'b1}}} : {PW{1'b0}};
    wire signed [PW-1:0] rounded = (prod + bias) >>> FRAC;
    wire signed [V_W-1:0] v_leak = rounded[V_W-1:0];       // |v_leak| <= |V| : fits

    // ---- integrate at full width, then saturate
    wire signed [SW-1:0] v_ext = {{(SW-V_W){v_leak[V_W-1]}}, v_leak};
    wire signed [SW-1:0] i_ext = {{(SW-IW){in_i[IW-1]}}, in_i};
    wire signed [SW-1:0] sum   = v_ext + i_ext;
    wire signed [SW-1:0] vmax  = {{(SW-V_W+1){1'b0}}, {(V_W-1){1'b1}}};
    wire signed [SW-1:0] vmin  = {{(SW-V_W+1){1'b1}}, {(V_W-1){1'b0}}};
    wire over  = (sum > vmax);
    wire under = (sum < vmin);
    assign v_int = over  ? vmax[V_W-1:0] :
                   under ? vmin[V_W-1:0] : sum[V_W-1:0];
    assign sat   = over | under;
endmodule

module lif_fire #(
    parameter integer V_W = 16
) (
    input  wire signed [V_W-1:0] v_int,
    input  wire signed [V_W-1:0] threshold,
    input  wire signed [V_W-1:0] v_reset,
    input  wire                  reset_mode,   // 0: reset-to-value, 1: subtract
    input  wire                  fire_en,
    output wire signed [V_W-1:0] v_next,
    output wire                  spike
);
    wire signed [V_W:0] diff = {v_int[V_W-1], v_int} - {threshold[V_W-1], threshold};
    assign spike = fire_en & ~diff[V_W];                    // v_int >= threshold
    // diff >= 0 whenever spike=1; clamp the (threshold < 0) corner to VMAX.
    wire signed [V_W-1:0] diff_sat = (diff[V_W:V_W-1] == 2'b01) ? {1'b0, {(V_W-1){1'b1}}}
                                                                  : diff[V_W-1:0];
    assign v_next = !spike     ? v_int :
                    reset_mode ? diff_sat : v_reset;
endmodule

`default_nettype wire
