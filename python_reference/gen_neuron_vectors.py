#!/usr/bin/env python3
"""
gen_neuron_vectors.py -- Generate stimulus + expected-response vectors for
testbench/tb_lif_neuron.v from the bit-exact Python model (lif_model.LIFNeuron).

Output (in --outdir):
  lif_neuron_vectors.hex   one 96-bit record per line, read with $readmemh
  lif_neuron_segments.txt  segment id -> name, for readable TB reports
  lif_neuron_trace.csv     cycle-by-cycle expected trace (plots / debugging)

Record layout [95:0]:
  [95:92] type : 0 cycle, 1 config, 2 async reset pulse, 3 segment start, 15 end
  type 0: [67] in_valid [66] clear [65] step [64] en [63:48] weight
          [34] exp_acc_sat [33] exp_sat [32] exp_spike [31:16] exp_v
  type 1: [79:64] beta [63:48] threshold [47:32] v_reset [0] reset_mode
  type 3: [7:0] segment id
"""
import argparse
import os
import random

from lif_model import LIFNeuron, smax, smin

M16 = 0xFFFF


class VecWriter:
    def __init__(self):
        self.recs, self.segments, self.trace = [], [], []
        self.n = LIFNeuron()
        self.seg = -1

    def segment(self, name):
        self.seg += 1
        self.segments.append(name)
        self.recs.append((3 << 92) | self.seg)

    def config(self, beta, threshold, v_reset=0, reset_mode=0):
        n = self.n
        n.beta, n.threshold, n.v_reset, n.reset_mode = beta, threshold, v_reset, reset_mode
        self.recs.append((1 << 92) | ((beta & M16) << 64) | ((threshold & M16) << 48)
                         | ((v_reset & M16) << 32) | (reset_mode & 1))

    def async_reset(self):
        self.n.reset()
        self.recs.append(2 << 92)

    def cycle(self, en=1, step=0, clear=0, in_valid=0, weight=0):
        spk, v, s, a = self.n.clock(en, step, clear, in_valid, weight)
        self.recs.append((0 << 92) | (in_valid << 67) | (clear << 66) | (step << 65) | (en << 64)
                         | ((weight & M16) << 48) | (a << 34) | (s << 33) | (spk << 32)
                         | ((v & M16) << 16))
        self.trace.append((self.seg, en, step, clear, in_valid, weight, spk, v, s, a))

    def step_with(self, weights):
        """Deliver a list of events in separate cycles, the last one on the step."""
        if not weights:
            self.cycle(step=1)
            return
        for w in weights[:-1]:
            self.cycle(in_valid=1, weight=w)
        self.cycle(step=1, in_valid=1, weight=weights[-1])


