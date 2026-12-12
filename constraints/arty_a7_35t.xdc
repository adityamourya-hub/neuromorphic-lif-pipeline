## =============================================================================
## arty_a7_35t.xdc -- Constraints for arty_neuro_top on Digilent Arty A7-35T
## Device: xc7a35ticsg324-1L
##
## Pin assignments transcribed from Digilent "Arty-A7-35-Master.xdc".
## VERIFY against the master XDC for your board revision before programming.
## STATUS: written for Vivado; NOT executed in this repository (no Vivado here).
## =============================================================================

## ---------------------------------------------------------------- clock
set_property -dict { PACKAGE_PIN E3  IOSTANDARD LVCMOS33 } [get_ports { CLK100MHZ }]
create_clock -name sys_clk_pin -period 10.000 -waveform {0 5} [get_ports { CLK100MHZ }]
## MMCM outputs (clk_core 100 MHz, clk_dvs 50 MHz) are derived automatically.

## ---------------------------------------------------------------- reset / switches / buttons
set_property -dict { PACKAGE_PIN C2  IOSTANDARD LVCMOS33 } [get_ports { ck_rst }]
set_property -dict { PACKAGE_PIN A8  IOSTANDARD LVCMOS33 } [get_ports { sw[0] }]
set_property -dict { PACKAGE_PIN C11 IOSTANDARD LVCMOS33 } [get_ports { sw[1] }]
set_property -dict { PACKAGE_PIN C10 IOSTANDARD LVCMOS33 } [get_ports { sw[2] }]
set_property -dict { PACKAGE_PIN A10 IOSTANDARD LVCMOS33 } [get_ports { sw[3] }]
set_property -dict { PACKAGE_PIN D9  IOSTANDARD LVCMOS33 } [get_ports { btn[0] }]
set_property -dict { PACKAGE_PIN C9  IOSTANDARD LVCMOS33 } [get_ports { btn[1] }]
set_property -dict { PACKAGE_PIN B9  IOSTANDARD LVCMOS33 } [get_ports { btn[2] }]
set_property -dict { PACKAGE_PIN B8  IOSTANDARD LVCMOS33 } [get_ports { btn[3] }]

## ---------------------------------------------------------------- LEDs
set_property -dict { PACKAGE_PIN H5  IOSTANDARD LVCMOS33 } [get_ports { led[0] }]
set_property -dict { PACKAGE_PIN J5  IOSTANDARD LVCMOS33 } [get_ports { led[1] }]
set_property -dict { PACKAGE_PIN T9  IOSTANDARD LVCMOS33 } [get_ports { led[2] }]
set_property -dict { PACKAGE_PIN T10 IOSTANDARD LVCMOS33 } [get_ports { led[3] }]
set_property -dict { PACKAGE_PIN F6  IOSTANDARD LVCMOS33 } [get_ports { led0_g }]
set_property -dict { PACKAGE_PIN G3  IOSTANDARD LVCMOS33 } [get_ports { led1_r }]

## ---------------------------------------------------------------- asynchronous I/O
## Human-speed inputs pass through cdc_sync2 / rst_sync; indicators are static.
set_false_path -from [get_ports { ck_rst sw[*] btn[*] }]
set_false_path -to   [get_ports { led[*] led0_g led1_r }]

## ---------------------------------------------------------------- CDC (clk_core <-> clk_dvs)
## Both clocks come from one MMCM but the design treats them as ASYNCHRONOUS.
## set_clock_groups is deliberately NOT used: it would also remove the bus-skew
## requirement on the Gray-coded FIFO pointers. Instead every crossing is
## bounded with -datapath_only max delays and the Gray buses get set_bus_skew.
set clk_core [get_clocks -of_objects [get_pins u_clk/u_mmcm/CLKOUT0]]
set clk_dvs  [get_clocks -of_objects [get_pins u_clk/u_mmcm/CLKOUT1]]

## All inter-domain paths land on ASYNC_REG synchronizers, on handshake-held
## data, or on the FIFO RAM read port. Bound them by the faster clock period.
set_max_delay -datapath_only -from $clk_dvs  -to $clk_core 10.000
set_max_delay -datapath_only -from $clk_core -to $clk_dvs  10.000

## Gray-coded FIFO pointers: skew between bits must stay below one period of the
## faster (source or destination) clock so a synchronizer only ever samples a
## value the source actually held.
set_bus_skew -from [get_cells -hier -filter {NAME =~ *u_fifo/wptr_reg*}] \
             -to   [get_cells -hier -filter {NAME =~ *u_fifo/u_sync_w2r/sr_reg*}] 5.000
set_bus_skew -from [get_cells -hier -filter {NAME =~ *u_fifo/rptr_reg*}] \
             -to   [get_cells -hier -filter {NAME =~ *u_fifo/u_sync_r2w/sr_reg*}] 5.000

## Handshake-synchronized statistics bus: data held stable >= 2 destination
## cycles before it is sampled; bound it to one destination period.
set_max_delay -datapath_only \
    -from [get_cells -hier -filter {NAME =~ *u_stat_cdc/src_data_q_reg*}] \
    -to   [get_cells -hier -filter {NAME =~ *u_stat_cdc/dst_data_reg*}] 10.000

## ---------------------------------------------------------------- configuration
set_property CFGBVS VCCO        [current_design]
set_property CONFIG_VOLTAGE 3.3 [current_design]
set_property BITSTREAM.GENERAL.COMPRESS TRUE      [current_design]
set_property BITSTREAM.CONFIG.SPI_BUSWIDTH 4      [current_design]
set_property CONFIG_MODE SPIx4                    [current_design]
