# ==============================================================================
# FILE: asic/mr4_quad_asap7/pdn_asap7.tcl
# Chip-Level Hierarchical PDN for 4-Tile `mr4_quad_top` on 7 nm ASAP7
#
# Child `mr4_tile` macros route on M1-M6 and expose M6 (H) power pins, leaving
# M7 (V) and M8 (H) obstruction-free. Top-level PDN adds M7/M8 straps and drops
# V6 vias cleanly onto every tile macro's M6 power straps.
# ==============================================================================

add_global_connection -net {VDD} -inst_pattern {.*} -pin_pattern {^VDD$} -power
add_global_connection -net {VSS} -inst_pattern {.*} -pin_pattern {^VSS$} -ground

global_connect

set_voltage_domain -name {CORE} -power {VDD} -ground {VSS}

# Top-level standard-cell grid (M1 -> M2 -> M5 -> M6 -> M7 -> M8)
define_pdn_grid -name {grid} -voltage_domains {CORE} -pins {M8}
add_pdn_stripe -grid {grid} -layer {M1} -width {0.018} -pitch {0.540} -offset {0} -followpins
add_pdn_stripe -grid {grid} -layer {M2} -width {0.018} -pitch {0.540} -offset {0} -followpins
add_pdn_stripe -grid {grid} -layer {M5} -width {0.120} -pitch {10.0}  -offset {2.0}
add_pdn_stripe -grid {grid} -layer {M6} -width {0.288} -pitch {12.0}  -offset {2.0}
add_pdn_stripe -grid {grid} -layer {M7} -width {0.400} -pitch {16.0}  -offset {4.0}
add_pdn_stripe -grid {grid} -layer {M8} -width {0.400} -pitch {16.0}  -offset {4.0}
add_pdn_connect -grid {grid} -layers {M1 M2}
add_pdn_connect -grid {grid} -layers {M2 M5}
add_pdn_connect -grid {grid} -layers {M5 M6}
add_pdn_connect -grid {grid} -layers {M6 M7}
add_pdn_connect -grid {grid} -layers {M7 M8}

# Hierarchical mr4_tile macro connections (exposed tile M6 -> chip M7 -> M8)
define_pdn_grid -name {tile_macro} -voltage_domains {CORE} -macro -default -halo {1.0 1.0}
add_pdn_connect -grid {tile_macro} -layers {M6 M7}
add_pdn_connect -grid {tile_macro} -layers {M7 M8}
