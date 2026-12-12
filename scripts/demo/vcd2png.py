#!/usr/bin/env python3
"""Plot signals from a real simulator VCD dump as a digital waveform PNG.

Usage: vcd2png.py dump.vcd out.png --signals tb.clk tb.dut.x ... [--t0 NS] [--t1 NS] [--title T]
Signal names are matched as full hierarchical names or by suffix.
"""
import argparse, re, sys
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt

ap = argparse.ArgumentParser()
ap.add_argument("vcd"); ap.add_argument("out")
ap.add_argument("--signals", nargs="+", required=True)
ap.add_argument("--t0", type=float, default=None); ap.add_argument("--t1", type=float, default=None)
ap.add_argument("--title", default="")
ap.add_argument("--hex", action="store_true", help="show buses in hex (default)")
ap.add_argument("--dec", action="store_true", help="show buses in decimal")
ap.add_argument("--analog", nargs="*", default=[], help="buses to draw as a stepped analog trace (signed)")
a = ap.parse_args()

ids, widths, names = {}, {}, {}
scope = []
timescale_ns = 1.0
txt = open(a.vcd, errors="replace").read()
m = re.search(r"\$timescale\s+(\d+)\s*(s|ms|us|ns|ps|fs)\s+\$end", txt)
if m:
    timescale_ns = int(m.group(1)) * {"s": 1e9, "ms": 1e6, "us": 1e3, "ns": 1, "ps": 1e-3, "fs": 1e-6}[m.group(2)]
hdr, _, body = txt.partition("$enddefinitions")
for tok in re.finditer(r"\$scope\s+\w+\s+(\S+)\s+\$end|\$upscope\s+\$end|\$var\s+\w+\s+(\d+)\s+(\S+)\s+(\S+)(?:\s+\[[^\]]*\])?\s+\$end", hdr):
    if tok.group(1):
        scope.append(tok.group(1))
    elif tok.group(0).startswith("$upscope"):
        scope.pop()
    else:
        w, code, nm = int(tok.group(2)), tok.group(3), tok.group(4)
        full = ".".join(scope + [nm])
        names.setdefault(full, code); widths[code] = w

def find(sig):
    if sig in names: return sig
    c = [n for n in names if n.endswith("." + sig) or n == sig]
    if not c: sys.exit(f"signal {sig} not found; some names: {list(names)[:40]}")
    return min(c, key=len)

sel = [find(s) for s in a.signals]
codes = {names[s]: s for s in sel}
series = {s: [] for s in sel}
t = 0.0
for line in body.split("\n"):
    line = line.strip()
    if not line or line.startswith("$"): continue
    if line[0] == "#":
        t = int(line[1:]) * timescale_ns; continue
    if line[0] in "01xzXZ" and len(line) > 1 and line[1:] in codes:
        series[codes[line[1:]]].append((t, line[0]))
    elif line[0] in "bB":
        val, code = line[1:].split()
        if code in codes: series[codes[code]].append((t, val))
tend = t
t0 = a.t0 if a.t0 is not None else 0.0
t1 = a.t1 if a.t1 is not None else tend

def fmt(v, w, s):
    if any(ch in v.lower() for ch in "xz"): return "x"
    n = int(v, 2)
    if s in an_full:
        if n >= 1 << (w - 1): n -= 1 << w
        return str(n)
    return str(n) if a.dec else hex(n)[2:].upper()

an_full = {find(s) for s in a.analog}
fig_h = 0.55 * len(sel) + 0.9 + 1.0 * len(an_full)
fig, ax = plt.subplots(figsize=(14, fig_h), dpi=110)
ax.set_facecolor("#111418"); fig.patch.set_facecolor("#111418")
y = 0
yt, yl = [], []
for s in reversed(sel):
    pts = series[s]; w = widths[names[s]]
    # value at t0
    cur = None; seg = []
    for (tt, v) in pts:
        if tt <= t0: cur = v
        elif tt <= t1: seg.append((tt, v))
    seq = [(t0, cur if cur is not None else "x")] + seg + [(t1, None)]
    h = 1.6 if s in an_full else 0.7
    if s in an_full:
        vals = []
        for (tt, v) in seq[:-1]:
            try: n = int(v, 2); n = n - (1 << w) if n >= 1 << (w - 1) else n
            except Exception: n = 0
            vals.append(n)
        lo, hi = min(vals), max(vals); span = (hi - lo) or 1
        xs, ys = [], []
        for i, (tt, v) in enumerate(seq[:-1]):
            yy = y + 0.1 + h * 0.9 * (vals[i] - lo) / span
            xs += [tt, seq[i + 1][0]]; ys += [yy, yy]
        ax.plot(xs, ys, color="#ffb454", lw=1.2)
        ax.text(t1, y + h, f" max {hi}", color="#888", fontsize=7, va="top")
        ax.text(t1, y + 0.1, f" min {lo}", color="#888", fontsize=7, va="bottom")
    elif w == 1:
        xs, ys = [], []
        for i, (tt, v) in enumerate(seq[:-1]):
            lvl = y + (0.7 if v == "1" else 0.0)
            col = "#ff5555" if v in "xXzZ" else None
            xs += [tt, seq[i + 1][0]]; ys += [lvl, lvl]
        ax.plot(xs, ys, color="#5fd38d", lw=1.1, drawstyle="steps-post")
    else:
        for i, (tt, v) in enumerate(seq[:-1]):
            te = seq[i + 1][0]
            lab = fmt(v, w, s)
            col = "#ff5555" if lab == "x" else "#6cb6ff"
            ax.fill([tt, tt + (te - tt) * 0.0, te, te, tt], [y + 0.35, y + 0.7, y + 0.7, y, y], color=col, alpha=0.18)
            ax.plot([tt, te], [y + 0.7, y + 0.7], color=col, lw=0.8); ax.plot([tt, te], [y, y], color=col, lw=0.8)
            ax.plot([tt, tt], [y, y + 0.7], color=col, lw=0.8)
            if (te - tt) > (t1 - t0) * 0.012:
                ax.text((tt + te) / 2, y + 0.35, lab, color="white", fontsize=7, ha="center", va="center", clip_on=True)
    yt.append(y + h / 2); yl.append(s.split(".", 1)[-1] if "." in s else s)
    y += h + 0.45
ax.set_yticks(yt); ax.set_yticklabels(yl, color="#d0d4da", fontsize=8, family="monospace")
ax.set_xlim(t0, t1); ax.set_ylim(-0.3, y)
ax.tick_params(axis="x", colors="#aaa", labelsize=8)
ax.set_xlabel("time (ns)", color="#aaa", fontsize=9)
for sp in ax.spines.values(): sp.set_color("#333")
ax.grid(axis="x", color="#2a2f36", lw=0.6)
if a.title: ax.set_title(a.title, color="white", fontsize=11, loc="left")
fig.tight_layout(); fig.savefig(a.out, facecolor=fig.get_facecolor())
print("wrote", a.out)
