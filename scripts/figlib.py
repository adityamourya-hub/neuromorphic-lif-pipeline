#!/usr/bin/env python3
"""
figlib.py -- shared figure helpers used by the README figure scripts.

  * block diagrams   : boxes, arrows and shaded regions (clock domains, stages)
  * VCD parsing      : minimal Value Change Dump reader (scalars + vectors)
  * waveforms        : digital waveform renderer for selected VCD signals
  * style            : one palette (validated categorical slots 1-3), neutral text

Every waveform/plot is rendered from real simulation output produced by the
project scripts; nothing is made up for the figures.
"""
import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402
from matplotlib.patches import FancyArrowPatch, FancyBboxPatch, Rectangle  # noqa: E402

# Palette: categorical slots 1-3 (pass all-pairs CVD checks), neutral inks.
BLUE, ORANGE, AQUA = "#257de0", "#f47230", "#00b894"
TEXT, TEXT2, GRID, SURFACE = "#191919", "#666666", "#e3e3e3", "#ffffff"
TINT = {BLUE: "#e6f0fc", ORANGE: "#fdeee6", AQUA: "#e1f6f1", "gray": "#f2f2f2"}

plt.rcParams.update({
    "font.family": "DejaVu Sans", "font.size": 10, "axes.edgecolor": "#bdbdbd",
    "axes.labelcolor": TEXT, "xtick.color": TEXT2, "ytick.color": TEXT2,
    "axes.titlecolor": TEXT, "axes.titlesize": 12, "axes.titleweight": "bold",
    "figure.facecolor": SURFACE, "axes.facecolor": SURFACE, "savefig.dpi": 150,
    "axes.spines.top": False, "axes.spines.right": False,
})


# ------------------------------------------------------------- block diagrams
class Diagram:
    def __init__(self, w, h, title=None):
        self.fig, self.ax = plt.subplots(figsize=(w, h))
        self.ax.set_xlim(0, w * 10)
        self.ax.set_ylim(0, h * 10)
        self.ax.axis("off")
        self.boxes = {}
        if title:
            self.ax.set_title(title, loc="left", pad=8)

    def region(self, x, y, w, h, label, color="gray", label_pos="top"):
        self.ax.add_patch(FancyBboxPatch((x, y), w, h, boxstyle="round,pad=0.3,rounding_size=1.5",
                                         fc=TINT.get(color, color), ec="none", zorder=0))
        ty = y + h - 1.5 if label_pos == "top" else y + 1.2
        self.ax.text(x + 1.2, ty, label, fontsize=8.5, color=TEXT2, va="top" if label_pos == "top" else "bottom",
                     style="italic", zorder=1)

    def box(self, key, x, y, w, h, label, sub=None, accent=None, fs=9.5):
        self.ax.add_patch(FancyBboxPatch((x, y), w, h, boxstyle="round,pad=0.2,rounding_size=1",
                                         fc="white", ec=accent or "#9e9e9e", lw=1.4, zorder=2))
        if sub:
            self.ax.text(x + w / 2, y + h * 0.62, label, ha="center", va="center", fontsize=fs,
                         color=TEXT, weight="bold", zorder=3)
            self.ax.text(x + w / 2, y + h * 0.30, sub, ha="center", va="center", fontsize=fs - 2.0,
                         color=TEXT2, zorder=3)
        else:
            self.ax.text(x + w / 2, y + h / 2, label, ha="center", va="center", fontsize=fs,
                         color=TEXT, weight="bold", zorder=3)
        self.boxes[key] = (x, y, w, h)

    def _port(self, key, side, frac=0.5):
        x, y, w, h = self.boxes[key]
        return {"r": (x + w, y + h * frac), "l": (x, y + h * frac),
                "t": (x + w * frac, y + h), "b": (x + w * frac, y)}[side]

    def arrow(self, a, b, label=None, sa="r", sb="l", fa=0.5, fb=0.5, color="#616161",
              style="-|>", rad=0.0, lw=1.3, ls="-", lpos=0.5, loff=(0, 1.2), fs=7.5):
        p0, p1 = self._port(a, sa, fa), self._port(b, sb, fb)
        self.ax.add_patch(FancyArrowPatch(p0, p1, arrowstyle=style, mutation_scale=11, color=color,
                                          lw=lw, ls=ls, connectionstyle=f"arc3,rad={rad}", zorder=4))
        if label:
            mx = p0[0] + (p1[0] - p0[0]) * lpos + loff[0]
            my = p0[1] + (p1[1] - p0[1]) * lpos + loff[1]
            self.ax.text(mx, my, label, ha="center", va="bottom", fontsize=fs, color=TEXT2, zorder=5,
                         bbox=dict(fc="white", ec="none", pad=0.4, alpha=0.85))

    def text(self, x, y, s, **kw):
        kw.setdefault("fontsize", 8)
        kw.setdefault("color", TEXT2)
        self.ax.text(x, y, s, **kw)

    def save(self, path):
        self.fig.tight_layout()
        self.fig.savefig(path, bbox_inches="tight", facecolor=SURFACE)
        plt.close(self.fig)


