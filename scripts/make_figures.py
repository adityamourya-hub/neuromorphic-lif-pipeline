#!/usr/bin/env python3
"""
make_figures.py -- regenerate the README figures from real outputs.

  docs/figures/p1_architecture.png       block diagram (clock domains, pipeline)
  docs/figures/p1_lif_neuron_trace.png   RTL membrane potential vs Python model
  docs/figures/p1_leak_lut.png           hardware decay LUT vs ideal exponential
  docs/figures/p1_burst_overflow.png     waveform: burst fills the CDC FIFO, drops counted
  docs/figures/p1_hazard_interlock.png   waveform: same-neuron RAW interlock stalls issue
  docs/figures/p1_utilization.png        Yosys synth_xilinx resource estimate vs XC7A35T

Runs the simulations it needs (Icarus) unless --no-sim is given.
Usage: python3 scripts/make_figures.py      (from the project root)
"""
import csv
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "python_reference"))
for cand in (os.path.join(ROOT, "scripts"), os.path.join(ROOT, "..", "common", "scripts")):
    if os.path.isfile(os.path.join(cand, "figlib.py")):
        sys.path.insert(0, cand)
import figlib as fl  # noqa: E402
from figlib import AQUA, BLUE, GRID, ORANGE, TEXT, TEXT2, plt  # noqa: E402
from lif_model import build_decay_lut  # noqa: E402

FIG = os.path.join(ROOT, "docs", "figures")
CORE = ["rtl/cdc_primitives.v", "rtl/async_fifo.v", "rtl/lif_datapath.v", "rtl/lif_core.v",
        "rtl/dvs_event_rx.v", "rtl/event_decoder.v", "rtl/spike_encoder.v", "rtl/neuro_top.v"]