def build(seed):
    rnd = random.Random(seed)
    w = VecWriter()

    w.segment("reset_defaults")
    w.async_reset()
    for _ in range(4):
        w.cycle(step=1)                       # nothing happens from rest

    w.segment("threshold_crossing")
    w.config(beta=0xFFFF, threshold=1024)
    w.step_with([1023])                       # just below threshold -> no spike
    w.cycle(clear=1)
    w.step_with([1024])                       # exactly at threshold -> spike
    w.step_with([1025])                       # above -> spike
    w.step_with([600]); w.step_with([600])    # crosses on the 2nd step (with leak)

    w.segment("leak_decay_positive")
    w.config(beta=0xE000, threshold=30000)    # 0.875
    w.cycle(clear=1)
    w.step_with([20000])
    for _ in range(60):
        w.cycle(step=1)                       # pure decay to 0, round-toward-zero

    w.segment("leak_decay_negative")
    w.cycle(clear=1)
    w.step_with([-20000])
    for _ in range(60):
        w.cycle(step=1)                       # symmetric decay toward 0

    w.segment("repeated_spikes_reset_to_value")
    w.config(beta=0xF000, threshold=1000, v_reset=-50, reset_mode=0)
    w.cycle(clear=1)
    for _ in range(40):
        w.step_with([300])

    w.segment("repeated_spikes_subtract")
    w.config(beta=0xF000, threshold=1000, v_reset=0, reset_mode=1)
    w.cycle(clear=1)
    for _ in range(40):
        w.step_with([450])
    w.step_with([5000])                       # large residue after subtraction

    w.segment("event_accumulation")
    w.config(beta=0xF800, threshold=2000)
    w.cycle(clear=1)
    for _ in range(10):
        w.step_with([100, 200, -50, 300, 150])  # several events per time step
        for _ in range(3):
            w.cycle()                           # idle cycles between steps

    w.segment("enable_gating")
    w.config(beta=0xF000, threshold=5000)
    w.cycle(clear=1)
    w.step_with([2000])
    for _ in range(5):
        w.cycle(en=0, step=1, in_valid=1, weight=3000)   # ignored, state held
    w.step_with([2500])
    w.step_with([2500])

    w.segment("sync_clear")
    w.step_with([4000]); w.step_with([300])
    w.cycle(clear=1, in_valid=1, weight=999, step=1)     # clear has priority
    w.cycle(step=1)

    w.segment("async_reset_midrun")
    w.step_with([3000]); w.cycle(in_valid=1, weight=1234)
    w.async_reset()
    w.cycle(step=1)

    w.segment("saturation_positive")
    # NOTE: with a 16-bit threshold a potential saturated at +32767 always
    # satisfies S >= threshold, so positive saturation is checked together
    # with firing (both reset modes).
    w.config(beta=0xFFFF, threshold=smax(16), v_reset=0, reset_mode=0)
    w.cycle(clear=1)
    for _ in range(6):
        w.step_with([30000])                             # 2nd step saturates and fires
    w.config(beta=0xFFFF, threshold=20000, v_reset=0, reset_mode=1)
    w.cycle(clear=1)
    for _ in range(6):
        w.step_with([32767])                             # sat -> subtract -> residue 12767

    w.segment("saturation_negative")
    w.config(beta=0xFFFF, threshold=1000)
    w.cycle(clear=1)
    for _ in range(6):
        w.step_with([-30000])

    w.segment("accumulator_saturation")
    w.config(beta=0x8000, threshold=1000)
    w.cycle(clear=1)
    for _ in range(40):
        w.cycle(in_valid=1, weight=32767)                 # acc clips at +2**19-1
    w.cycle(step=1)
    for _ in range(40):
        w.cycle(in_valid=1, weight=-32768)
    w.cycle(step=1)

    w.segment("random_stress")
    for blk in range(40):
        w.config(beta=rnd.randrange(0, 1 << 16), threshold=rnd.randrange(1, 20000),
                 v_reset=rnd.randrange(-500, 500), reset_mode=rnd.randrange(2))
        for _ in range(150):
            r = rnd.random()
            w.cycle(en=int(rnd.random() > 0.05), step=int(rnd.random() < 0.3),
                    clear=int(rnd.random() < 0.005), in_valid=int(r < 0.6),
                    weight=rnd.randrange(smin(16), smax(16) + 1) if rnd.random() < 0.1
                    else rnd.randrange(-800, 1500))
        if blk % 10 == 9:
            w.async_reset()

    w.recs.append(15 << 92)
    return w


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--outdir", default=".")
    ap.add_argument("--seed", type=int, default=2026)
    a = ap.parse_args()
    os.makedirs(a.outdir, exist_ok=True)
    w = build(a.seed)
    with open(os.path.join(a.outdir, "lif_neuron_vectors.hex"), "w") as f:
        for r in w.recs:
            f.write(f"{r:024x}\n")
    with open(os.path.join(a.outdir, "lif_neuron_segments.txt"), "w") as f:
        for i, s in enumerate(w.segments):
            f.write(f"{i} {s}\n")
    with open(os.path.join(a.outdir, "lif_neuron_trace.csv"), "w") as f:
        f.write("segment,en,step,clear,in_valid,weight,exp_spike,exp_v,exp_sat,exp_acc_sat\n")
        for t in w.trace:
            f.write(",".join(map(str, t)) + "\n")
    ncyc = sum(1 for r in w.recs if (r >> 92) == 0)
    print(f"wrote {len(w.recs)} records ({ncyc} checked cycles, {len(w.segments)} segments) "
          f"spikes={sum(t[6] for t in w.trace)} sat={sum(t[8] for t in w.trace)}")


if __name__ == "__main__":
    main()
