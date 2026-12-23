# ==============================================================================
# FILE: asic/mr4_node256_asap7/constraint.sdc
# Top-Level Timing Constraints for Level-2 256-Core `mr4_node256_top` (9.15 mm^2)
# ==============================================================================

set clk_period            [expr {[info exists ::env(CLOCK_PERIOD)] ? $::env(CLOCK_PERIOD) : 500.0}]
set clk_uncertainty_setup [expr {min(25.0, $clk_period * 0.04)}]
set clk_uncertainty_hold  10.0
set clk_slew              [expr {min(25.0, $clk_period * 0.05)}]
set io_slew               [expr {min(25.0, $clk_period * 0.05)}]
set out_load              5.0

set clk_port [get_ports "clk"]
create_clock -name core_clk -period $clk_period $clk_port
set_clock_uncertainty -setup $clk_uncertainty_setup [get_clocks core_clk]
set_clock_uncertainty -hold  $clk_uncertainty_hold  [get_clocks core_clk]
set_clock_transition         $clk_slew              [get_clocks core_clk]

# Track 7.6: Matched-latency Level-2 H-tree clock budget & inter-supertile STA.
# When Level-1 `mr4_supertile_4x4` abstracts are characterized with
# `write_timing_model`, internal CTS latency (~768.6 ps) is baked into macro
# clk->Q / setup arcs, which can cause Level-2 STA to double-count internal
# tree delay on top of L2 skew. Enable `L2_HTREE_BUDGET=1` to bound the true
# inter-supertile wire path (9.46 ps measured) against a balanced H-tree budget.
set l2_htree_budget [expr {[info exists ::env(L2_HTREE_BUDGET)] ? $::env(L2_HTREE_BUDGET) : 0}]
if {$l2_htree_budget == 1} {
    set l2_htree_skew [expr {[info exists ::env(L2_HTREE_SKEW_PS)] ? $::env(L2_HTREE_SKEW_PS) : 50.0}]
    set l2_hop_max    [expr {[info exists ::env(L2_MAX_HOP_DELAY_PS)] ? $::env(L2_MAX_HOP_DELAY_PS) : 150.0}]
    set_clock_uncertainty -setup [expr {$clk_uncertainty_setup + $l2_htree_skew}] [get_clocks core_clk]
    set st_outs [get_pins -quiet -of_objects [get_cells -quiet -hier u_st_*] -filter "direction == out && name !~ *clk*"]
    set st_ins  [get_pins -quiet -of_objects [get_cells -quiet -hier u_st_*] -filter "direction == in  && name !~ *clk*"]
    if {[llength $st_outs] > 0 && [llength $st_ins] > 0} {
        set_max_delay $l2_hop_max -datapath_only -from $st_outs -to $st_ins
    }
}

set non_clk_inputs [lsearch -inline -all -not -exact [all_inputs] $clk_port]
if {[llength $non_clk_inputs] > 0} {
    set_input_delay  -clock core_clk -max [expr {$clk_period * 0.25}] $non_clk_inputs
    set_input_delay  -clock core_clk -min [expr {$clk_period * 0.15}] $non_clk_inputs
    set_input_transition $io_slew $non_clk_inputs
}

set all_outs [all_outputs]
if {[llength $all_outs] > 0} {
    set_output_delay -clock core_clk -max [expr {$clk_period * 0.25}] $all_outs
    set_output_delay -clock core_clk -min 0.0 $all_outs
    set_load $out_load $all_outs
}

# Async reset & slow UART/debug pins
set async_in [get_ports -quiet {rst_n uart_rxd}]
if {[llength $async_in] > 0} {
    set_false_path -from $async_in
}
set async_out [get_ports -quiet {uart_txd debug_pc*}]
if {[llength $async_out] > 0} {
    set_false_path -to $async_out
}
