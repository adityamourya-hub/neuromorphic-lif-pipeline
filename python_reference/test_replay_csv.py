import io
import unittest
from pathlib import Path

from .replay_csv import replay


class ReplayTests(unittest.TestCase):
    def run_rows(self, rows, **kwargs):
        dest = io.StringIO()
        stats = replay(io.StringIO("ts_us,x,y,pol\n" + rows), dest, **kwargs)
        return stats, dest.getvalue().splitlines()[1:]

    def test_example(self):
        path = Path(__file__).resolve().parents[1] / "examples/two_patches.csv"
        output = io.StringIO()
        with path.open() as source:
            stats = replay(source, output)
        self.assertEqual(stats["events"], 10)
        self.assertEqual(output.getvalue(), "ts_us,tick,neuron,aer_hex\n"
                         "60,0,0,0x00000000\n1124,1,17,0x00010011\n")

    def test_crop_edges(self):
        stats, spikes = self.run_rows("0,1,2,1\n0,2,1,1\n0,129,129,1\n0,130,2,1\n",
                                     threshold=256, origin=(2, 2))
        self.assertEqual(stats["outside"], 3)
        self.assertEqual(spikes, ["0,0,255,0x000000FF"])

    def test_leak_across_tick_wrap(self):
        stats, spikes = self.run_rows("67108863,0,0,1\n67108864,0,0,1\n", threshold=512)
        self.assertEqual(stats["aliased_gaps"], 0)
        self.assertEqual(spikes, [])  # 240 + 256 falls short

    def test_full_wrap_alias(self):
        stats, spikes = self.run_rows("0,0,0,1\n67108864,0,0,1\n", threshold=512)
        self.assertEqual(stats["aliased_gaps"], 1)
        self.assertEqual(spikes, ["67108864,0,0,0x00000000"])

    def test_inhibitory_saturation(self):
        stats, spikes = self.run_rows("0,0,0,0\n" * 257)
        self.assertEqual(stats["saturations"], 1)
        self.assertEqual(spikes, [])

    def test_bad_events(self):
        for rows in ("0,1,2,2", "0,-1,2,0", "1,0,0,1\n0,0,0,1", "0,x,0,0", "1,0"):
            with self.subTest(rows=rows), self.assertRaises(ValueError):
                self.run_rows(rows)
