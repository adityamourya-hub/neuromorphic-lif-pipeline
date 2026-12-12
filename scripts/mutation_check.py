#!/usr/bin/env python3
"""
mutation_check.py -- Testbench sensitivity check (fault injection).

Each mutant copies rtl/ to a scratch directory, injects ONE deliberate bug,
re-runs the testbench that is supposed to catch it and expects "FAIL".
A mutant that still PASSes means the verification has a blind spot.

Usage: python3 scripts/mutation_check.py   (from the project root)
Writes results/mutation_report.txt
"""
import os
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CORE = ["cdc_primitives.v", "async_fifo.v", "lif_datapath.v", "lif_core.v", "dvs_event_rx.v",
        "event_decoder.v", "spike_encoder.v", "neuro_top.v"]

TB = {
    "neuron": (["testbench/tb_lif_neuron.v"], ["lif_datapath.v", "lif_neuron.v"], []),
    "fifo":   (["testbench/tb_async_fifo.v"], ["cdc_primitives.v", "async_fifo.v"], ["+WP=10", "+RP=23.7"]),
    "system": (["testbench/tb_neuro_top.v"], CORE, []),
}

MUTANTS = [
    ("M1 leak rounds toward -inf instead of zero", "lif_datapath.v",
     "wire signed [PW-1:0] bias    = prod[PW-1] ?", "wire signed [PW-1:0] bias    = 1'b0 ?", "neuron"),
    ("M2 threshold compare '>=' becomes '>'", "lif_datapath.v",
     "assign spike = fire_en & ~diff[V_W];", "assign spike = fire_en & ~diff[V_W] & (|diff);", "neuron"),
    ("M3 saturation removed (wrap-around)", "lif_datapath.v",
     "assign v_int = over  ? vmax[V_W-1:0] :", "assign v_int = 1'b0  ? vmax[V_W-1:0] :", "neuron"),
    ("M4 FIFO full flag ignores pointer MSB inversion", "async_fifo.v",
     "{~rptr_wq[AW:AW-1], rptr_wq[AW-2:0]}", "rptr_wq", "fifo"),
    ("M5 FIFO write allowed when full", "async_fifo.v",
     "wire        wpush      = winc & ~wfull;", "wire        wpush      = winc;", "fifo"),
    ("M6 RAW hazard interlock disabled", "lif_core.v",
     "assign ev_ready     = adv & ~hazard & ~init_busy & ~lut_busy;",
     "assign ev_ready     = adv & ~init_busy & ~lut_busy;", "system"),
    ("M7 leak LUT dt saturation removed", "lif_core.v",
     "(dt_full > DT_MAX) ? {DT_W{1'b1}} : dt_full[DT_W-1:0]", "dt_full[DT_W-1:0]", "system"),
    ("M8 output backpressure ignored by encoder", "spike_encoder.v",
     "assign sp_ready = ~full;", "assign sp_ready = 1'b1;", "system"),
    ("M9 out-of-range check removed", "event_decoder.v",
     "wire in_range = ({1'b0, ex} < SW_LIM) && ({1'b0, ey} < SH_LIM);", "wire in_range = 1'b1;", "system"),
    ("M10 dropped events not counted", "dvs_event_rx.v",
     "if (drop)   cnt_dropped  <= cnt_dropped  + 1'b1;", "if (1'b0)   cnt_dropped  <= cnt_dropped  + 1'b1;", "system"),
    ("M11 subtract-reset uses v_reset", "lif_datapath.v",
     "reset_mode ? diff_sat : v_reset;", "reset_mode ? v_reset : v_reset;", "system"),
]


def run(tbname, rtl_dir):
    tb_files, rtl_files, plus = TB[tbname]
    with tempfile.TemporaryDirectory() as bdir:
        vvp = os.path.join(bdir, "sim.vvp")
        srcs = [os.path.join(ROOT, t) for t in tb_files] + [os.path.join(rtl_dir, r) for r in rtl_files]
        c = subprocess.run(["iverilog", "-g2012", "-o", vvp] + srcs, capture_output=True, text=True)
        if c.returncode != 0:
            return "COMPILE_ERROR", c.stderr[-500:]
        r = subprocess.run(["vvp", "-n", vvp] + plus, capture_output=True, text=True, cwd=ROOT, timeout=900)
        out = r.stdout
        verdict = "PASS" if "TEST" in out and ": PASS" in out and "FAIL" not in out else "FAIL"
        first_fail = next((ln for ln in out.splitlines() if "FAIL" in ln), "")
        return verdict, first_fail


def main():
    lines = ["mutation (fault-injection) report", "=" * 60]
    killed = 0
    # baseline: unmodified RTL must pass every testbench
    for tbname in TB:
        v, _ = run(tbname, os.path.join(ROOT, "rtl"))
        lines.append(f"baseline {tbname:<7}: {v}")
        if v != "PASS":
            print("\n".join(lines)); print("baseline failed -- aborting"); return 1
    for name, fname, a, b, tbname in MUTANTS:
        with tempfile.TemporaryDirectory() as d:
            shutil.copytree(os.path.join(ROOT, "rtl"), os.path.join(d, "rtl"))
            p = os.path.join(d, "rtl", fname)
            src = open(p).read()
            if a not in src:
                lines.append(f"{name}: PATTERN NOT FOUND (mutant invalid)")
                continue
            open(p, "w").write(src.replace(a, b, 1))
            v, why = run(tbname, os.path.join(d, "rtl"))
        status = "KILLED" if v != "PASS" else "SURVIVED"
        killed += status == "KILLED"
        lines.append(f"{name:<52} tb={tbname:<7} -> {status}")
        if why:
            lines.append(f"      first failure: {why.strip()[:150]}")
    lines.append("=" * 60)
    lines.append(f"mutants killed: {killed}/{len(MUTANTS)}")
    report = "\n".join(lines)
    print(report)
    os.makedirs(os.path.join(ROOT, "results"), exist_ok=True)
    open(os.path.join(ROOT, "results", "mutation_report.txt"), "w").write(report + "\n")
    return 0 if killed == len(MUTANTS) else 1


if __name__ == "__main__":
    sys.exit(main())
