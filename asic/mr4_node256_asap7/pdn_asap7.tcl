# ==============================================================================
# FILE: asic/mr4_node256_asap7/pdn_asap7.tcl
# Level-2 Chip PDN for 256-Core `mr4_node256_top` (M8 supertiles -> M9 top grid)
# ==============================================================================

add_global_connection -net {VDD} -inst_pattern {.*} -pin_pattern {^VDD$} -power
add_global_connection -net {VSS} -inst_pattern {.*} -pin_pattern {^VSS$} -ground

global_connect

set_voltage_domain -name {CORE} -power {VDD} -ground {VSS}

define_pdn_grid -name {grid} -voltage_domains {CORE} -pins {M9}
add_pdn_stripe -grid {grid} -layer {M1} -width {0.018} -pitch {0.540} -offset {0} -followpins
add_pdn_stripe -grid {grid} -layer {M2} -width {0.018} -pitch {0.540} -offset {0} -followpins
add_pdn_stripe -grid {grid} -layer {M7} -width {0.416} -pitch {24.0}  -offset {6.0}
add_pdn_stripe -grid {grid} -layer {M8} -width {0.360} -pitch {24.0}  -offset {6.0}
add_pdn_stripe -grid {grid} -layer {M9} -width {0.400} -pitch {32.0}  -offset {8.0}
add_pdn_connect -grid {grid} -layers {M1 M2}
add_pdn_connect -grid {grid} -layers {M2 M7}
add_pdn_connect -grid {grid} -layers {M7 M8}
add_pdn_connect -grid {grid} -layers {M8 M9}

# Hierarchical mr4_supertile_4x4 macro connections (exposed supertile M8 -> chip M9)
define_pdn_grid -name {supertile_macro} -voltage_domains {CORE} -macro -default -halo {2.0 2.0}
add_pdn_connect -grid {supertile_macro} -layers {M8 M9}
