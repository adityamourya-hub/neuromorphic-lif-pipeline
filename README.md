# Neuromorphic event-driven LIF pipeline — RTL & FPGA (Artix-7 / Arty A7-35T)

<!-- portfolio-context -->
**Research track — Compute.** Sparse, event-driven neural computation in synthesizable RTL. [Research index](https://github.com/adityamourya-hub).
<!-- /portfolio-context -->


A synthesizable, **event-driven** spiking-neural-network pipeline built out of
Leaky Integrate-and-Fire neurons. It's meant for sparse, asynchronous-style
event data from a Dynamic Vision Sensor (DVS), not dense frame-based work.
Written in Verilog-2005, checked bit-exactly against a Python model, and set
up for Vivado on the Digilent Arty A7-35T.

![Architecture](docs/figures/p1_architecture.png)

## Demo: a fresh run, start to finish

Both images below come from running this repository on a clean Ubuntu 24.04
machine (Icarus Verilog 12.0, Verilator 5.020, Yosys 0.33) on 2026-12-12. They are
**simulation results**; no Arty A7 board was connected for this capture.

**Full regression: lint, Python model, unit and system testbenches, cross-checks, synthesis (15/15 pass, ~1m45s)**

![Regression run](docs/demo/regression_run.png)

**Waveform from the LIF neuron testbench (`tb_lif_neuron.vcd`)**: with weight 300 and
threshold 1000, the membrane potential steps up each cycle, crosses threshold, emits a
spike and resets, exactly as the Python reference model predicts.

![LIF neuron waveform](docs/demo/lif_neuron_waveform.png)

Reproduce both images with `bash scripts/demo/make_demo.sh`.

<!-- Hardware slot: add a photo or short clip of the Arty A7-35T running this bitstream
     (e.g. docs/demo/arty_board.jpg) and the ILA capture from vivado/insert_ila.tcl here. -->

## What actually ran

| Item | Status | Evidence |
|---|---|---|
| Verilator `-Wall` lint (5 top levels) | PASS | `results/logs/lint.log` |
| LIF neuron vs bit-exact Python model (6,418 cycles, 14 segments) | PASS, 0 mismatches | `results/logs/tb_lif_neuron.log` |
| Async FIFO CDC test (3 clock ratios, 20 k transfers each, Gray-pointer assertions) | PASS | `results/logs/tb_async_fifo_*.log` |
| System test, 13 scenarios × 3 DVS/core clock ratios (incl. DVS faster than core) | PASS | `results/logs/tb_neuro_top_*.log` |
| Independent Python replay of the RTL event/spike trace (3 runs) | PASS, 0 state mismatches | `results/logs/python_cross_check_*.log` |
| Board-level smoke test (Arty top, synthetic DVS source) | PASS | `results/logs/tb_arty_top.log` |
| Fault injection: 11 deliberate RTL bugs | 11/11 caught | `results/mutation_report.txt` |
| Artix-7 resource estimate (Yosys `synth_xilinx`) | ran | `results/yosys/` |
| **Vivado synthesis / implementation / timing / bitstream** | **not run** — Vivado wasn't available | scripts in `vivado/` |
| **On-board deployment, ILA capture** | **not done** — no board | workflow in `docs/FPGA_WORKFLOW.md` |

Nothing here claims FPGA deployment. All results come from simulation and
open-source synthesis.

---

## The idea

Event cameras (DVS) don't send frames — they send a sparse stream of
per-pixel brightness-change events (x, y, polarity, timestamp). So a pipeline
on top of one should do work **proportional to the number of events**, absorb
bursts without silently dropping data, cross from the sensor's clock domain
safely, and implement neuron dynamics in exact, documented fixed-point math.

Scope:

- A configurable, parameterizable fixed-point LIF neuron (leak, threshold,
  reset-to-value / subtract reset, enable, saturation).
- A multi-stage valid/ready pipeline: event input → decode → buffering → LIF
  processing → spike generation → output encoding, with pipeline control,
  status and error monitoring.
- A DVS event-stream interface sized for the **10 k events/s reference
  workload**, with burst buffering and **counted** (never silent) overflow.
- Correct CDC: 2-flop synchronizers, a Gray-pointer async FIFO, and a
  req/ack handshake for multi-bit status.
- Self-checking verification against an independent Python reference model.
- Vivado-ready sources, XDC, and synth/implementation/ILA/programming scripts
  for the Arty A7-35T.

## Architecture

**Event-driven ("lazy") leak.** Between input events a neuron only decays:
`V(t1) = V(t0)·β^(t1−t0)`. The leak uses round-toward-zero, so `|V|` can never
grow without input, and a neuron can only cross threshold when an event
arrives. Evaluating neurons **only on events** is therefore *exact*, not an
approximation — no per-tick sweep over idle neurons, and the work done is
proportional to the event count. The factor `β^dt` comes from a 256-entry
decay LUT that the hardware builds from the run-time-configurable `β`.

**Time-multiplexed neuron array.** 256 neurons (16×16 receptive fields of 8×8
pixels on a 128×128 sensor) share one pipelined LIF datapath. Their
`{last_tick, V}` state lives in one block RAM.

```mermaid
flowchart LR
  subgraph DVS["clk_dvs domain"]
    CAM[DVS event bus<br/>x,y,pol,ts,valid] --> RX[dvs_event_rx<br/>timestamp · accept/drop · counters]
  end
  RX --> FIFO[[async_fifo<br/>512 × 49 b · Gray pointers]]
  subgraph CORE["clk_core domain · 100 MHz"]
    FIFO --> DEC[event_decoder<br/>bounds · pooling · weight · tick]
    DEC -->|valid/ready| LIF[lif_core<br/>S1 dt+LUT · S2 V×D · S3 leak+int · S4 fire]
    LIF --> ENC[spike_encoder<br/>AER word · latency] --> OUT[AER out<br/>valid/ready]
    LIF <--> RAM[(state RAM 256×32)]
    LIF <--> LUT[(decay LUT 256×17)]
    CSR[neuro CSR<br/>config · counters]
  end
  RX -. "cdc_handshake (stats)" .-> CSR
  CSR -. "cdc_sync2 / cdc_pulse (cfg)" .-> RX
```

## Design notes

| Decision | Why |
|---|---|
| Lazy, event-driven leak with a hardware-computed `β^dt` LUT | exact for LIF with non-positive drift; work ∝ events; `β` reconfigurable at run time (LUT rebuilt after a pipeline drain) |
| Round-toward-zero leak | `|V_leak| ≤ |V|` — the leak never pushes V away from rest, symmetric for ± potentials |
| Saturating integration | overflow can't wrap; saturations are counted (`SAT` CSR) |
| One shared 4-stage datapath + state RAM | 256 neurons for ~1 k LUTs; maps to BRAM + 2 DSP48 |
| RAW interlock instead of forwarding | same-neuron events are held ≤ 4 cycles; simple and correct by construction; worst case (every event to one neuron) is still 20 M events/s at 100 MHz — 2,000× the 10 k ev/s workload |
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
  **not timing-verified** — Vivado wasn't available. `vivado/build.tcl`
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

## Running it

```bash
# Linux (Debian/Ubuntu)
sudo apt install iverilog verilator yosys python3
# macOS (Homebrew)
brew install icarus-verilog verilator yosys python

scripts/run_regression.sh              # full regression -> results/regression_summary.txt
scripts/run_regression.sh --mutation   # + fault injection (~4 min)

# individual pieces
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

## FPGA bring-up

The full workflow is in `docs/FPGA_WORKFLOW.md`: build, program over USB-JTAG
(`vivado/program.tcl`), set the switches, read the LEDs and use the ILA.

Board controls: `sw[1:0]` picks the event rate (1 k / 10 k / 100 k / burst),
`sw[2]` enables the generator, `sw[3]` forces output backpressure, `btn[0]`
clears the counters, and the C2 button is reset.

## Results

| Metric | Value | Source |
|---|---|---|
| Regression | 15/15 PASS | `results/regression_summary.txt` |
| LIF neuron cycles compared | 6,418 (0 mismatches) | `tb_lif_neuron` |
| System scenarios | 13 × 3 clock ratios, ~3,600 events / run | `tb_neuro_top` |
| Unloaded pipeline latency | 6 core cycles (ingress → spike) | system test, `LAT_MAX` |
| Same-neuron hazard stalls (128-event burst) | 348 cycles | `HAZ_STALL` CSR |
| Burst of 1500 events, output stalled | 532 accepted, **968 dropped and counted**, FIFO high-water 512 | system test |
| Fault injection | 11/11 mutants killed | `results/mutation_report.txt` |
| `neuro_top` estimate (Yosys, XC7A35T) | ~1,056 LUT (5.1 %), 1,363 FF (3.3 %), 1 RAMB36 + 2 RAMB18 (4 %), 2 DSP48 (2.2 %) | `results/yosys/` |

![Utilization](docs/figures/p1_utilization.png)

These are **Yosys estimates** — Vivado numbers will differ (different mapping
and LUT combining). No Fmax is claimed.

## Known limitations

- No Vivado run: Fmax, the final utilization, the CDC report and the bitstream
  are unverified. No board deployment, no ILA capture.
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

## Future work

- Run Vivado, close timing at 100 MHz (or report the real Fmax), deploy on
  the board, capture ILA traces.
- A UART or Ethernet host link to stream AER spikes and counters off-board.
- A per-synapse weight RAM (learned receptive fields), refractory periods,
  a multi-layer network.
- Forwarding of the S4 result to S1 to remove same-neuron stalls.
- An AER 4-phase handshake front-end for a real DVS (e.g. DAVIS346).
- Formal CDC and property checks (SymbiYosys) on `async_fifo` and
  `cdc_handshake`.

---

Engineering log (bugs found and decisions taken): `docs/ENGINEERING_LOG.md`.
License: MIT.
