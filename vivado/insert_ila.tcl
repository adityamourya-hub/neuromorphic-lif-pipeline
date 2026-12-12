# =============================================================================
# insert_ila.tcl -- Insert two Integrated Logic Analyzer cores post-synthesis.
# Sourced by build.tcl (argument "ila") with the synthesized design open.
#
#   u_ila_dvs  (clk_dvs) : synthetic camera bus   gen_valid, gen_x, gen_y, gen_pol
#   u_ila_core (clk_core): AER output + CSR poll   out_valid, out_data, csr_rdata
#
# One ILA per clock domain: probing a net with the clock of another domain
# would itself be an unsynchronized crossing and give misleading captures.
# The probed nets carry (* mark_debug = "true" *) in rtl/arty_neuro_top.v.
# =============================================================================
array set probe_count {}
proc add_probe {ila pattern} {
    global probe_count
    set nets [get_nets $pattern]
    if {[llength $nets] == 0} { puts "WARNING: no nets match '$pattern'"; return }
    if {![info exists probe_count($ila)]} { set probe_count($ila) 0 }
    if {$probe_count($ila) > 0} { create_debug_port $ila probe }   ;# probe0 exists already
    set port [get_debug_ports $ila/probe$probe_count($ila)]
    set_property port_width [llength $nets] $port
    connect_debug_port $port $nets
    incr probe_count($ila)
}

proc make_ila {name clk_net depth} {
    create_debug_core $name ila
    set_property C_DATA_DEPTH          $depth [get_debug_cores $name]
    set_property C_TRIGIN_EN           false  [get_debug_cores $name]
    set_property C_TRIGOUT_EN          false  [get_debug_cores $name]
    set_property C_ADV_TRIGGER         true   [get_debug_cores $name]
    set_property C_INPUT_PIPE_STAGES   1      [get_debug_cores $name]
    set_property ALL_PROBE_SAME_MU     true   [get_debug_cores $name]
    set_property port_width 1 [get_debug_ports $name/clk]
    connect_debug_port $name/clk [get_nets $clk_net]
}

make_ila u_ila_dvs  clk_dvs  4096
add_probe u_ila_dvs {gen_valid}
add_probe u_ila_dvs {gen_x[*]}
add_probe u_ila_dvs {gen_y[*]}
add_probe u_ila_dvs {gen_pol}

make_ila u_ila_core clk_core 4096
add_probe u_ila_core {out_valid}
add_probe u_ila_core {out_data[*]}
add_probe u_ila_core {csr_rdata[*]}

implement_debug_core
puts "ILA cores inserted: u_ila_dvs (clk_dvs), u_ila_core (clk_core)"
