#!/usr/bin/env python3
"""
check_core_trace.py -- Independent Python cross-check of the RTL system simulation.

Replays the decoded event stream that the RTL LIF core actually consumed
(simulation/logs/core_events.log, written by tb_neuro_top.v) through the
bit-exact Python model (lif_model.LIFCore) and compares:
  * the spike sequence emitted at the RTL AER output (spikes.log), in order
  * the final neuron state RAM (final_state.log)
This is independent of the behavioural model inside the Verilog testbench.

Log grammar:
  E <nidx> <weight> <tick>      event processed by the core (issue order)
  B <beta>                      leak LUT rebuilt with beta (takes effect for later events)
  C <thr> <v_reset> <mode>      threshold / v_reset / reset_mode now in effect
  R                             core reset (state cleared, CSRs back to reset values);
                                also written to spikes.log at the same instant
  S <nidx> <tick>               spike at the AER output

Reset semantics: spikes that were still in flight (pipeline / output FIFO)
when reset asserted are legitimately discarded. Therefore, for every
reset-delimited segment the RTL spike list must be a PREFIX of the model's
expected list; the final segment (no reset after it) must match EXACTLY.
  F <nidx> <v> <tick>           final state of neuron nidx
"""
import argparse
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from lif_model import LIFCore  # noqa: E402

RST = dict(beta=0xF000, threshold=1024, v_reset=0, reset_mode=0)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--logdir", default="simulation/logs")
    a = ap.parse_args()
    core = LIFCore(n_neurons=256, **RST)
    expected = [[]]          # one list per reset-delimited segment
    n_ev = 0
    with open(os.path.join(a.logdir, "core_events.log")) as f:
        for line in f:
            t = line.split()
            if not t:
                continue
            if t[0] == "E":
                n, w, tick = int(t[1]), int(t[2]), int(t[3])
                n_ev += 1
                if core.process(n, w, tick):
                    expected[-1].append((n, tick))
            elif t[0] == "B":
                core.set_beta(int(t[1]))
            elif t[0] == "C":
                core.threshold, core.v_reset, core.reset_mode = int(t[1]), int(t[2]), int(t[3])
            elif t[0] == "R":
                expected.append([])
                core.reset_state()
                core.threshold, core.v_reset, core.reset_mode = RST["threshold"], RST["v_reset"], RST["reset_mode"]
                core.set_beta(RST["beta"])
    got = [[]]
    with open(os.path.join(a.logdir, "spikes.log")) as f:
        for line in f:
            t = line.split()
            if t and t[0] == "S":
                got[-1].append((int(t[1]), int(t[2])))
            elif t and t[0] == "R":
                got.append([])
    errors = 0
    discarded = 0
    if len(got) != len(expected):
        errors += 1
        print(f"  reset segment count differs: rtl={len(got)} python={len(expected)}")
    for si, (g, e) in enumerate(zip(got, expected)):
        last = (si == len(expected) - 1)
        ok = (g == e) if last else (g == e[:len(g)])
        if not ok:
            errors += 1
            for i, (gg, ee) in enumerate(zip(g, e)):
                if gg != ee:
                    print(f"  segment {si}: first spike mismatch at #{i}: rtl={gg} python={ee}")
                    break
            print(f"  segment {si}: rtl={len(g)} python={len(e)} (final={last})")
        else:
            discarded += len(e) - len(g)
    n_got = sum(map(len, got))
    n_exp = sum(map(len, expected))
    state_err = 0
    with open(os.path.join(a.logdir, "final_state.log")) as f:
        for line in f:
            t = line.split()
            if t and t[0] == "F":
                n, v, tick = int(t[1]), int(t[2]), int(t[3])
                if v != core.v[n] or tick != core.last_tick[n]:
                    state_err += 1
                    if state_err <= 5:
                        print(f"  neuron {n}: rtl v={v} t={tick} python v={core.v[n]} t={core.last_tick[n]}")
    errors += state_err
    print(f"python cross-check: events={n_ev} segments={len(expected)} spikes rtl={n_got} "
          f"python={n_exp} (discarded in flight by reset={discarded}) "
          f"state_mismatches={state_err} model_saturations={core.saturations}")
    print("TEST python_cross_check: " + ("PASS" if errors == 0 and n_ev > 0 else "FAIL"))
    return 0 if errors == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
