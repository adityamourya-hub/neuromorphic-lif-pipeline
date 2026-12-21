# Event-driven spiking neurons in Verilog

A dynamic vision sensor (DVS) reports brightness changes one pixel at a time.
This design maps those events to **256 leaky integrate-and-fire neurons**
and emits a 32-bit address-event word whenever a neuron fires.

[Replay ten events](#try-it-with-python) · [RTL](rtl/neuro_top.v) · [15 regression checks](results/regression_summary.txt) · [Arty A7 workflow](docs/FPGA_WORKFLOW.md)

## Lab work and public RTL

**Advanced CASP Research Lab, NSUT · 2024–2025.** I synthesized a lab version
in Xilinx Vivado and ran it on a Digilent Arty A7-35T (Artix-7) with
**simulated camera events**. That run used no physical event camera.

**Public implementation.** The saved results cover RTL simulation, Python
comparisons and Yosys synthesis. The lab build and its reports are not
archived here, so I can't tie that run to a specific public commit.
The [board testbench](testbench/tb_arty_top.v) simulates the Arty wrapper.
Vivado timing closure and hardware operation of this revision remain open.

## When does a neuron fire?

![For a threshold of 1024, neuron 0 fires on the fourth ON event. An OFF event makes neuron 17 need a fifth ON event.](docs/two-patches.svg)

Each 8×8 patch in a 128×128 image maps to one LIF neuron. An ON event adds 256.
An OFF event subtracts 128. At 1024 the neuron emits its address and resets.
Four ON events in the same tick are enough to fire a resting neuron.
Spread them over several ticks and some of that charge leaks away.

Use it to choose a threshold for a recording, generate expected spike words
for an RTL test, or study how the pipeline handles bursts. A spike tells you
**where activity accumulated**. It doesn't tell you what moved.

For spatial noise filtering before integration, see the separate
[Basys 3 background-activity filter](https://github.com/adityamourya-hub/fpga_dvs_event_processing). The two designs use different interfaces.

## Try it with Python

From the repository root, with Python 3.8+ and no extra packages, run

```bash
python3 -m python_reference.replay_csv examples/two_patches.csv
```

The [ten synthetic events](examples/two_patches.csv) produce two spikes.

```csv
ts_us,tick,neuron,aer_hex
60,0,0,0x00000000
1124,1,17,0x00010011
```

The first patch fires on its fourth event. In the second patch an OFF
event takes away 128, so the fourth ON event only reaches 896. The fifth
takes it to 1152. Neuron 17 is one patch right and one down from the origin.
The all-zero word is a valid spike when the output handshake succeeds.

Try `--threshold 512` on the same file. You should see four spikes.
To run the model checks and replay tests, use

```bash
python3 python_reference/lif_model.py
python3 -m unittest python_reference.test_replay_csv
```

## Use a recording

Export your events as CSV with the exact header `ts_us,x,y,pol`.
Use nondecreasing integer microseconds, zero-based nonnegative pixel
coordinates and polarity 1 for ON or 0 for OFF. Unwrap timestamp rollovers
before export. Equal timestamps retain file order.

```bash
python3 -m python_reference.replay_csv recording.csv --origin 32 16 --threshold 1024 > spikes.csv
```

This selects pixels x=32…159 and y=16…143. The default origin is (0,0).
The tool streams spikes to stdout and counts to stderr. Check `outside`
for excluded pixels and `aliased_gaps` for neurons idle for at least
65,536 ticks. Those gaps can leave stale charge in the hardware model.
If the command fails, discard any partial output.

For a comparison with [neuro_top](rtl/neuro_top.v), feed the same cropped,
zero-based events, set CTRL to `0x05` (enabled, sensor timestamps, reset to
zero), and allow the setting to cross clock domains before sending events.
The reset default uses **local time**. Match the threshold at CSR `0x08`.
Each tick is 1,024 µs. Compare AER words in order on `out_valid && out_ready`.
The Python model assumes every in-crop event arrives. It skips FIFO timing,
stalls and drops, so check the hardware drop counter first.

## What has been tested?

The [saved regression](results/regression_summary.txt) lists 15 passes. The
system test holds the core period at 10 ns and changes the event clock.
[The Python checker](python_reference/check_core_trace.py) replays the
events the core actually consumed.

| Event clock period | Consumed events | RTL spikes | Model spikes | Final state mismatches |
|---|---:|---:|---:|---:|
| [20.74 ns](results/logs/python_cross_check_dvs20.74.log) | 3,614 | 1,416 | 1,434 | 0 |
| [13.10 ns](results/logs/python_cross_check_dvs13.1.log) | 3,616 | 1,411 | 1,429 | 0 |
| [7.30 ns](results/logs/python_cross_check_dvs7.3.log) | 3,617 | 1,429 | 1,447 | 0 |

**Why are there 18 fewer spikes in each RTL trace?** The test asserts reset
while spikes are still in flight. Before each reset, the emitted sequence
must match the beginning of the model sequence in order. After the last
reset, the sequences must match exactly. The final neuron state is checked
separately during the full regression.

The [asynchronous FIFO tests](testbench/tb_async_fifo.v) use their own
three clock pairs. The [Arty simulation log](results/logs/tb_arty_top.log)
records 385 events processed, 23 spikes and no drops in its first interval.
Blocking the output after clearing the counters produces 36 counted drops.
See the [clock and reset design](docs/CDC.md) and the
[board test diagram](docs/FPGA_WORKFLOW.md#what-the-simulation-checks).

![Single neuron simulation waveform](docs/demo/lif_neuron_waveform.png)

## Inside the pipeline

![The event receiver feeds an asynchronous FIFO, decoder, shared LIF datapath and spike encoder.](docs/figures/p1_architecture.png)

One datapath serves 256 neurons. On each event the core reads the patch's
previous voltage and tick, applies a fixed-point decay factor from a lookup
table, adds the event weight and checks the threshold. Idle patches cost
no update cycles. The lookup stops at 255 ticks. Its rounding can differ
from rounding the voltage separately at every tick.

## Running it

Run these commands from the repository root. The full regression refreshes the files in `results/`.

```bash
# Linux (Debian/Ubuntu)
sudo apt install iverilog verilator yosys python3
# macOS (Homebrew)
brew install icarus-verilog verilator yosys python

scripts/run_regression.sh              # full regression -> results/regression_summary.txt
scripts/run_regression.sh --mutation   # + fault injection (~4 min)

# individual pieces
mkdir -p simulation/vectors simulation/waves
python3 python_reference/gen_neuron_vectors.py --outdir simulation/vectors
iverilog -g2012 -o sim.vvp testbench/tb_lif_neuron.v rtl/lif_datapath.v rtl/lif_neuron.v && vvp -n sim.vvp
iverilog -g2012 -o fifo.vvp testbench/tb_async_fifo.v rtl/cdc_primitives.v rtl/async_fifo.v && vvp -n fifo.vvp +WP=31.3 +RP=10
python3 scripts/make_figures.py        # regenerate docs/figures from fresh simulations
```

Add `+vcd` to any testbench run to dump waveforms into `simulation/waves/`.

## Synthesis

```bash
scripts/yosys_synth_xc7.sh              # open-source estimate (Yosys synth_xilinx)
scripts/vivado_build.sh                 # Vivado batch: synth -> place -> route -> reports -> bitstream
scripts/vivado_build.sh ila             # same, with two ILA cores (one per clock domain)
```


<details>
<summary>RTL reference, timing assumptions and verification notes</summary>

## Design notes

| Decision | Why |
|---|---|
| Lazy, event-driven leak with a hardware-computed `β^dt` LUT | one lookup per event; `β` reconfigurable at run time (LUT rebuilt after a pipeline drain) |
| Round-toward-zero leak | `abs(V_leak) ≤ abs(V)` — the leak never pushes V away from rest, symmetric for ± potentials |
| Saturating integration | overflow can't wrap; saturations are counted (`SAT` CSR) |
| One shared 4-stage datapath + state RAM | 256 neurons for ~1 k LUTs; maps to BRAM + 2 DSP48 |
| RAW interlock instead of forwarding | same-neuron events are held ≤ 4 cycles; simple and correct by construction; worst case (every event to one neuron) is still a theoretical 20 M events/s if the design meets 100 MHz and the output stays ready |
| Valid-only sensor side, valid/ready inside | a real DVS can't be stalled: a full FIFO **drops and counts**; `cam_ready` is offered to sources that can stall |
| Whole-pipeline freeze on output backpressure | RAM/LUT read registers are enable-gated, so nothing is lost or duplicated under stalls |
| Init sweep after reset | block RAM can't be reset in one cycle; `ev_ready` stays low for 256 cycles while the FIFO buffers events |

**Fixed-point contract** (in `rtl/lif_datapath.v`, mirrored bit-exactly in
`python_reference/lif_model.py`):

| Quantity | Format | Notes |
|---|---|---|
| Membrane potential V | signed 16-bit integer | range −32768 … 32767 |
| Leak coefficient β | unsigned Q0.16 | 0 ≤ β < 1 (e.g. 0xF000 = 0.9375) |
| Decay factor D | unsigned Q1.16 (17 bit) | LUT[0] = 1.0, LUT[k] = (LUT[k−1]·β) >> 16 (truncating); dt saturates at 255 |
| Product V·D | signed 33-bit | exact, can't overflow |
| Leak | V·D / 2¹⁶ rounded toward zero | `(p + 2¹⁶−1) >>> 16` for p < 0 |
| Integrate | S = sat₁₆(V_leak + w) | saturation flagged and counted |
| Fire | spike = S ≥ threshold (signed) | equality fires |
| Reset | mode 0: V = v_reset; mode 1: V = sat(S − threshold) | |
| Stand-alone neuron accumulator | signed 20-bit, saturating | events between time steps |

![LIF trace](docs/figures/p1_lif_neuron_trace.png)
![Leak LUT](docs/figures/p1_leak_lut.png)

## Hierarchy

```
arty_neuro_top                 board top (Arty A7-35T)            rtl/arty_neuro_top.v
├── clkgen_arty                MMCME2_BASE: 100 MHz core, 50 MHz DVS   rtl/clkgen_arty.v
├── dvs_event_gen              synthetic DVS source (moving edge)  rtl/dvs_event_gen.v
└── neuro_top                  pipeline + CSR                      rtl/neuro_top.v
    ├── rst_sync ×2, cdc_sync2, cdc_pulse, cdc_handshake           rtl/cdc_primitives.v
    ├── dvs_event_rx           DVS interface (clk_dvs)             rtl/dvs_event_rx.v
    ├── async_fifo             CDC + burst buffer                  rtl/async_fifo.v
    ├── event_decoder          decode stage (clk_core)             rtl/event_decoder.v
    ├── lif_core               event-driven neuron array           rtl/lif_core.v
    │   ├── lif_leak_integrate                                     rtl/lif_datapath.v
    │   └── lif_fire                                               rtl/lif_datapath.v
    └── spike_encoder (+ sync_fifo)                                rtl/spike_encoder.v
lif_neuron                     stand-alone discrete-time neuron    rtl/lif_neuron.v
```

Simulation-only code lives in `testbench/` — including
`testbench/models/clkgen_arty_sim.v`, the behavioural MMCM replacement,
which is never synthesized.

## Ports (neuro_top)

| Port | Dir | Domain | Description |
|---|---|---|---|
| `clk_dvs`, `clk_core`, `arst_n` | in | — | DVS clock, core clock, asynchronous active-low reset (synchronized per domain) |
| `cam_valid, cam_x[7:0], cam_y[7:0], cam_pol, cam_ts[31:0]` | in | clk_dvs | DVS event bus (timestamp in µs, optional) |
| `cam_ready` | out | clk_dvs | advisory: FIFO not full and interface enabled |
| `csr_addr[7:0], csr_wdata[31:0], csr_we, csr_re, csr_rdata[31:0]` | in/out | clk_core | configuration / status bus, 1-cycle read latency |
| `out_valid, out_ready, out_data[31:0]` | out/in/out | clk_core | AER spike stream `{tick[15:0], 8'h0, neuron[7:0]}` |
| `ind_spike, ind_overflow, ind_busy` | out | clk_core | indicators for LEDs / ILA |

CSR map (full table in the `rtl/neuro_top.v` header): `CTRL, BETA,
THRESHOLD, V_RESET, W_ON, W_OFF, TICK_SHIFT`, plus the counters `EV_RX,
EV_DROP, EV_PROC, SPIKES, EV_OOR, SAT, BP_STALL, HAZ_STALL, LAT_LAST, LAT_MAX,
FIFO_HWM, STATUS` and `ID` (0x4E455552).

## Data flow

1. A sensor event is registered in `clk_dvs` and timestamped (sensor or
   local µs counter). It's pushed into the async FIFO, or dropped and counted
   when the FIFO is full or the interface is disabled.
2. The decoder pops the event, rejects out-of-range coordinates (counted),
   maps the pixel to its neuron (`(y>>3)·16 + (x>>3)`), picks the ON/OFF
   weight, and computes the leak tick (`ts >> TICK_SHIFT`).
3. `lif_core` issues the event if no older in-flight event targets the same
   neuron. S1 reads `{last_tick, V}` and the LUT; S2 multiplies; S3 applies
   leak, integrate and saturate; S4 fires, resets and writes back.
4. Spikes are packed into AER words, the ingress→spike latency is measured,
   and the words leave through a 16-deep FIFO. A full output stalls the
   pipeline, and backpressure ripples back to the sensor FIFO.

## Clocking and reset

- `clk_core` = 100 MHz and `clk_dvs` = 50 MHz, both from one MMCM on the Arty
  (`rtl/clkgen_arty.v`). They're **treated as asynchronous**, so a
  camera-supplied clock can replace `clk_dvs` with no RTL changes. Simulation
  uses an incommensurate 48.2 MHz DVS clock, and the regression also runs with
  the DVS clock *faster* than the core (137 MHz).
- Reset: one asynchronous source, asserted asynchronously and released
  synchronously per domain (`rst_sync`). Both sides of the async FIFO reset
  together — documented in `rtl/async_fifo.v`.
- CDC inventory: `docs/CDC.md`.

## Timing

- The datapath is split into 4 stages so the multiplier (a DSP48), the
  round/add/saturate chain and the compare/reset chain each get a full cycle.
  100 MHz on the Artix-7 −1L speed grade is the design target, but it's
  **unverified for this revision**. `vivado/build.tcl`
  fails on negative WNS/WHS when you do run it.
- CDC constraints (`constraints/arty_a7_35t.xdc`): `set_max_delay
  -datapath_only` between the domains plus `set_bus_skew` on the Gray
  pointers. `set_clock_groups` is deliberately not used — it would also
  discard the bus-skew requirement.
- Throughput: 1 event/cycle without hazards. With 256 neurons, random traffic
  rarely conflicts; the worst case (all events to one neuron) is 1 event per
  5 cycles. The unloaded ingress→spike latency measured in sim is
  **6 core cycles**.

## Verification

- **Bit-exact reference model** (`python_reference/lif_model.py`): neuron,
  event-driven core, decoder and LUT builder.
- **Vector-driven unit test** of `lif_neuron`: the Python model generates
  per-cycle stimulus and expected responses, and the testbench compares every
  cycle.
- **CDC unit test** of `async_fifo` at three clock ratios, with a scoreboard
  and protocol assertions: source Gray pointers change ≤ 1 bit per clock,
  synchronized pointers are monotonic past values, and the lap invariants
  hold.
- **Layered system test** (`tb_neuro_top`):
  - L0: camera event → FIFO word, or a counted drop.
  - L1: CDC integrity (popped sequence equals written sequence).
  - L2: decoder versus a reference decode.
  - L3: spikes and final state RAM versus a behavioural LIF model.
  - L4: every CSR counter versus the testbench's own counts.
- **Independent Python replay** of the RTL's consumed-event trace
  (reset-segment aware).
- **Fault injection** (`scripts/mutation_check.py`): 11 realistic bugs, each
  required to make a testbench fail.

## Tests

| Requirement | Where verified |
|---|---|
| Individual LIF behaviour, threshold crossing (incl. equality) | `tb_lif_neuron` segments `threshold_crossing`, `random_stress` |
| Leak behaviour (± potentials, round-toward-zero) | `leak_decay_positive/negative`; leak-LUT model |
| Repeated spikes (both reset modes) | `repeated_spikes_reset_to_value`, `repeated_spikes_subtract` |
| Reset behaviour | `async_reset_midrun`, `sync_clear`; system `reset_midstream` |
| Saturation / overflow handling | `saturation_positive/negative`, `accumulator_saturation` |
| Maximum event rate | system `max_rate_back_to_back` (1 event per DVS clock) |
| Reference workload 10 k ev/s | system `reference_rate_10k_ev_per_s` |
| Burst traffic + FIFO overflow (counted drops) | `burst_backpressure_overflow` (1500 events: 532 accepted, 968 dropped & counted) |
| Backpressure | `burst_backpressure_overflow`, `random_backpressure` |
| CDC assumptions | `tb_async_fifo` ×3 ratios; system test ×3 ratios; `clear_counters` (pulse CDC); `interface_disable` (level CDC latency) |
| Pipeline correctness / hazards | `same_neuron_hazard_interlock`; L1–L4 checks in every scenario |
| Run-time leak reconfiguration | `leak_reconfig_midstream` (LUT rebuild with drain) |
| Error monitoring | `out_of_range_events` (177 OOR counted) |

![Burst](docs/figures/p1_burst_overflow.png)
![Hazard](docs/figures/p1_hazard_interlock.png)

## Toolchain

| Tool | Version used | Needed for |
|---|---|---|
| Icarus Verilog | 12.0 | all simulations |
| Verilator | 5.020 | lint |
| Yosys | 0.33 | open-source Artix-7 resource estimate |
| Python | 3.13 (≥ 3.8) | reference model, vectors, checks; `matplotlib` only for figures |
| Vivado ML Standard (free for XC7A35T) | 2023.x or newer suggested | synthesis / P&R / bitstream / ILA (**not run here**) |


## FPGA bring-up

The [bring-up guide](docs/FPGA_WORKFLOW.md) covers the proposed Vivado build, USB-JTAG programming, switch settings, LEDs and ILA probes for this revision.

Board controls: `sw[1:0]` picks the event rate (1 k / 10 k / 100 k / burst),
`sw[2]` enables the generator, `sw[3]` forces output backpressure, `btn[0]`
clears the counters, and the C2 button is reset.

## Results

| Metric | Value | Source |
|---|---|---|
| Regression | 15/15 PASS | [Summary](results/regression_summary.txt) |
| LIF neuron cycles compared | 6,418 (0 mismatches) | `tb_lif_neuron` |
| System scenarios | 12 scenarios + final RAM check at each of 3 clock ratios, ~3,600 events / run | `tb_neuro_top` |
| Unloaded pipeline latency | 6 core cycles (ingress → spike) | system test, `LAT_MAX` |
| Same-neuron hazard stalls (128-event burst) | 348 cycles | `HAZ_STALL` CSR |
| Burst of 1500 events, output stalled | 532 accepted, **968 dropped and counted**, FIFO high-water 512 | system test |
| Fault injection | 11/11 mutants killed | [Fault report](results/mutation_report.txt) |
| `neuro_top` estimate (Yosys, XC7A35T) | ~1,056 LUT (5.1 %), 1,363 FF (3.3 %), 1 RAMB36 + 2 RAMB18 (4 %), 2 DSP48 (2.2 %) | `results/yosys/` |

![Utilization](docs/figures/p1_utilization.png)

These are **Yosys estimates** — Vivado numbers will differ (different mapping
and LUT combining). No Fmax is claimed.

## Known limitations

- The public revision has no archived Vivado timing or CDC reports, routed
  utilization, bitstream or ILA capture. The 100 MHz target is unconfirmed.
- `dvs_event_rx` is the logical event interface only. A real sensor needs a
  board-specific PHY or handshake front-end (a 4-phase AER REQ/ACK receiver,
  MIPI or USB).
- A neuron idle for ≥ 2¹⁶ leak ticks (~67 s at 1.024 ms/tick) aliases `dt`. A
  background refresh would remove this.
- `dt` saturates at 255 ticks. With β = 0.9375 the LUT entry is already 0, so
  the effect is exact; for β very close to 1 it's an approximation.
- Changing THRESHOLD, V_RESET or reset mode applies to in-flight events at
  S4. Change them only when the pipeline is idle (β changes are drained
  automatically).
- No refractory period and no synaptic weight memory (weights are per
  polarity).


</details>

[Engineering log](docs/ENGINEERING_LOG.md) · [Regression capture](docs/demo/regression_run.png) · MIT license
