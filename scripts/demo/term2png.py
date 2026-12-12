#!/usr/bin/env python3
"""Render a captured console log as a terminal-style PNG.

Usage: term2png.py LOG OUT.png --cmd "$ command that produced it" [--max-lines N] [--width COLS]
The text is drawn exactly as captured (only ANSI codes are stripped and very long
logs can be cut to the first/last lines with an explicit "... N lines omitted ..." marker).
"""
import argparse, re
from PIL import Image, ImageDraw, ImageFont

ap = argparse.ArgumentParser()
ap.add_argument("log"); ap.add_argument("out")
ap.add_argument("--cmd", default="")
ap.add_argument("--title", default="bash")
ap.add_argument("--max-lines", type=int, default=60)
ap.add_argument("--width", type=int, default=110)
ap.add_argument("--head", type=int, default=0, help="when cutting, keep this many first lines (rest from the end)")
a = ap.parse_args()

ansi = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]")
raw = open(a.log, encoding="utf-8", errors="replace").read().replace("\r\n", "\n")
lines = [ansi.sub("", l).replace("\t", "    ") for l in raw.rstrip("\n").split("\n")]
if a.cmd:
    lines = [a.cmd] + lines
if len(lines) > a.max_lines:
    head = a.head or a.max_lines // 2
    tail = a.max_lines - head - 1
    lines = lines[:head] + [f"... {len(lines) - head - tail} lines omitted ..."] + lines[-tail:]
wrapped = []
for l in lines:
    while len(l) > a.width:
        wrapped.append(l[:a.width]); l = "  " + l[a.width:]
    wrapped.append(l)

font = ImageFont.truetype("/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf", 15)
bold = ImageFont.truetype("/usr/share/fonts/truetype/dejavu/DejaVuSansMono-Bold.ttf", 15)
cw = font.getlength("M"); lh = 20
W = int(cw * max(60, min(a.width, max(len(l) for l in wrapped)) + 2)) + 30
H = 44 + lh * len(wrapped) + 24
img = Image.new("RGB", (W, H), (24, 26, 33))
d = ImageDraw.Draw(img)
d.rectangle([0, 0, W, 32], fill=(44, 47, 56))
for i, c in enumerate([(255, 95, 86), (255, 189, 46), (39, 201, 63)]):
    d.ellipse([14 + i * 22, 10, 26 + i * 22, 22], fill=c)
d.text((W / 2 - font.getlength(a.title) / 2, 7), a.title, font=font, fill=(170, 175, 185))

GREEN, RED, YEL, CYAN, FG, DIM = (80, 220, 120), (255, 100, 100), (240, 200, 90), (110, 190, 255), (220, 223, 228), (130, 135, 145)
pat = re.compile(r"(PASS(?:ED)?|passed|OK\b|ok\b|✓)|(FAIL(?:ED)?|failed|ERRORS?|Errors?|errors?)|(WARN(?:ING)?|warnings?)")
y = 40
for i, l in enumerate(wrapped):
    x = 15
    if a.cmd and i == 0:
        d.text((x, y), l, font=bold, fill=CYAN); y += lh; continue
    if l.startswith("... ") and l.endswith("omitted ..."):
        d.text((x, y), l, font=font, fill=DIM); y += lh; continue
    pos = 0
    for m in pat.finditer(l):
        d.text((x, y), l[pos:m.start()], font=font, fill=FG); x += font.getlength(l[pos:m.start()])
        col = GREEN if m.group(1) else RED if m.group(2) else YEL
        if m.group(2) and re.search(r"(^|\D)0 $", l[:m.start()]):
            col = GREEN  # "0 failed" / "0 errors" is good news
        d.text((x, y), m.group(0), font=bold, fill=col); x += bold.getlength(m.group(0))
        pos = m.end()
    d.text((x, y), l[pos:], font=font, fill=FG)
    y += lh
img.save(a.out)
print(f"wrote {a.out} ({W}x{H}, {len(wrapped)} lines)")
