# Synthesizable RTL for arty_neuro_top (no testbench / simulation models here).
set rtl_sources [list \
    rtl/cdc_primitives.v \
    rtl/async_fifo.v \
    rtl/lif_datapath.v \
    rtl/lif_core.v \
    rtl/dvs_event_rx.v \
    rtl/event_decoder.v \
    rtl/spike_encoder.v \
    rtl/neuro_top.v \
    rtl/dvs_event_gen.v \
    rtl/clkgen_arty.v \
    rtl/arty_neuro_top.v \
]
