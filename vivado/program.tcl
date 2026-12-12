# =============================================================================
# program.tcl -- Program the Arty A7-35T over USB-JTAG (volatile, SRAM config)
#   vivado -mode batch -source vivado/program.tcl
# Optional flash programming (persistent): see docs/FPGA_WORKFLOW.md.
# STATUS: provided for reproduction; NOT executed (no board / Vivado here).
# =============================================================================
set bit vivado/out/arty_neuro_top.bit
set ltx vivado/out/arty_neuro_top.ltx
open_hw_manager
connect_hw_server -allow_non_jtag
open_hw_target
set dev [lindex [get_hw_devices xc7a35t*] 0]
current_hw_device $dev
refresh_hw_device -update_hw_probes false $dev
set_property PROGRAM.FILE $bit $dev
if {[file exists $ltx]} { set_property PROBES.FILE $ltx $dev; set_property FULL_PROBES.FILE $ltx $dev }
program_hw_devices $dev
refresh_hw_device $dev
puts "Programmed $dev with $bit"
close_hw_target
disconnect_hw_server
close_hw_manager
