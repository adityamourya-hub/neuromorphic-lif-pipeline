#!/usr/bin/env python3
"""
lif_model.py -- Bit-exact Python reference model of the LIF hardware.

Mirrors rtl/lif_datapath.v, rtl/lif_neuron.v, rtl/lif_core.v and the decode
rules of rtl/event_decoder.v. Pure standard library (no numpy needed).

Numeric contract (see rtl/lif_datapath.v):
  V     signed V_W-bit integer
  D     unsigned Q1.FRAC decay factor (0 .. 1<<FRAC)
  leak  V*D / 2**FRAC rounded toward zero
  int   S = sat(leak + I) to [-2**(V_W-1), 2**(V_W-1)-1]
  fire  spike = S >= threshold
  reset mode 0 -> v_reset ; mode 1 -> min(S - threshold, VMAX)
"""
from dataclasses import dataclass, field

V_W, W_W, ACC_W, FRAC, TICK_W, DT_W = 16, 16, 20, 16, 16, 8


def smin(bits):
    return -(1 << (bits - 1))


def smax(bits):
    return (1 << (bits - 1)) - 1


def to_signed(x, bits):
    x &= (1 << bits) - 1
    return x - (1 << bits) if x >> (bits - 1) else x


def sat(x, bits):
    """Saturate x to a signed `bits`-wide range. Returns (value, saturated?)."""
    if x > smax(bits):
        return smax(bits), True
    if x < smin(bits):
        return smin(bits), True
    return x, False


def leak(v, d, frac=FRAC):
    """V * D / 2**FRAC, rounded toward zero (exactly as lif_leak_integrate)."""
    p = v * d
    if p < 0:
        return (p + (1 << frac) - 1) >> frac   # == -((-p) >> frac)
    return p >> frac


def leak_integrate(v, d, i, v_w=V_W, frac=FRAC):
    return sat(leak(v, d, frac) + i, v_w)


def fire(v_int, threshold, v_reset, reset_mode, v_w=V_W):
    spike = v_int >= threshold
    if not spike:
        return v_int, False
    if reset_mode:
        return min(v_int - threshold, smax(v_w)), True
    return v_reset, True


def build_decay_lut(beta, dt_w=DT_W, frac=FRAC):
    """LUT[0]=1.0, LUT[k]=(LUT[k-1]*beta)>>FRAC  (truncating, as the RTL builder)."""
    lut = [1 << frac]
    for _ in range(1, 1 << dt_w):
        lut.append((lut[-1] * beta) >> frac)
    return lut


# ---------------------------------------------------------------------------
# Discrete-time single neuron (rtl/lif_neuron.v)
# ---------------------------------------------------------------------------
@dataclass
class LIFNeuron:
    beta: int = 0xF000
    threshold: int = 1024
    v_reset: int = 0
    reset_mode: int = 0
    v: int = 0
    acc: int = 0
    spike: int = 0
    sat_pulse: int = 0
    acc_sat_pulse: int = 0

    def reset(self):
        self.v = self.acc = self.spike = self.sat_pulse = self.acc_sat_pulse = 0

    def clock(self, en=1, step=0, clear=0, in_valid=0, weight=0):
        """Advance one clock edge; returns (spike, v, sat_pulse, acc_sat_pulse)."""
        if clear:
            self.reset()
            return self.outputs()
        if not en:
            self.spike = self.sat_pulse = self.acc_sat_pulse = 0
            return self.outputs()
        acc_in, acc_ovf = sat(self.acc + (weight if in_valid else 0), ACC_W)
        self.acc_sat_pulse = int(acc_ovf)
        if step:
            v_int, s = leak_integrate(self.v, self.beta, acc_in)
            self.v, spk = fire(v_int, self.threshold, self.v_reset, self.reset_mode)
            self.spike, self.sat_pulse, self.acc = int(spk), int(s), 0
        else:
            self.acc, self.spike, self.sat_pulse = acc_in, 0, 0
        return self.outputs()

    def outputs(self):
        return self.spike, self.v, self.sat_pulse, self.acc_sat_pulse


# ---------------------------------------------------------------------------
# Event-driven neuron array (rtl/lif_core.v) + decoder rules
# ---------------------------------------------------------------------------
@dataclass
class LIFCore:
    n_neurons: int = 256
    beta: int = 0xF000
    threshold: int = 1024
    v_reset: int = 0
    reset_mode: int = 0
    v: list = field(default_factory=list)
    last_tick: list = field(default_factory=list)
    lut: list = field(default_factory=list)
    saturations: int = 0

    def __post_init__(self):
        self.reset_state()
        self.set_beta(self.beta)

    def reset_state(self):
        self.v = [0] * self.n_neurons
        self.last_tick = [0] * self.n_neurons
        self.saturations = 0

    def set_beta(self, beta):
        self.beta = beta
        self.lut = build_decay_lut(beta)

    def process(self, nidx, weight, tick):
        """Process one decoded event. Returns True if the neuron spikes."""
        dt = (tick - self.last_tick[nidx]) & ((1 << TICK_W) - 1)
        dt = min(dt, (1 << DT_W) - 1)
        v_int, s = leak_integrate(self.v[nidx], self.lut[dt], weight)
        self.saturations += int(s)
        v_next, spk = fire(v_int, self.threshold, self.v_reset, self.reset_mode)
        self.v[nidx] = v_next
        self.last_tick[nidx] = tick & ((1 << TICK_W) - 1)
        return spk


@dataclass
class Decoder:
    sensor_w: int = 128
    sensor_h: int = 128
    pool_shift: int = 3
    w_on: int = 256
    w_off: int = -128
    tick_shift: int = 10

    @property
    def grid_x(self):
        return (self.sensor_w + (1 << self.pool_shift) - 1) >> self.pool_shift

    def decode(self, x, y, pol, ts_us):
        """Return (nidx, weight, tick) or None for an out-of-range event."""
        if not (0 <= x < self.sensor_w and 0 <= y < self.sensor_h):
            return None
        nidx = (y >> self.pool_shift) * self.grid_x + (x >> self.pool_shift)
        w = self.w_on if pol else self.w_off
        tick = (ts_us >> self.tick_shift) & ((1 << TICK_W) - 1)
        return nidx, w, tick


if __name__ == "__main__":
    # Quick self-test of the arithmetic corner cases.
    assert leak(-1, 0xF000) == 0          # rounds toward zero, not to -1
    assert leak(1, 0xF000) == 0
    assert leak(-32768, 1 << 16) == -32768
    assert leak(1000, 0xF000) == 937      # 937.5 -> 937
    assert leak(-1000, 0xF000) == -937    # symmetric
    assert sat(40000, 16) == (32767, True)
    assert fire(1024, 1024, 0, 0) == (0, True)       # equality fires
    assert fire(1023, 1024, 0, 0) == (1023, False)
    assert fire(3000, 1024, 0, 1) == (1976, True)    # subtract mode
    lut = build_decay_lut(0xF000)
    assert lut[0] == 65536 and lut[1] == 0xF000 and lut[255] == 0
    print("lif_model self-test PASS")
