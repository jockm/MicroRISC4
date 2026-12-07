# ==============================================================================
# FILE: asic/mr4_node256_asap7/macro_placement.tcl
# Deterministic 4x4 Grid Placement of 16x `mr4_supertile_4x4` (520 x 1000 um)
# inside `mr4_node256_top` CORE_AREA (16 16 2184 4144) — 9.15 mm^2 die
# ==============================================================================

set xs {24 568 1112 1656}
set ys {3128 2096 1064 32}

for {set sy 0} {$sy < 4} {incr sy} {
  for {set sx 0} {$sx < 4} {incr sx} {
    set px [lindex $xs $sx]
    set py [lindex $ys $sy]
    place_macro -macro_name "u_st_${sx}_${sy}" -location [list $px $py] -orientation R0
  }
}
