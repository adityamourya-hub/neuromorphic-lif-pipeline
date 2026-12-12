# Clock-domain crossing (CDC) and reset design

## Clock domains

| Domain | Frequency | Source (Arty) | Logic |
|---|---|---|---|
| `clk_dvs` | 50 MHz (sim: 48.2 / 137 / 76 MHz) | MMCM CLKOUT1 | `dvs_event_rx`, FIFO write side, synthetic generator |
| `clk_core` | 100 MHz | MMCM CLKOUT0 | decoder, `lif_core`, encoder, CSR, FIFO read side |

Both clocks come from one oscillator on the Arty, but **no phase
relationship is assumed**. Correctness relies only on the structures below,
so a camera-supplied clock works without RTL changes.

## Crossing inventory

| # | Signal(s) | Direction | Type | Mechanism | Constraint |
|---|---|---|---|---|---|
| 1 | event words (49 b) | dvs → core | multi-bit data stream | `async_fifo` (Gray pointers, 2-flop pointer synchronizers) | `set_max_delay -datapath_only 10`, `set_bus_skew 5` on pointers |
| 2 | `{overflow, hwm, dropped, accepted}` (75 b) | dvs → core | multi-bit status snapshot | `cdc_handshake` (toggle req/ack; data held stable until ack) | `set_max_delay -datapath_only 10` on `src_data_q → dst_data` |
| 3 | `cfg_enable`, `cfg_use_sensor_ts` | core → dvs | quasi-static level | `cdc_sync2` (2 flops, `ASYNC_REG`) | max_delay 10 |
| 4 | clear-counters pulse | core → dvs | single event | `cdc_pulse` (toggle + 2-flop + edge detect) | max_delay 10 |
| 5 | `arst_n` (button & MMCM lock) | async → both | reset | `rst_sync` per domain (async assert, sync release) | false path from the port |
| 6 | switches, buttons | async → both | human-speed levels | `cdc_sync2` | false path from the ports |
| 7 | generator-activity LED | dvs → core | level (pulse-stretched first) | `cdc_sync2` | max_delay 10 |

## Why a 2-flop synchronizer isn't enough for a bus

Each bit resolves metastability on its own and sees different routing skew.
When several bits change in the same cycle, the destination can catch a mix
of old and new bits: `0111 → 1000` can be sampled as `1111` or `0000` —
values that never existed. Safe multi-bit crossings therefore use one of
three techniques:

- **Gray coding**, when the value changes by at most one bit per source clock
  (the FIFO pointers). The synchronizer can then only catch the old or the
  new value.
- **A handshake** (`cdc_handshake`): the bus is held stable while a single
  synchronized control bit qualifies it.
- **An asynchronous FIFO**, which is the general data-stream solution.

## Async FIFO correctness argument

- `full` is computed in the write domain against the synchronized (lagging)
  read pointer, so it can only be *pessimistic*: it releases late and the
  FIFO can never overflow.
- `empty` is computed in the read domain against the lagging write pointer,
  so it's pessimistic too, and the FIFO can never underflow.
- The registered (block-RAM) read uses look-ahead addressing. A word is
  consumed only after `rempty` falls, which is ≥ 2 `rclk` edges after it was
  written, so the read register always holds settled data.
- Verified by `tb_async_fifo` at 3 clock ratios with assertions:
  - each source Gray pointer changes ≤ 1 bit per source clock;
  - synchronized pointers only move forward through values the source
    actually held;
  - `0 ≤ wbin − bin(rptr_wq) ≤ DEPTH` and `0 ≤ bin(wptr_rq) − rbin ≤ DEPTH`.

## Reset domains

- One asynchronous reset source; each domain releases it synchronously.
- Both sides of the FIFO reset together. Resetting only one side while the
  other runs would corrupt the pointer relationship — the RTL documents this.
- After reset, `lif_core` sweeps its state RAM (256 cycles) and rebuilds the
  leak LUT (256 cycles) with `ev_ready` low. Events arriving meanwhile wait
  in the FIFO.
- The mid-stream reset is verified in the system test (`reset_midstream`):
  counters clear, the init sweep restarts, in-flight spikes are discarded and
  traffic resumes correctly.

## Documented CDC latencies

- A CTRL.enable change reaches the DVS side after 2–3 `clk_dvs` cycles. The
  system test waits for this before relying on the new value. An event that
  arrives inside that window is still handled consistently: it's refused
  **and counted**.
- The status counters in the core domain lag the DVS domain by one handshake
  round trip (about 6–10 cycles).
- Pulses into `cdc_pulse` must be ≥ 3 destination cycles apart (CSR writes
  are far slower).

## Not done

No formal CDC sign-off: Vivado `report_cdc` is scripted in
`vivado/build.tcl` but hasn't been run, and no structural CDC tool was used.
Next step: run `report_cdc`, and add a SymbiYosys proof of the FIFO
invariants.
