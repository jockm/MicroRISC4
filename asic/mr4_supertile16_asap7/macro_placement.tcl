# ==============================================================================
# FILE: asic/mr4_supertile16_asap7/macro_placement.tcl
# Deterministic 4x4 Grid Placement of 16x `mr4_mesh_tile_256` (96 x 215 um)
# inside `mr4_supertile_4x4` CORE_AREA (8 8 512 992)
# ==============================================================================

set xs {24 144 264 384}
set ys {744 504 264 24}

for {set ty 0} {$ty < 4} {incr ty} {
  for {set tx 0} {$tx < 4} {incr tx} {
    set px [lindex $xs $tx]
    set py [lindex $ys $ty]
    place_macro -macro_name "u_tile_${tx}_${ty}" -location [list $px $py] -orientation R0
  }
}
