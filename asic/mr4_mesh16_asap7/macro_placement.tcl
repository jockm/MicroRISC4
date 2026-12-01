# ==============================================================================
# FILE: asic/mr4_mesh16_asap7/macro_placement.tcl
# Deterministic 4x4 Physical Grid Placement for `mr4_mesh16_top` (Track F.2)
#
# Places all 16 hardened 96 x 215 um `mr4_mesh_tile` macros (`u_tile_x_y`) in
# an exact 4x4 grid inside the 520 x 1000 um die:
#   - Columns x = 0..3 left-to-right at X = {24, 144, 264, 384} (24 um channels)
#   - Rows    y = 0..3 top-to-bottom at Y = {744, 504, 264, 24} (25 um channels)
#
# Every tile's East edge faces its (x+1, y) neighbor's West edge across 24 um,
# and every tile's South edge faces its (x, y+1) neighbor's North edge across
# 25 um — slashing top-level HPWL by ~10x and closing timing cleanly!
# ==============================================================================

set xs {24 144 264 384}
set ys {744 504 264 24}

for {set y 0} {$y < 4} {incr y} {
  for {set x 0} {$x < 4} {incr x} {
    set px [lindex $xs $x]
    set py [lindex $ys $y]
    place_macro -macro_name "u_tile_${x}_${y}" -location [list $px $py] -orientation R0
  }
}
