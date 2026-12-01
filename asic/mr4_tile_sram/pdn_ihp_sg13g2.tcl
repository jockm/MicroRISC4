# ==============================================================================
# FILE: asic/mr4_tile_sram/pdn_ihp_sg13g2.tcl
# Tile-Level PDN for Hardened `mr4_tile` on IHP SG13G2 (130 nm)
#
# Layer directions on ihp-sg13g2:
#   Metal1 (H), Metal4 (V), Metal5 (H), TopMetal1 (V), TopMetal2 (H)
#
# Core grid uses Metal1 (H) -> TopMetal1 (V) with a Metal5/TopMetal1 core ring
# (no interior Metal5 stripes over stdcells, avoiding stacked-via blockage).
# TopMetal1 is exposed as tile macro power pins, leaving TopMetal2 100% clear
# for parent `mr4_quad_top` chip-level horizontal TopMetal2 power straps!
# ==============================================================================

add_global_connection -net {VDD} -inst_pattern {.*} -pin_pattern {^VDD($|!|PE$|CE$|ARRAY!?$)} -power
add_global_connection -net {VSS} -inst_pattern {.*} -pin_pattern {^VSS($|!|E$|ARRAY!?$)} -ground

global_connect

set_voltage_domain -name {CORE} -power {VDD} -ground {VSS}

# Standard-cell grid: Metal1 (H) followpins -> TopMetal1 (V, exposed pins)
define_pdn_grid -name {grid} -voltage_domains {CORE} -pins {TopMetal1}
add_pdn_ring -grid {grid} -layers {Metal5 TopMetal1} -widths {5.0} -spacings {2.0} -core_offsets {4.5}
add_pdn_stripe -grid {grid} -layer {Metal1} -width {0.44} -pitch {7.56} -offset {0} -followpins -extend_to_core_ring
add_pdn_stripe -grid {grid} -layer {TopMetal1} -width {2.20} -pitch {75.6} -offset {13.6} -extend_to_core_ring
add_pdn_connect -grid {grid} -layers {Metal1 TopMetal1}
add_pdn_connect -grid {grid} -layers {Metal5 TopMetal1}

# Internal RM_IHPSG13_1P_* SRAM macros: horizontal Metal5 straps strictly over
# the macro bridge vertical Metal4 SRAM pins to vertical TopMetal1 tile straps.
define_pdn_grid -name {sram_macro} -voltage_domains {CORE} -macro -default -halo {2.0 2.0}
add_pdn_stripe -grid {sram_macro} -layer {Metal5} -width {2.20} -pitch {40.0} -offset {10.0}
add_pdn_connect -grid {sram_macro} -layers {Metal4 Metal5}
add_pdn_connect -grid {sram_macro} -layers {Metal5 TopMetal1}
