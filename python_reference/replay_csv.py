"""Replay timestamped pixels through the fixed-point event model."""

import argparse
import csv
import sys

from .lif_model import Decoder, LIFCore, TICK_W


def replay(source, output, threshold=1024, origin=(0, 0)):
    """Write spikes in event order. Keep only per-neuron state in memory."""
    decoder = Decoder()
    core = LIFCore(threshold=threshold)
    last = [None] * core.n_neurons
    rows = csv.reader(source, strict=True)
    if next(rows, None) != ["ts_us", "x", "y", "pol"]:
        raise ValueError("expected header ts_us,x,y,pol")
    writer = csv.writer(output, lineterminator="\n")
    writer.writerow(["ts_us", "tick", "neuron", "aer_hex"])
    previous = -1
    events = outside = spikes = aliases = 0
    for row in rows:
        try:
            ts, x, y, pol = map(int, row)
        except ValueError as exc:
            raise ValueError(f"line {rows.line_num}: expected four integers") from exc
        if ts < 0 or ts < previous:
            raise ValueError(f"line {rows.line_num}: timestamps must be nonnegative and ordered")
        if pol not in (0, 1) or min(x, y) < 0:
            raise ValueError(f"line {rows.line_num}: expected x,y >= 0 and pol 0 or 1")
        previous = ts
        events += 1
        decoded = decoder.decode(x - origin[0], y - origin[1], pol, ts)
        if decoded is None:
            outside += 1
            continue
        neuron, weight, tick = decoded
        full_tick = ts >> decoder.tick_shift
        if last[neuron] is not None and full_tick - last[neuron] >= 1 << TICK_W:
            aliases += 1
        last[neuron] = full_tick
        if core.process(neuron, weight, tick):
            spikes += 1
            writer.writerow([ts, tick, neuron, f"0x{(tick << 16) | neuron:08X}"])
    return dict(events=events, outside=outside, spikes=spikes,
                saturations=core.saturations, aliased_gaps=aliases)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("recording", help="CSV with header ts_us,x,y,pol")
    parser.add_argument("--threshold", type=int, default=1024, help="1..32767 (default 1024)")
    parser.add_argument("--origin", type=int, nargs=2, default=(0, 0), metavar=("X", "Y"),
                        help="top left of the 128 x 128 crop")
    args = parser.parse_args()
    if not 1 <= args.threshold <= 32767 or min(args.origin) < 0:
        parser.error("threshold must be 1..32767 and crop coordinates nonnegative")
    try:
        with open(args.recording, encoding="utf-8-sig", newline="") as source:
            stats = replay(source, sys.stdout, args.threshold, args.origin)
    except (OSError, ValueError, csv.Error) as exc:
        parser.error(str(exc))
    print(" ".join(f"{key}={value}" for key, value in stats.items()), file=sys.stderr)


if __name__ == "__main__":
    main()
