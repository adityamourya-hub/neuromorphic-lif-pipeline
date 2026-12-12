#!/usr/bin/env bash
# Open-source Xilinx 7-series synthesis (Yosys synth_xilinx) -> resource ESTIMATE.
# This is NOT Vivado: LUT/FF/BRAM/DSP counts are indicative, no timing closure.
# Usage: scripts/yosys_synth_xc7.sh   (from the project root)
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=results/yosys; mkdir -p $OUT
CORE="rtl/cdc_primitives.v rtl/async_fifo.v rtl/lif_datapath.v rtl/lif_core.v rtl/dvs_event_rx.v
      rtl/event_decoder.v rtl/spike_encoder.v rtl/neuro_top.v"
for top in neuro_top arty_neuro_top; do
  files="$CORE"
  [ $top = arty_neuro_top ] && files="$CORE rtl/dvs_event_gen.v rtl/clkgen_arty.v rtl/arty_neuro_top.v"
  yosys -q -l $OUT/synth_xc7_$top.log -p "
    read_verilog -sv $(echo $files);
    synth_xilinx -family xc7 -top $top -flatten;
    tee -o $OUT/utilization_xc7_$top.txt stat;
    write_verilog -noattr $OUT/netlist_xc7_$top.v" >/dev/null
  echo "== $top"; grep -E "Number of cells|LUT[1-6]|FD[CPRS]E|RAMB|DSP48|CARRY4|RAM(32|64|128|256)|SRL|MUXF|BUFG|MMCM" $OUT/utilization_xc7_$top.txt | sed 's/^ */  /'
done
