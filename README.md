# neuromorphic-lif-pipeline

An event-driven array of 256 leaky integrate-and-fire neurons in Verilog. It accepts dynamic vision sensor events in one clock domain, crosses them into a core domain through an asynchronous FIFO, updates only the addressed neuron and emits a 32-bit address-event word for each spike.

Status: the RTL in this repository is verified in simulation against a bit-exact Python model. Vivado timing closure and board operation of this revision are open. An earlier laboratory version ran on an Arty A7-35T with simulated camera events (Advanced CASP Research Lab, NSUT, 2024 to 2025). Its build is not archived here and cannot be tied to a commit.

![Pipeline](docs/figures/p1_architecture.png)

## Operation

A 128 x 128 sensor is pooled into 8 x 8 pixel patches, one neuron per patch: `n = (y >> 3) * 16 + (x >> 3)`. For each event the core computes, in signed 16-bit arithmetic:

    V = sat16(trunc(V * beta^dt) + w)        w = W_ON or W_OFF by polarity
    if V >= threshold: spike, V = v_reset    or V - threshold in subtract mode

`dt` is the number of leak ticks since the neuron's last event. `beta^dt` comes from a 256-entry table that the hardware rebuilds when BETA is written. Idle neurons cost no cycles. Because the leak rounds toward zero, `|V|` never grows without input, so no crossing is missed between events when the threshold is positive. The tabulated decay can differ in rounding from a leak applied tick by tick.

The core is a four-stage pipeline around one shared multiplier:

- An event for a neuron that is still in flight waits at issue until the older update has been written back. Independent events issue one per clock. Events for the same neuron issue one per five clocks.
- Output backpressure freezes the whole pipeline. No event or spike is lost inside it.
- The sensor side cannot be stalled. When the 512-entry FIFO is full, events are dropped and counted.
- After reset, state RAM is cleared over 256 cycles while the FIFO buffers events.

Output word: `{tick[15:0], 8'h00, neuron[7:0]}`. An all-zero word is a valid spike.

Configuration, counters and status are on a 32-bit register bus in the core domain. The map is in the header of [`rtl/neuro_top.v`](rtl/neuro_top.v), and the arithmetic contract is in [`rtl/lif_datapath.v`](rtl/lif_datapath.v). Clock-domain crossings are inventoried in [docs/CDC.md](docs/CDC.md).

## Build and test

    sudo apt install iverilog verilator yosys python3
    scripts/run_regression.sh                # about 2 minutes on two cores
    scripts/run_regression.sh --mutation     # adds fault injection

The regression rewrites `results/`. Tested with Icarus Verilog 12, Verilator 5.020 and Yosys 0.33.

| Check | Result |
|---|---|
| Single neuron against the Python model | 6,418 cycles, 0 mismatches |
| Asynchronous FIFO | Pass at three clock ratios |
| System test, 13 scenarios | Pass with event clocks of 20.74, 13.1 and 7.3 ns and a 10 ns core clock |
| Python replay of the events the core consumed | Final state matches at each ratio |
| Arty wrapper with a behavioural MMCM | Pass |
| Injected defects | 11 of 11 detected (archived run) |

In the system test each RTL trace holds 18 fewer spikes than the model, because reset is asserted while spikes are in flight. The checker requires the emitted sequence to be a prefix of the model's before each reset and identical after the last one.

Unloaded latency from event issue to spike output is 6 core cycles. In a burst of 1,500 events against a stalled output, 532 were accepted and 968 dropped and counted.

Yosys estimate for `neuro_top` on XC7A35T: 1,056 LUTs, 1,363 flip-flops, 2 RAMB36 equivalents and 2 DSP48E1. The 100 MHz core target is unconfirmed.

## Replaying a recording

The model runs without the RTL toolchain and needs only Python 3.8 or newer:

    python3 -m python_reference.replay_csv examples/two_patches.csv
    python3 -m python_reference.replay_csv recording.csv --origin 32 16 --threshold 1024 > spikes.csv

Input is CSV with the header `ts_us,x,y,pol`, nondecreasing integer microseconds and polarity 0 or 1. Spikes go to stdout and counters to stderr.

To compare with `neuro_top`, set CTRL to 0x05 (enabled, sensor timestamps) before sending events and check that EV_DROP is zero. The reset default uses local time. The model has no FIFO and never drops events.

## FPGA build

    scripts/yosys_synth_xc7.sh       # resource estimate
    scripts/vivado_build.sh          # Vivado, not yet run on this revision

[docs/FPGA_WORKFLOW.md](docs/FPGA_WORKFLOW.md) describes the intended bring-up.

## Limitations

- `dvs_event_rx` is a synchronous logical interface. A physical sensor needs its own receiver.
- A neuron idle for 65,536 ticks or more (about 67 s at the default tick) aliases `dt` and may keep stale charge.
- `dt` saturates at 255 ticks. This is exact for the default beta of 0.9375, whose table has reached zero by then, and approximate for beta close to 1.
- A neuron emits at most one spike per input event. In subtract mode, residual potential above the threshold is not re-evaluated until the next event.
- THRESHOLD, V_RESET and the reset mode apply immediately to events in flight. Change them only when the pipeline is empty.
- No synaptic weights beyond the two polarity values, no refractory period and no connections between neurons.

## License

MIT. See [LICENSE](LICENSE).
