# ==============================================================================
# FILE: asic/mr4_tile_sram/pdn_ihp_sg13g2.tcl
# Tile-Level PDN for Hardened `mr4_tile` on IHP SG13G2 (130 nm)
#
# Stops cleanly at TopMetal1 (exposing TopMetal1 VDD/VSS macro pins) and leaves
# TopMetal2 100% clear so parent `mr4_quad_top` can drop TopMetal2 -> TopMetal1
# vias cleanly onto all 4 instantiated tiles without any DRC/OBS conflicts.
# ==============================================================================

add_global_connection -net {VDD} -inst_pattern {.*} -pin_pattern {^VDD$} -power
add_global_connection -net {VDD} -inst_pattern {.*} -pin_pattern {^VDDPE$}
add_global_connection -net {VDD} -inst_pattern {.*} -pin_pattern {^VDDCE$}
add_global_connection -net {VDD} -inst_pattern {.*} -pin_pattern {^VDDARRAY$} -power
add_global_connection -net {VSS} -inst_pattern {.*} -pin_pattern {^VSS$} -ground
add_global_connection -net {VSS} -inst_pattern {.*} -pin_pattern {^VSSE$}
add_global_connection -net {VSS} -inst_pattern {.*} -pin_pattern {^VSSARRAY$} -ground

global_connect

set_voltage_domain -name {CORE} -power {VDD} -ground {VSS}

# Tile standard-cell grid: Metal1 followpins -> Metal5 (H) -> TopMetal1 (V, pins)
define_pdn_grid -name {grid} -voltage_domains {CORE} -pins {TopMetal1}
add_pdn_ring -grid {grid} -layers {Metal5 TopMetal1} -widths {5.0} -spacings {2.0} -core_offsets {4.5}
add_pdn_stripe -grid {grid} -layer {Metal1} -width {0.44} -pitch {7.56} -offset {0} -followpins -extend_to_core_ring
add_pdn_stripe -grid {grid} -layer {Metal5} -width {2.20} -pitch {75.6} -offset {13.6} -extend_to_core_ring
add_pdn_stripe -grid {grid} -layer {TopMetal1} -width {2.20} -pitch {75.6} -offset {13.6} -extend_to_core_ring
add_pdn_connect -grid {grid} -layers {Metal1 Metal5}
add_pdn_connect -grid {grid} -layers {Metal5 TopMetal1}

# Internal RM_IHPSG13_1P_* SRAM macros: Metal4 power pins -> Metal5 -> TopMetal1
define_pdn_grid -name {sram_macro} -voltage_domains {CORE} -macro -default -halo {2.0 2.0}
add_pdn_connect -grid {sram_macro} -layers {Metal4 Metal5}
add_pdn_connect -grid {sram_macro} -layers {Metal5 TopMetal1}
