# =============================================================================
# build.tcl -- Vivado non-project batch flow for arty_neuro_top (Arty A7-35T)
#
#   vivado -mode batch -source vivado/build.tcl                 (from the project root)
#   vivado -mode batch -source vivado/build.tcl -tclargs ila    (also insert ILA cores)
#
# Outputs (vivado/out/): post_synth.dcp, post_route.dcp, *.rpt, arty_neuro_top.bit,
#                        arty_neuro_top.ltx (when ILA inserted)
# STATUS: provided for reproduction; NOT executed here (Vivado not available).
# =============================================================================
set part    xc7a35ticsg324-1L
set top     arty_neuro_top
set outdir  vivado/out
set use_ila [expr {[llength $argv] > 0 && [lindex $argv 0] eq "ila"}]
file mkdir $outdir

source vivado/sources.tcl          ;# defines $rtl_sources
read_verilog $rtl_sources
read_xdc     constraints/arty_a7_35t.xdc

# ------------------------------------------------------------- synthesis
synth_design -top $top -part $part -flatten_hierarchy rebuilt
write_checkpoint -force $outdir/post_synth.dcp
report_utilization    -file $outdir/post_synth_utilization.rpt
report_timing_summary -file $outdir/post_synth_timing.rpt

if {$use_ila} { source vivado/insert_ila.tcl }

# ------------------------------------------------------- implementation
opt_design
place_design
phys_opt_design
route_design
write_checkpoint -force $outdir/post_route.dcp

# -------------------------------------------------------------- reports
report_utilization        -file $outdir/post_route_utilization.rpt
report_utilization -hierarchical -file $outdir/post_route_utilization_hier.rpt
report_timing_summary -max_paths 20 -report_unconstrained -file $outdir/post_route_timing.rpt
report_clock_interaction  -file $outdir/clock_interaction.rpt
report_cdc -details       -file $outdir/cdc.rpt
report_methodology        -file $outdir/methodology.rpt
report_power              -file $outdir/power.rpt
report_drc                -file $outdir/drc.rpt

# Fail loudly on timing violations instead of producing a broken bitstream.
set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
set whs [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -hold]]
puts "TIMING: WNS=$wns ns  WHS=$whs ns"
if {$wns < 0 || $whs < 0} { error "Timing not met (WNS=$wns, WHS=$whs)" }

# ------------------------------------------------------------- bitstream
write_bitstream -force $outdir/$top.bit
if {$use_ila} { write_debug_probes -force $outdir/$top.ltx }
puts "BUILD COMPLETE: $outdir/$top.bit"
