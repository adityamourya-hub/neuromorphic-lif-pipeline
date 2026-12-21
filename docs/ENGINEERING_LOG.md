# Engineering log — neuromorphic LIF pipeline

Chronological record of decisions, bugs, corrections and validation. Each
entry says what was observed, the root cause, the fix, and how it was
confirmed.

## Decisions

| # | Decision | Reason |
|---|---|---|
| D1 | Event-driven ("lazy") leak with a hardware-built `β^dt` LUT, not a per-tick sweep of all neurons | with round-toward-zero leak and no bias current a neuron can only cross threshold on an input event, so lazy evaluation is exact and the work done is proportional to the number of events |
| D2 | Time-multiplexed 256-neuron array with one 4-stage datapath | ~1 k LUTs instead of 256 parallel neurons; maps onto BRAM + 2 DSP48 |
| D3 | RAW interlock (hold issue ≤ 4 cycles) instead of S4→S1 forwarding | simple and correct by construction; the worst-case 20 M ev/s is 2,000× the 10 k ev/s workload |
| D4 | Sensor side valid-only; full FIFO → drop **and count** | a DVS can't be stalled; the requirement is "no silent drops" |
| D5 | `set_max_delay -datapath_only` + `set_bus_skew` instead of `set_clock_groups` | clock groups would also remove the Gray-pointer skew requirement |
| D6 | Behavioural MMCM model moved from `rtl/` to `testbench/models/` | strict separation of synthesizable and simulation-only code |

## Bugs and corrections

| # | Found by | What happened | Root cause | Fix / confirmation |
|---|---|---|---|---|
| R1 | design review, before first sim | a `β` write arriving during a LUT rebuild would be ignored | the FSM only checked the load pulse in IDLE | sticky `lut_pend` flag; covered by `leak_reconfig_midstream` (two writes) |
| R2 | Yosys | "Replacing memory with list of registers" in `cdc_sync2` | synchronizer coded as a register array | rewritten as a flat shift register; FIFO test re-run, PASS |
| T1 | `tb_async_fifo` | ~1,000 "synchronized pointer changed > 1 bit" assertion failures when the write clock was faster | **testbench bug** — that property is false for a Gray FIFO; the pointer can advance several codes between destination samples | replaced with the real safety properties (source ≤ 1 bit/clock, monotonic synchronized values, lap invariants); 3 ratios PASS |
| T2 | review of `tb_neuro_top` | the model could rebuild its LUT one cycle *after* the first post-rebuild event was issued (same-edge race between two `always` blocks) | rebuild detected on the falling edge of `lut_busy` | detection moved to the last build cycle (`lut_k == 255`), when issue is impossible |
| T3 | review | DVS-side timestamp check read the core-domain `r_use_sts` | wrong clock domain in the checker | uses the synchronized `dvs_cfg[1]` |
| T4 | Python cross-check | spike #1393 mismatch — Python expected spikes the RTL never emitted | spikes in flight at reset are **legitimately discarded**; the checker didn't model reset | reset marker written to both logs; each reset segment must be a prefix of the model's list, and the final segment must match exactly |
| T5 | `interface_disable` (one seed) | 21 drops instead of 20 after re-enable | CTRL.enable takes 2–3 `clk_dvs` cycles to cross; the first event arrived inside that window and was refused **and counted** (correct) | the test now waits 4 DVS cycles, as software would; the latency is documented in `docs/CDC.md` |
| T6 | scenario review | the max-rate scenario produced no spikes, so it tested less than intended | 400 random events over 256 neurons are too sparse | restricted to 64 neurons with 75 % ON events; now 30 spikes |
| L1 | Verilator 5.020 | `lint_off -match` rejected | this version requires `-file` together with `-match` | waiver file uses `-file "*" -match ...`; each waiver is commented |
| L2 | Yosys | ILA-only debug nets were optimized away in the board top | Yosys does not honour `mark_debug` | added `keep` (honoured by both Yosys and Vivado) on the probe nets |
| F1 | figure review | architecture-diagram labels overlapped and a waveform showed X stubs | layout; `$dumpoff` writes X | re-routed; the waveform renderer clips at the first X sample |

## Public RTL verification

- Regression 15/15 PASS (`results/regression_summary.txt`).
- Fault injection: 11/11 mutants killed (rounding, threshold compare,
  saturation, FIFO full and push gating, hazard interlock, LUT saturation,
  backpressure, bounds check, drop counter, reset mode).
- The [board wrapper simulation](../results/logs/tb_arty_top.log) uses a behavioural clock model. Vivado implementation, timing, `report_cdc` and an on-board capture remain open for the public revision. The [earlier lab run](../README.md#lab-work-and-public-rtl) is separate.
