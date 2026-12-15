# ==============================================================================
# FILE: asic/mr4_fakeram/constraint.sdc
# High-Frequency Timing Constraints for 45 nm & 7 nm FakeRAM Builds (Track G.1)
# ==============================================================================

set current_platform "nangate45"
if {[info exists ::env(PLATFORM)]} {
    set current_platform $::env(PLATFORM)
}

if {$current_platform eq "asap7"} {
    set clk_period            [expr {[info exists ::env(CLOCK_PERIOD)] ? $::env(CLOCK_PERIOD) : 350.0}]
    set clk_uncertainty_setup [expr {min(25.0, $clk_period * 0.04)}]
    set clk_uncertainty_hold  10.0
    set clk_slew              [expr {min(25.0, $clk_period * 0.05)}]
    set io_slew               [expr {min(25.0, $clk_period * 0.05)}]
    set out_load              5.0
} else {
    set clk_period            [expr {[info exists ::env(CLOCK_PERIOD)] ? $::env(CLOCK_PERIOD) : 1.0}]
    set clk_uncertainty_setup [expr {min(0.05, $clk_period * 0.04)}]
    set clk_uncertainty_hold  0.02
    set clk_slew              0.04
    set io_slew               0.05
    set out_load              5.0
}

set clk_port [get_ports "clk"]
create_clock -name core_clk -period $clk_period $clk_port
set_clock_uncertainty -setup $clk_uncertainty_setup [get_clocks core_clk]
set_clock_uncertainty -hold  $clk_uncertainty_hold  [get_clocks core_clk]
set_clock_transition         $clk_slew              [get_clocks core_clk]

# Optional decoupled multi-cycle SRAM clock (Track I.3: SRAM_DIV = 2 | 3 | 4)
set sram_div [expr {[info exists ::env(SRAM_DIV)] ? int($::env(SRAM_DIV)) : 1}]
if {$sram_div > 1} {
    set sram_clk_pins [get_pins -quiet {*u_sram/clk *u_sram/A_CLK}]
    if {[llength $sram_clk_pins] > 0} {
        set sram_clk_nets [get_nets -quiet -of_objects $sram_clk_pins]
        set sram_clk_drv  [get_pins -quiet {*sram_clk_q*/Q *sram_clk_q*/QN}]
        if {[llength $sram_clk_drv] == 0} {
            set sram_clk_drv [get_pins -quiet -of_objects $sram_clk_nets -filter "direction == output"]
        }
        if {[llength $sram_clk_drv] == 0} {
            set sram_clk_drv $sram_clk_pins
        }
        if {$sram_div == 2} {
            set sram_edges {3 5 7}
        } elseif {$sram_div == 3} {
            set sram_edges {3 7 9}
        } else {
            set sram_edges {5 9 13}
        }
        # Attach generated clock directly to the sequential sram_clk_q FF pin
        # (/Q on IHP/Nangate45, /QN on ASAP7 DFFHQN) with ZERO set_dont_touch:
        #   - FF pin is never deleted by repair_timing/repair_clock_inverters (no STA-0565)
        #   - No cell dont_touch (no CTS-0137)
        #   - No net dont_touch (no ODB-0372 in repair_clock_inverters)
        #   - Not on macro input pin (no RSZ-2006 / ORD-2057)
        create_generated_clock -name sram_clk -source $clk_port -edges $sram_edges $sram_clk_drv
        set_clock_uncertainty -setup $clk_uncertainty_setup [get_clocks sram_clk]
        set_clock_uncertainty -hold  $clk_uncertainty_hold  [get_clocks sram_clk]
        set_multicycle_path -setup $sram_div             -from [get_clocks sram_clk] -to [get_clocks core_clk]
        set_multicycle_path -hold  [expr {$sram_div - 1}] -from [get_clocks sram_clk] -to [get_clocks core_clk]
        if {$sram_div == 4} {
            set_multicycle_path -setup 2 -start -from [get_clocks core_clk] -to [get_clocks sram_clk]
            set_multicycle_path -hold  1 -start -from [get_clocks core_clk] -to [get_clocks sram_clk]
        }
    }
}

# Asynchronous reset input enters a 2-FF synchronizer (`rst_sync_0 -> rst_sync_1`)
set rst_ports      [get_ports -quiet "rst_n"]
set non_clk_inputs [lsearch -inline -all -not -exact [all_inputs] $clk_port]
if {[llength $rst_ports] > 0} {
    set non_clk_inputs [lsearch -inline -all -not -exact $non_clk_inputs $rst_ports]
    set_false_path -from $rst_ports
}
set in_delay_max   [expr {$clk_period * 0.20}]
set in_delay_min   [expr {$clk_period * 0.05}]

if {[llength $non_clk_inputs] > 0} {
    set_input_delay  -clock core_clk -max $in_delay_max $non_clk_inputs
    set_input_delay  -clock core_clk -min $in_delay_min $non_clk_inputs
    set_input_transition $io_slew $non_clk_inputs
}

set all_outs      [all_outputs]
set out_delay_max [expr {$clk_period * 0.20}]
set out_delay_min [expr {$clk_period * 0.05}]

if {[llength $all_outs] > 0} {
    set_output_delay -clock core_clk -max $out_delay_max $all_outs
    set_output_delay -clock core_clk -min $out_delay_min $all_outs
    set_load $out_load $all_outs
}
