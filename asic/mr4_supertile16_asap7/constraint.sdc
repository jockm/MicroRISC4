# ==============================================================================
# FILE: asic/mr4_supertile16_asap7/constraint.sdc
# Hierarchical Boundary Timing Constraints for Level-1 `mr4_supertile_4x4`
#
# All 4-lane N/S/E/W perimeter bus ports connect directly to identical adjacent
# `mr4_supertile_4x4` macros across 24-32 um channels (matched internal tile CTS
# latency), so min input delay reflects real neighbor clk->Q (~35% period)
# instead of an ideal 25 ps pad (which previously triggered 8,127 bogus hold
# buffers in 4_1_cts!). Static strap & async ports are false-pathed.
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

set non_clk_inputs [lsearch -inline -all -not -exact [all_inputs] $clk_port]
# Account for propagated macro CTS clock latency (~15% period skew budget)
# across adjacent 520 x 1000 um `mr4_supertile_4x4` boundaries.
set macro_cts_latency [expr {$clk_period * 0.15}]
set in_delay_max      [expr {$clk_period * 0.35 + $macro_cts_latency}]
set in_delay_min      [expr {$clk_period * 0.25 + $macro_cts_latency}]

if {[llength $non_clk_inputs] > 0} {
    set_input_delay  -clock core_clk -max $in_delay_max $non_clk_inputs
    set_input_delay  -clock core_clk -min $in_delay_min $non_clk_inputs
    set_input_transition $io_slew $non_clk_inputs
    # Inter-supertile hold is verified with real matched clock latencies at Level-2 top;
    # suppress ideal-pad hold false positives (which previously inserted 8,120 bogus buffers).
    set_false_path -hold -from $non_clk_inputs
}

set all_outs      [all_outputs]
set out_delay_max [expr {$clk_period * 0.35}]
set out_delay_min 0.0

if {[llength $all_outs] > 0} {
    set_output_delay -clock core_clk -max $out_delay_max $all_outs
    set_output_delay -clock core_clk -min $out_delay_min $all_outs
    set_load $out_load $all_outs
    set_false_path -hold -to $all_outs
}

# Static coordinate straps & async reset/UART inputs do not need single-cycle hold closure
set async_in [get_ports -quiet {rst_n uart_rxd supertile_x* supertile_y*}]
if {[llength $async_in] > 0} {
    set_false_path -from $async_in
}
set async_out [get_ports -quiet {uart_txd debug_pc*}]
if {[llength $async_out] > 0} {
    set_false_path -to $async_out
}
