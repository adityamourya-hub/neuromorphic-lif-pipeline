#!/usr/bin/env bash
# =============================================================================
# regression: lint -> Python model -> unit TBs -> system TB (3 clock
# ratios) + independent Python cross-check -> board smoke test -> Yosys synth.
#   scripts/run_regression.sh            (from the project root)
#   scripts/run_regression.sh --mutation (also run fault-injection, ~4 min)
# Writes results/regression_summary.txt and per-test logs in results/logs/.
# Requires: iverilog (>=11), verilator (>=5), yosys (>=0.30), python3 (>=3.8)
# =============================================================================
set -uo pipefail
cd "$(dirname "$0")/.."
LOG=results/logs; mkdir -p $LOG simulation/build simulation/logs simulation/waves simulation/vectors
SUMMARY=results/regression_summary.txt
: > $SUMMARY
pass=0; fail=0
record() {  # record <name> <PASS|FAIL> [detail]
  printf "%-46s %s %s\n" "$1" "$2" "${3:-}" | tee -a $SUMMARY
  if [ "$2" = PASS ]; then pass=$((pass+1)); else fail=$((fail+1)); fi
}
check_log() {  # check_log <name> <logfile> <pattern-for-pass>
  if grep -q "$3" "$2" && ! grep -q "TEST.*FAIL" "$2"; then record "$1" PASS; else record "$1" FAIL "(see $2)"; fi
}

CORE="rtl/cdc_primitives.v rtl/async_fifo.v rtl/lif_datapath.v rtl/lif_core.v rtl/dvs_event_rx.v
      rtl/event_decoder.v rtl/spike_encoder.v rtl/neuro_top.v"
echo "neuro_top regression  $(date -u +%Y-%m-%dT%H:%M:%SZ)" | tee -a $SUMMARY
echo "iverilog: $(iverilog -V 2>&1 | head -1) | verilator: $(verilator --version) | yosys: $(yosys -V)" | tee -a $SUMMARY
echo "---------------------------------------------------------------------" | tee -a $SUMMARY

# ---- lint
if scripts/lint.sh > $LOG/lint.log 2>&1; then record "lint (verilator -Wall, 5 tops)" PASS
else record "lint (verilator -Wall, 5 tops)" FAIL "(see $LOG/lint.log)"; fi

# ---- python model + vectors
python3 python_reference/lif_model.py > $LOG/python_selftest.log 2>&1 && record "python model self-test" PASS || record "python model self-test" FAIL
python3 python_reference/gen_neuron_vectors.py --outdir simulation/vectors > $LOG/vectors.log 2>&1 \
  && record "python vector generation" PASS "($(cat $LOG/vectors.log))" || record "python vector generation" FAIL

# ---- LIF neuron unit test
iverilog -g2012 -o simulation/build/tb_lif_neuron.vvp testbench/tb_lif_neuron.v rtl/lif_datapath.v rtl/lif_neuron.v \
  && vvp -n simulation/build/tb_lif_neuron.vvp > $LOG/tb_lif_neuron.log 2>&1
check_log "tb_lif_neuron (vs python, 14 segments)" $LOG/tb_lif_neuron.log "TEST tb_lif_neuron: PASS"

# ---- async FIFO CDC unit test, three clock ratios
iverilog -g2012 -o simulation/build/tb_async_fifo.vvp testbench/tb_async_fifo.v rtl/cdc_primitives.v rtl/async_fifo.v
for r in "10 23.7" "31.3 10" "10 10.3"; do
  set -- $r
  vvp -n simulation/build/tb_async_fifo.vvp +WP=$1 +RP=$2 +SEED=7 > $LOG/tb_async_fifo_w$1_r$2.log 2>&1
  check_log "tb_async_fifo wclk=${1}ns rclk=${2}ns" $LOG/tb_async_fifo_w$1_r$2.log "PASS"
done

# ---- system test, three clock ratios, each followed by the Python cross-check
iverilog -g2012 -o simulation/build/tb_neuro_top.vvp testbench/tb_neuro_top.v $CORE
for p in 20.74 7.3 13.1; do
  vvp -n simulation/build/tb_neuro_top.vvp +DVS_PERIOD=$p +SEED=5 > $LOG/tb_neuro_top_dvs$p.log 2>&1
  check_log "tb_neuro_top clk_dvs=${p}ns (13 scenarios)" $LOG/tb_neuro_top_dvs$p.log "TEST tb_neuro_top.*PASS"
  python3 python_reference/check_core_trace.py --logdir simulation/logs > $LOG/python_cross_check_dvs$p.log 2>&1
  check_log "python cross-check of RTL trace (dvs=${p}ns)" $LOG/python_cross_check_dvs$p.log "TEST python_cross_check: PASS"
  cp simulation/logs/core_events.log $LOG/core_events_dvs$p.log; cp simulation/logs/spikes.log $LOG/spikes_dvs$p.log
done

# ---- board-level smoke test (behavioural MMCM model)
iverilog -g2012 -o simulation/build/tb_arty_top.vvp testbench/tb_arty_top.v testbench/models/clkgen_arty_sim.v \
  $CORE rtl/dvs_event_gen.v rtl/arty_neuro_top.v && vvp -n simulation/build/tb_arty_top.vvp > $LOG/tb_arty_top.log 2>&1
check_log "tb_arty_top (board smoke test)" $LOG/tb_arty_top.log "TEST tb_arty_top: PASS"

# ---- open-source synthesis estimate
if scripts/yosys_synth_xc7.sh > $LOG/yosys_synth.log 2>&1; then record "yosys synth_xilinx (xc7) neuro_top + arty top" PASS
else record "yosys synth_xilinx (xc7) neuro_top + arty top" FAIL "(see $LOG/yosys_synth.log)"; fi

# ---- optional fault injection
if [ "${1:-}" = "--mutation" ]; then
  python3 scripts/mutation_check.py > $LOG/mutation.log 2>&1 \
    && record "mutation check (11 injected bugs killed)" PASS || record "mutation check" FAIL "(see $LOG/mutation.log)"
fi

echo "---------------------------------------------------------------------" | tee -a $SUMMARY
echo "NEURO RESULT: $pass passed, $fail failed" | tee -a $SUMMARY
[ $fail -eq 0 ]