# ------------------------------------------------------------------- VCD
def parse_vcd(path, wanted):
    """Return {name: [(time, value_str), ...]} for signals whose (hierarchical)
    name ends with one of `wanted` (e.g. 'u_core.ev_valid'). Also returns the
    timescale in seconds."""
    ids, data, scope, t, ts = {}, {}, [], 0, 1e-9
    with open(path) as f:
        it = iter(f)
        for line in it:
            tok = line.split()
            if not tok:
                continue
            if tok[0] == "$timescale":
                spec = " ".join(tok[1:]).replace("$end", "").strip() or next(it).strip()
                num = "".join(c for c in spec if c.isdigit()) or "1"
                unit = spec.lstrip("0123456789").strip()
                ts = int(num) * {"s": 1, "ms": 1e-3, "us": 1e-6, "ns": 1e-9, "ps": 1e-12, "fs": 1e-15}[unit]
            elif tok[0] == "$scope":
                scope.append(tok[2])
            elif tok[0] == "$upscope":
                scope.pop()
            elif tok[0] == "$var":
                code, name = tok[3], tok[4]
                full = ".".join(scope[1:] + [name])
                for w in wanted:
                    if full == w or full.endswith("." + w) or (w == name and len(scope) == 1):
                        ids.setdefault(code, []).append(w)
                        data.setdefault(w, [])
            elif tok[0] == "$enddefinitions":
                break
        for line in it:
            line = line.strip()
            if not line:
                continue
            c = line[0]
            if c == "#":
                t = int(line[1:])
            elif c in "01xzXZ":
                code = line[1:]
                for w in ids.get(code, []):
                    data[w].append((t, line[0]))
            elif c in "bBrR":
                val, code = line[1:].split()
                for w in ids.get(code, []):
                    data[w].append((t, val))
    return data, ts


def _value_at(changes, t):
    v = None
    for tt, vv in changes:
        if tt > t:
            break
        v = vv
    return v


def plot_waves(data, ts, signals, t0, t1, path, title, unit="ns", height=0.55, fmt=None, notes=None, rel=True):
    """signals: list of (key, label, kind) with kind 'bit' or 'bus' or 'analog'."""
    scale = {"ns": 1e-9, "us": 1e-6}[unit] / ts
    # clip the window before the first X/Z sample ($dumpoff marks all signals X)
    for key, _, _ in signals:
        for tt, v in data.get(key, []):
            if t0 < tt < t1 and any(c in "xzXZ" for c in v):
                t1 = tt
                break
    base = t0 if rel else 0
    n = len(signals)
    fig, ax = plt.subplots(figsize=(11, 0.6 + height * n))
    ax.set_xlim((t0 - base) / scale, (t1 - base) / scale)
    ax.set_ylim(-0.6, n)
    yt = []
    for i, (key, label, kind) in enumerate(signals):
        y = n - 1 - i
        yt.append((y + 0.35, label))
        ch = [(tt, v) for tt, v in data.get(key, [])]
        init = _value_at(ch, t0)
        seg = [(t0, init)] + [(tt, v) for tt, v in ch if t0 < tt < t1] + [(t1, None)]
        for (ta, va), (tb, _) in zip(seg[:-1], seg[1:]):
            xa, xb = (ta - base) / scale, (tb - base) / scale
            if va is None:
                continue
            if kind == "bit":
                lvl = {"1": 0.7, "0": 0.0}.get(va, 0.35)
                col = BLUE if va in "01" else ORANGE
                ax.plot([xa, xb], [y + lvl, y + lvl], color=col, lw=1.6, solid_capstyle="butt")
                ax.plot([xa, xa], [y, y + 0.7], color=col, lw=0.8, alpha=0.6)
            elif kind == "analog":
                pass
            else:
                ax.add_patch(Rectangle((xa, y), xb - xa, 0.7, fc=TINT[BLUE], ec=BLUE, lw=0.8))
                if (xb - xa) > (t1 - t0) / scale * 0.03:
                    try:
                        num = int(va.replace("x", "0").replace("z", "0"), 2)
                        txt = fmt(key, num) if fmt else str(num)
                    except ValueError:
                        txt = va
                    ax.text((xa + xb) / 2, y + 0.35, txt, ha="center", va="center", fontsize=7, color=TEXT)
        if kind == "analog":
            xs = [(tt - base) / scale for tt, v in seg[:-1]]
            ys = []
            for _, v in seg[:-1]:
                try:
                    ys.append(int(v, 2))
                except (TypeError, ValueError):
                    ys.append(0)
            if ys:
                hi = max(max(ys), 1)
                ax.step(xs + [(t1 - base) / scale], [y + 0.7 * v / hi for v in ys] + [y + 0.7 * ys[-1] / hi],
                        where="post", color=AQUA, lw=1.6)
                ax.text((t1 - base) / scale, y + 0.72, f"max {hi}", fontsize=7, color=TEXT2, ha="right", va="bottom")
    ax.set_yticks([p for p, _ in yt])
    ax.set_yticklabels([lbl for _, lbl in yt], fontsize=8.5)
    ax.tick_params(axis="y", length=0)
    ax.spines["left"].set_visible(False)
    ax.grid(axis="x", color=GRID, lw=0.6)
    ax.set_xlabel(f"time ({unit})" + (" from window start" if rel else ""))
    ax.set_title(title, loc="left")
    if notes:
        for (x, txt) in notes:
            ax.axvline(x, color=ORANGE, lw=0.8, ls="--")
            ax.text(x, n - 0.45, txt, fontsize=7.5, color=TEXT, ha="left", va="bottom",
                    bbox=dict(fc="white", ec="none", pad=0.3))
    fig.tight_layout()
    fig.savefig(path, bbox_inches="tight", facecolor=SURFACE)
    plt.close(fig)
