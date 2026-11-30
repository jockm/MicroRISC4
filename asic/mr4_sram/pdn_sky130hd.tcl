# ==============================================================================
# FILE: asic/mr4_sram/pdn_sky130hd.tcl
# Power Distribution Network for SkyWater 130 nm HD + OpenRAM 2KB SRAM Macro
# Connects global VDD/VSS grid to standard cells (VPWR/VGND) AND OpenRAM macro
# power pins (vccd1/vssd1 on met4).
# ==============================================================================

add_global_connection -net {VDD} -inst_pattern {.*} -pin_pattern {^VDD$} -power
add_global_connection -net {VDD} -inst_pattern {.*} -pin_pattern {^VDDPE$}
add_global_connection -net {VDD} -inst_pattern {.*} -pin_pattern {^VDDCE$}
add_global_connection -net {VDD} -inst_pattern {.*} -pin_pattern {^VPWR$} -power
add_global_connection -net {VDD} -inst_pattern {.*} -pin_pattern {^VPB$}
add_global_connection -net {VDD} -inst_pattern {.*} -pin_pattern {^vccd1$} -power

add_global_connection -net {VSS} -inst_pattern {.*} -pin_pattern {^VSS$} -ground
add_global_connection -net {VSS} -inst_pattern {.*} -pin_pattern {^VSSE$}
add_global_connection -net {VSS} -inst_pattern {.*} -pin_pattern {^VGND$} -ground
add_global_connection -net {VSS} -inst_pattern {.*} -pin_pattern {^VNB$}
add_global_connection -net {VSS} -inst_pattern {.*} -pin_pattern {^vssd1$} -ground

set_voltage_domain -name {CORE} -power {VDD} -ground {VSS}

define_pdn_grid -name {grid} -voltage_domains {CORE}
add_pdn_stripe -grid {grid} -layer {met1} -width {0.48} -pitch {5.44} -offset {0} -followpins
add_pdn_stripe -grid {grid} -layer {met4} -width {1.60} -pitch {50.0} -offset {13.57}
add_pdn_stripe -grid {grid} -layer {met5} -width {1.60} -pitch {50.0} -offset {13.57}
add_pdn_connect -grid {grid} -layers {met1 met4}
add_pdn_connect -grid {grid} -layers {met4 met5}

# Connect OpenRAM SRAM macro met4 power rings (vccd1/vssd1) up to met5 stripes
define_pdn_grid -macro -default -name {sram_macro} -voltage_domains {CORE} -halo {2.0 2.0}
add_pdn_connect -grid {sram_macro} -layers {met4 met5}
