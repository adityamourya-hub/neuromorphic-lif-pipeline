#!/usr/bin/env bash
# Verilator -Wall lint of all synthesizable RTL (waivers: scripts/verilator_lint.vlt).
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p results
VLT=scripts/verilator_lint.vlt
CORE="rtl/cdc_primitives.v rtl/async_fifo.v rtl/lif_datapath.v rtl/lif_neuron.v rtl/lif_core.v
      rtl/dvs_event_rx.v rtl/event_decoder.v rtl/spike_encoder.v rtl/neuro_top.v"
rc=0
lint() { local top=$1; shift
  if verilator --lint-only -Wall $VLT --top-module "$top" "$@" > results/lint_$top.log 2>&1; then
     echo "LINT PASS  $top"; else echo "LINT FAIL  $top (see results/lint_$top.log)"; rc=1; fi; }
lint lif_neuron     rtl/lif_datapath.v rtl/lif_neuron.v
lint async_fifo     rtl/cdc_primitives.v rtl/async_fifo.v
lint neuro_top      $CORE
lint dvs_event_gen  rtl/dvs_event_gen.v
# Board top: Xilinx primitives replaced by the behavioural clock model for lint only.
lint arty_neuro_top $CORE rtl/dvs_event_gen.v rtl/arty_neuro_top.v testbench/models/clkgen_arty_sim.v --timing -Wno-STMTDLY
exit $rc
