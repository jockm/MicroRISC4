# ==============================================================================
# FILE: asic/mr4_node256_asap7/pdn_asap7.tcl
# Level-2 Chip PDN for 256-Core `mr4_node256_top` (M8 supertiles -> M9 top grid)
#
# Uses coarse heavy top-level trunks (160 um pitch, 2-3 um wide) over the
# 9.15 mm^2 die — each 520 x 1000 um supertile already has a dense 16 um M8
# internal grid, so 160 um top trunks deliver 3-4 heavy M8/M9 rails per
# supertile while cutting M2->M7 stacked-via count by ~7x (< 3 GB RAM).
# ==============================================================================

add_global_connection -net {VDD} -inst_pattern {.*} -pin_pattern {^VDD$} -power
add_global_connection -net {VSS} -inst_pattern {.*} -pin_pattern {^VSS$} -ground

global_connect

set_voltage_domain -name {CORE} -power {VDD} -ground {VSS}

# Balanced top-level PDN trunks: M7 stays at 160 um pitch to avoid blocking
# signal drop-downs into supertiles; M8/M9 default to 80 um pitch (`signoff`,
# 2x denser than Phase 5's 160 um) at max legal widths (2.0 um M7/M8, 3.0 um M9).
# Track 7.6: set `PDN_PROFILE=psm_lite` to use a 160 um M8/M9 mesh (~4x fewer
# IR-solve nodes) so OpenROAD PSM completes cleanly under 16-24 GB Docker RAM.
set pdn_profile [expr {[info exists ::env(PDN_PROFILE)] ? $::env(PDN_PROFILE) : "signoff"}]
set m8_m9_pitch [expr {$pdn_profile eq "psm_lite" ? 160.0 : 80.0}]

define_pdn_grid -name {grid} -voltage_domains {CORE} -pins {M9}
add_pdn_stripe -grid {grid} -layer {M1} -width {0.018} -pitch {0.540} -offset {0} -followpins
add_pdn_stripe -grid {grid} -layer {M2} -width {0.018} -pitch {0.540} -offset {0} -followpins
add_pdn_stripe -grid {grid} -layer {M7} -width {2.000} -pitch {160.0} -offset {20.0}
add_pdn_stripe -grid {grid} -layer {M8} -width {2.000} -pitch $m8_m9_pitch -offset {20.0}
add_pdn_stripe -grid {grid} -layer {M9} -width {3.000} -pitch $m8_m9_pitch -offset {20.0}
add_pdn_connect -grid {grid} -layers {M1 M2}
add_pdn_connect -grid {grid} -layers {M2 M7}
add_pdn_connect -grid {grid} -layers {M7 M8}
add_pdn_connect -grid {grid} -layers {M8 M9}

# Hierarchical mr4_supertile_4x4 macro connections (exposed supertile M8 -> chip M9)
define_pdn_grid -name {supertile_macro} -voltage_domains {CORE} -macro -default -halo {2.0 2.0}
add_pdn_connect -grid {supertile_macro} -layers {M8 M9}