def sh(cmd):
    subprocess.run(cmd, cwd=ROOT, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def simulate():
    os.makedirs(os.path.join(ROOT, "simulation/build"), exist_ok=True)
    os.makedirs(os.path.join(ROOT, "simulation/waves"), exist_ok=True)
    sh(["python3", "python_reference/gen_neuron_vectors.py", "--outdir", "simulation/vectors"])
    sh(["iverilog", "-g2012", "-o", "simulation/build/tb_lif_neuron.vvp", "testbench/tb_lif_neuron.v",
        "rtl/lif_datapath.v", "rtl/lif_neuron.v"])
    sh(["vvp", "-n", "simulation/build/tb_lif_neuron.vvp", "+DUMP=simulation/waves/lif_neuron_rtl.csv"])
    sh(["iverilog", "-g2012", "-o", "simulation/build/tb_neuro_top.vvp", "testbench/tb_neuro_top.v"] + CORE)
    for scen, name in ((5, "burst"), (4, "hazard")):
        sh(["vvp", "-n", "simulation/build/tb_neuro_top.vvp", f"+VCD_SCEN={scen}"])
        os.replace(os.path.join(ROOT, "simulation/waves/neuro_scenario.vcd"),
                   os.path.join(ROOT, f"simulation/waves/neuro_{name}.vcd"))


def fig_architecture():
    d = fl.Diagram(13, 5.6, "Neuromorphic event-driven LIF pipeline (neuro_top)")
    d.region(2, 0, 34, 48, "clk_dvs domain (event sensor side)", BLUE)
    d.region(50, 0, 78, 48, "clk_core domain (100 MHz)", AQUA)
    d.box("cam", 4, 30, 14, 9, "DVS event bus", "x, y, polarity, ts, valid")
    d.box("rx", 20, 30, 14, 9, "dvs_event_rx", "timestamp, accept/drop", BLUE)
    d.box("fifo", 36, 28, 15, 13, "async_fifo", "512 x 49 b, Gray ptrs", ORANGE)
    d.box("dec", 54, 30, 14, 9, "event_decoder", "bounds, pool, weight", AQUA)
    d.box("core", 72, 27, 20, 15, "lif_core", "S1 dt+LUT | S2 V*D\nS3 leak+int | S4 fire", AQUA)
    d.box("enc", 96, 30, 15, 9, "spike_encoder", "AER word, latency", AQUA)
    d.box("out", 114, 30, 12, 9, "AER out", "valid/ready")
    d.box("ram", 72, 13, 9, 9, "state RAM", "256 x {tick,V}", fs=8.5)
    d.box("lut", 83, 13, 9, 9, "decay LUT", "beta^dt, 256", fs=8.5)
    d.box("csr", 100, 2, 18, 9, "neuro CSR", "config + counters")
    d.box("hs", 20, 2, 24, 9, "cdc_handshake / sync2", "stats -> core, cfg -> dvs", ORANGE)
    d.arrow("cam", "rx"); d.arrow("rx", "fifo"); d.arrow("fifo", "dec", "FWFT")
    d.arrow("dec", "core", "valid/ready"); d.arrow("core", "enc", "spike")
    d.arrow("enc", "out")
    d.arrow("core", "ram", sa="b", sb="t", fa=0.25, style="<|-|>")
    d.arrow("core", "lut", sa="b", sb="t", fa=0.75, style="<|-|>")
    d.arrow("hs", "csr", "statistics (multi-bit, req/ack handshake)", sa="r", sb="l", lpos=0.3, loff=(0, 0.5))
    d.arrow("rx", "hs", sa="b", sb="t", fb=0.55, style="-|>")
    d.text(4, 50.5, "Backpressure propagates right-to-left; the sensor side cannot stall, so a full FIFO drops "
                    "the event AND counts it (never silent).", fontsize=8)
    d.save(os.path.join(FIG, "p1_architecture.png"))


def fig_neuron_trace():
    rows = list(csv.DictReader(open(os.path.join(ROOT, "simulation/waves/lif_neuron_rtl.csv"))))
    segs = {int(r.split()[0]): r.split()[1] for r in open(os.path.join(ROOT, "simulation/vectors/lif_neuron_segments.txt"))}
    pick = [k for k, v in segs.items() if v in ("leak_decay_positive", "repeated_spikes_subtract")]
    fig, axes = plt.subplots(1, 2, figsize=(11, 3.6))
    for ax, sid in zip(axes, pick):
        r = [x for x in rows if int(x["segment"]) == sid and int(x["step"]) == 1]
        v_rtl = [int(x["v_rtl"]) for x in r]
        v_exp = [int(x["v_expected"]) for x in r]
        steps = list(range(len(r)))
        ax.plot(steps, v_exp, color=ORANGE, lw=4, alpha=0.35, label="Python model (expected)")
        ax.plot(steps, v_rtl, color=BLUE, lw=1.6, label="RTL lif_neuron (simulated)")
        spk = [i for i, x in enumerate(r) if int(x["spike"])]
        if spk:
            ax.scatter(spk, [v_rtl[i] for i in spk], s=22, color=AQUA, zorder=5, label="spike (RTL)",
                       edgecolor="white", linewidth=1)
        ax.set_title(segs[sid].replace("_", " "), loc="left", fontsize=10.5)
        ax.set_xlabel("time step")
        ax.grid(color=GRID, lw=0.6)
        ax.spines["left"].set_color("#bdbdbd")
    axes[0].set_ylabel("membrane potential V (16-bit signed)")
    h0, l0 = axes[0].get_legend_handles_labels()
    h1, l1 = axes[1].get_legend_handles_labels()
    axes[0].legend(h0 + [h for h, l in zip(h1, l1) if l not in l0], l0 + [l for l in l1 if l not in l0],
                   frameon=False, fontsize=8, loc="upper right")
    mism = sum(1 for x in rows if x["v_rtl"] != x["v_expected"])
    fig.suptitle(f"LIF neuron: RTL vs bit-exact Python model -- {len(rows)} cycles compared, {mism} mismatches",
                 x=0.01, ha="left", fontsize=11, weight="bold", color=TEXT)
    fig.tight_layout()
    fig.savefig(os.path.join(FIG, "p1_lif_neuron_trace.png"), bbox_inches="tight")
    plt.close(fig)


def fig_leak_lut():
    beta = 0xF000
    lut = build_decay_lut(beta)
    ideal = [(beta / 65536.0) ** k for k in range(64)]
    hw = [lut[k] / 65536.0 for k in range(64)]
    fig, ax = plt.subplots(figsize=(7.5, 3.4))
    ax.plot(range(64), ideal, color=ORANGE, lw=2, label="ideal  beta^dt  (float)")
    ax.plot(range(64), hw, color=BLUE, lw=1.6, ls="--", label="hardware LUT  (Q1.16, truncating)")
    err = max(abs(a - b) for a, b in zip(ideal, hw))
    ax.set_xlabel("elapsed leak ticks dt")
    ax.set_ylabel("decay factor D")
    ax.set_title(f"Event-driven leak: decay LUT for beta = 0.9375 (max abs error {err:.1e})", loc="left", fontsize=10.5)
    ax.grid(color=GRID, lw=0.6)
    ax.legend(frameon=False, fontsize=8.5)
    ax.text(63, 0.55, "model analysis (python_reference/lif_model.py),\nsame recurrence as rtl/lif_core.v",
            ha="right", fontsize=7.5, color=TEXT2)
    fig.tight_layout()
    fig.savefig(os.path.join(FIG, "p1_leak_lut.png"), bbox_inches="tight")
    plt.close(fig)


def first_time(data, key, val="1"):
    for t, v in data.get(key, []):
        if v == val:
            return t
    return 0


def fig_waves():
    sigs = ["dut.cam_valid", "dut.u_fifo.wlevel", "dut.u_fifo.wfull", "dut.u_rx.overflow_sticky",
            "dut.u_rx.cnt_dropped", "dut.u_core.ev_valid", "dut.u_core.ev_ready", "dut.u_core.sp_valid",
            "dut.out_valid", "dut.out_ready", "dut.u_core.hazard_stall", "dut.u_core.s1_n", "dut.u_core.ev_nidx"]
    data, ts = fl.parse_vcd(os.path.join(ROOT, "simulation/waves/neuro_burst.vcd"), sigs)
    t0 = first_time(data, "dut.cam_valid")
    t1 = t0 + int(42e-6 / ts)
    fl.plot_waves(data, ts, [
        ("dut.cam_valid", "cam_valid (sensor)", "bit"),
        ("dut.u_fifo.wlevel", "FIFO level (0..512)", "analog"),
        ("dut.u_fifo.wfull", "FIFO full", "bit"),
        ("dut.u_rx.cnt_dropped", "dropped events (counter)", "analog"),
        ("dut.u_rx.overflow_sticky", "overflow sticky", "bit"),
        ("dut.u_core.ev_ready", "core ev_ready", "bit"),
        ("dut.out_ready", "AER out_ready", "bit"),
        ("dut.out_valid", "AER out_valid", "bit")],
        t0 - int(1e-6 / ts), t1, os.path.join(FIG, "p1_burst_overflow.png"),
        "Burst of 1500 events into a back-pressured pipeline: the 512-deep CDC FIFO fills, excess events are dropped AND counted",
        unit="us", height=0.62)
    data, ts = fl.parse_vcd(os.path.join(ROOT, "simulation/waves/neuro_hazard.vcd"), sigs)
    t0 = first_time(data, "dut.u_core.hazard_stall")
    fl.plot_waves(data, ts, [
        ("dut.u_core.ev_valid", "ev_valid (decoded event waiting)", "bit"),
        ("dut.u_core.ev_ready", "ev_ready (issue allowed)", "bit"),
        ("dut.u_core.hazard_stall", "hazard_stall", "bit"),
        ("dut.u_core.ev_nidx", "ev_nidx (target neuron)", "bus"),
        ("dut.u_core.s1_n", "S1 neuron in flight", "bus"),
        ("dut.u_core.sp_valid", "spike out", "bit")],
        t0 - int(60e-9 / ts), t0 + int(400e-9 / ts), os.path.join(FIG, "p1_hazard_interlock.png"),
        "Same-neuron events: issue is held until the older update of that neuron has written back (RAW interlock)",
        unit="ns", height=0.6)


def fig_utilization():
    txt = open(os.path.join(ROOT, "results/yosys/utilization_xc7_neuro_top.txt")).read()

    def cnt(pat):
        return sum(int(m) for m in re.findall(pat + r"\s+(\d+)", txt))
    luts = cnt(r"LUT[1-6]") + 4 * cnt(r"RAM32M") + 2 * cnt(r"RAM64M")
    ffs = cnt(r"FD[CPRS]E")
    bram = cnt(r"RAMB36E1") + 0.5 * cnt(r"RAMB18E1")
    dsp = cnt(r"DSP48E1")
    cap = {"LUT": 20800, "FF": 41600, "BRAM36": 50, "DSP48": 90}
    used = {"LUT": luts, "FF": ffs, "BRAM36": bram, "DSP48": dsp}
    fig, ax = plt.subplots(figsize=(7.5, 2.8))
    names = list(cap)
    pct = [100.0 * used[n] / cap[n] for n in names]
    ax.barh(names, pct, color=BLUE, height=0.5)
    for i, n in enumerate(names):
        ax.text(pct[i] + 0.3, i, f"{used[n]:g} / {cap[n]}  ({pct[i]:.1f} %)", va="center", fontsize=8.5, color=TEXT)
    ax.set_xlim(0, max(pct) * 1.6 + 2)
    ax.invert_yaxis()
    ax.set_xlabel("% of XC7A35T (Arty A7-35T)")
    ax.set_title("neuro_top resource estimate -- Yosys synth_xilinx (not Vivado)", loc="left", fontsize=10.5)
    ax.grid(axis="x", color=GRID, lw=0.6)
    ax.set_axisbelow(True)
    fig.tight_layout()
    fig.savefig(os.path.join(FIG, "p1_utilization.png"), bbox_inches="tight")
    plt.close(fig)


def main():
    os.makedirs(FIG, exist_ok=True)
    if "--no-sim" not in sys.argv:
        simulate()
    fig_architecture(); fig_neuron_trace(); fig_leak_lut(); fig_waves(); fig_utilization()
    print("figures:", ", ".join(sorted(os.listdir(FIG))))


if __name__ == "__main__":
    main()
