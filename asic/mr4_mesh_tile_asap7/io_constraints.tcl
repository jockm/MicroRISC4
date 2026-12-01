# ==============================================================================
# FILE: asic/mr4_mesh_tile_asap7/io_constraints.tcl
# Directional N/S/E/W Edge Pin Constraints for `mr4_mesh_tile` (Track F.2)
#
# Pins North ports on the top edge, South ports on the bottom edge, East ports
# on the right edge, and West ports on the left edge so adjacent tiles in the
# 4x4 `mr4_mesh16_top` grid connect straight across ~24 um routing channels!
# ==============================================================================

proc _mr4_dir_pins {dir} {
  set pins [list \
    ${dir}_in_valid \
    ${dir}_in_type \
    ${dir}_out_ready \
    ${dir}_in_ready \
    ${dir}_out_valid \
    ${dir}_out_type \
  ]
  for {set i 0} {$i < 4} {incr i} {
    lappend pins "${dir}_in_src\[$i\]"
    lappend pins "${dir}_in_dst\[$i\]"
    lappend pins "${dir}_out_src\[$i\]"
    lappend pins "${dir}_out_dst\[$i\]"
  }
  for {set i 0} {$i < 16} {incr i} {
    lappend pins "${dir}_in_payload\[$i\]"
    lappend pins "${dir}_out_payload\[$i\]"
  }
  return $pins
}

set_io_pin_constraint -pin_names [_mr4_dir_pins n] -region top:*
set_io_pin_constraint -pin_names [_mr4_dir_pins s] -region bottom:*
set_io_pin_constraint -pin_names [_mr4_dir_pins e] -region right:*
set_io_pin_constraint -pin_names [_mr4_dir_pins w] -region left:*
