# FPGA workflow — Digilent Arty A7-35T (XC7A35TICSG324-1L)

This guide targets the [public board wrapper](../rtl/arty_neuro_top.v).
The earlier [lab run](../README.md#lab-work-and-public-rtl) used simulated
camera input. The Vivado steps below still need validation against this
revision. No routed timing report or board capture is included.

## What the simulation checks

![The simulated generator feeds the FIFO and LIF core. Blocking the spike output produces 36 counted drops.](arty-smoke-test.svg)

The [testbench](../testbench/tb_arty_top.v) substitutes a
[behavioural clock model](../testbench/models/clkgen_arty_sim.v) for the
FPGA clock manager. It uses a 20.74 ns event clock and a 10 ns core clock.
The build targets 20 ns and 10 ns respectively.

1. With `sw = 0110`, the synthetic source is enabled at its nominal 100 k events/s setting. The test checks event processing and spike activity for 4 ms.
2. A pulse on `btn[0]` clears the counters. The test sets `sw[3]`, which drives `out_ready` low after synchronization.
3. After 8 ms, the test checks that the drop count is nonzero and `led[1]` is high. The [saved log](../results/logs/tb_arty_top.log) contains both snapshots.

## Recording a board run

Record the commit SHA, Vivado version, board revision and switch settings.
Keep the routed timing, utilization and CDC reports with the bitstream
identifier. Capture the generator and spike output in the ILA, including
the interval with backpressure. State whether the input came from the
on-chip generator or an external interface. The standard wrapper uses the
[on-chip generator](../rtl/dvs_event_gen.v).

## 1. Prerequisites

- Vivado ML Standard Edition (free; supports the XC7A35T). Linux or Windows;
  on macOS use a Linux VM.
- Digilent board files (optional — the project uses the part number directly)
  and cable drivers (`<vivado>/data/xicom/cable_drivers/lin64/install_script/install_drivers`).
- Arty A7-35T connected over micro-USB (JTAG + UART).

## 2. Build

```bash
source /tools/Xilinx/Vivado/<ver>/settings64.sh
scripts/vivado_build.sh          # or: vivado -mode batch -source vivado/build.tcl
scripts/vivado_build.sh ila      # with ILA cores
```

Outputs in `vivado/out/`: `post_synth_utilization.rpt`,
`post_route_utilization.rpt`, `post_route_timing.rpt`,
`clock_interaction.rpt`, `cdc.rpt`, `methodology.rpt`, `power.rpt`,
`drc.rpt`, `arty_neuro_top.bit` (+ `.ltx` with ILA).

The script **aborts on negative setup or hold slack**, so a failing design
never produces a bitstream.

Check after the build:

1. `post_route_timing.rpt`: WNS ≥ 0 and WHS ≥ 0 for `clk_core` (10 ns) and
   `clk_dvs` (20 ns).
2. `cdc.rpt`: every crossing reported as synchronized (ASYNC_REG chains,
   Gray bus with bus-skew met). ⚠
3. `clock_interaction.rpt`: inter-clock paths appear as "max delay datapath
   only", not "timed (unsafe)". ⚠
4. Utilization versus the Yosys estimate in `results/yosys/` (expect
   differences of tens of percent in LUT count).

## 3. Program (volatile)

```bash
vivado -mode batch -source vivado/program.tcl
```

Persistent (QSPI flash): `write_cfgmem -format mcs -size 16 -interface
SPIx4 -loadbit "up 0x0 vivado/out/arty_neuro_top.bit" -file
vivado/out/arty_neuro_top.mcs`, then program the flash part from Hardware
Manager. Arty A7 rev. E uses s25fl128sxxxxxx0-spi-x1_x2_x4 — check your
board revision. ⚠

## 4. Operate

| Control | Function |
|---|---|
| `sw[2]` | enable the synthetic DVS generator |
| `sw[1:0]` | rate: 00 ≈ 1 k ev/s, 01 ≈ 10 k ev/s (reference), 10 ≈ 100 k ev/s, 11 = bursts of 1024 events every 10 ms |
| `sw[3]` | force AER output backpressure (fills the FIFO, demonstrates counted drops) |
| `btn[0]` | clear all counters (CSR write) |
| `ck_rst` (C2) | global reset |

| Indicator | Meaning |
|---|---|
| `led[0]` | spike activity (stretched) |
| `led[1]` | overflow sticky (events were dropped and counted) |
| `led[2]` | init sweep / LUT rebuild busy |
| `led[3]` | heartbeat (core clock alive) |
| `led0_g` | generator activity |
| `led1_r` | MMCM not locked |

In simulation the spike indicator asserts during the first 4 ms. Holding
`sw[3]` high blocks the output until the input FIFO fills and events begin
to drop. Check the sticky overflow indicator on `led[1]`.

## 5. ILA debug

`vivado/insert_ila.tcl` creates **one ILA per clock domain**, because probing
a net with a foreign clock would itself be an unsynchronized crossing:

- `u_ila_dvs` (clk_dvs): `gen_valid`, `gen_x`, `gen_y`, `gen_pol`. Trigger on
  `gen_valid` to capture the event stream.
- `u_ila_core` (clk_core): `out_valid`, `out_data[31:0]` (AER words), and
  `csr_rdata[31:0]`. The board top polls the counter CSRs 0x20–0x5C
  round-robin, so every counter value passes through `csr_rdata`.

Suggested captures:

1. Reference workload: trigger on `out_valid`, decode `out_data[7:0]`
   (neuron) and `[31:16]` (tick).
2. Overflow: set `sw[3]=1`, trigger on `csr_rdata` while the poll address is
   0x24 (EV_DROP), and confirm the drop counter increments.
3. Burst: `sw[1:0]=11`, trigger on `gen_valid` rising, and watch 1024
   back-to-back events.

## 6. Physical camera

This design does **not** contain a camera driver. To use a real DVS (for
example a DAVIS346 over its parallel AER port on a Pmod connector), add a
board-specific front-end: an AER REQ/ACK 4-phase receiver with its own
synchronizers, or a USB/MIPI bridge. It has to feed
`cam_valid/x/y/pol/ts` synchronously to `clk_dvs`, honouring `cam_ready` if
the sensor can be stalled.
