#!/usr/bin/env bash
# Regenerates the images in docs/demo/ from a real run (needs iverilog, verilator, yosys, python3 + matplotlib + pillow).
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p docs/demo simulation/waves
( time bash scripts/run_regression.sh ) > /tmp/regression_run.txt 2>&1 || true
python3 scripts/demo/term2png.py /tmp/regression_run.txt docs/demo/regression_run.png \
  --cmd '$ bash scripts/run_regression.sh' --title 'neuromorphic-lif-pipeline: full regression' --width 150
vvp -n simulation/build/tb_lif_neuron.vvp +vcd > /dev/null
python3 scripts/demo/vcd2png.py simulation/waves/tb_lif_neuron.vcd docs/demo/lif_neuron_waveform.png \
  --signals tb_lif_neuron.clk tb_lif_neuron.in_valid tb_lif_neuron.weight tb_lif_neuron.threshold tb_lif_neuron.v_mem tb_lif_neuron.spike \
  --analog tb_lif_neuron.v_mem --t0 1340 --t1 1720 --dec \
  --title 'tb_lif_neuron.vcd from Icarus Verilog: v_mem integrates weighted input, crosses threshold, spikes and resets'
