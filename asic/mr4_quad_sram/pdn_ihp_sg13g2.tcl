# ==============================================================================
# FILE: asic/mr4_quad_sram/pdn_ihp_sg13g2.tcl
# Chip-Level Hierarchical PDN for 4-Tile `mr4_quad_top` on IHP SG13G2 (130 nm)
#
# Child `mr4_tile` macros route signals on Metal2-Metal5 and expose TopMetal1
# (V) VDD/VSS power pins (with TopMetal2 100% obstruction-free). This chip-level
# PDN adds TopMetal1/TopMetal2 core rings + TopMetal2 (H) power stripes across
# the full die and drops TopVia2 vias directly onto every tile's TopMetal1 pins.
# ==============================================================================

add_global_connection -net {VDD} -inst_pattern {.*} -pin_pattern {^VDD$} -power
add_global_connection -net {VDD} -inst_pattern {.*} -pin_pattern {^VDDPE$}
add_global_connection -net {VDD} -inst_pattern {.*} -pin_pattern {^VDDCE$}
add_global_connection -net {VSS} -inst_pattern {.*} -pin_pattern {^VSS$} -ground
add_global_connection -net {VSS} -inst_pattern {.*} -pin_pattern {^VSSE$}

global_connect

set_voltage_domain -name {CORE} -power {VDD} -ground {VSS}

# Top-level standard-cell grid (for the 2 reset-sync FFs + top buffers)
define_pdn_grid -name {grid} -voltage_domains {CORE} -pins {TopMetal2}
add_pdn_ring -grid {grid} -layers {TopMetal1 TopMetal2} -widths {8.0} -spacings {4.0} -core_offsets {6.0}
add_pdn_stripe -grid {grid} -layer {Metal1} -width {0.44} -pitch {7.56} -offset {0} -followpins -extend_to_core_ring
add_pdn_stripe -grid {grid} -layer {Metal5} -width {2.20} -pitch {100.0} -offset {20.0} -extend_to_core_ring
add_pdn_stripe -grid {grid} -layer {TopMetal1} -width {3.00} -pitch {100.0} -offset {20.0} -extend_to_core_ring
add_pdn_stripe -grid {grid} -layer {TopMetal2} -width {4.00} -pitch {80.0} -offset {20.0} -extend_to_core_ring
add_pdn_connect -grid {grid} -layers {Metal1 Metal5}
add_pdn_connect -grid {grid} -layers {Metal5 TopMetal1}
add_pdn_connect -grid {grid} -layers {TopMetal1 TopMetal2}

# Hierarchical mr4_tile macro connections (exposed tile TopMetal1 -> chip TopMetal2)
define_pdn_grid -name {tile_macro} -voltage_domains {CORE} -macro -default -halo {2.0 2.0}
add_pdn_connect -grid {tile_macro} -layers {TopMetal1 TopMetal2}
