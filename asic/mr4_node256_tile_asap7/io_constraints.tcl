# ==============================================================================
# FILE: asic/mr4_node256_tile_asap7/io_constraints.tcl
# Directional N/S/E/W + Boot Wave Edge Pin Constraints for `mr4_mesh_tile_256`
# ==============================================================================

proc _mr4_dir_pins_8b {dir} {
  set pins [list \
    ${dir}_in_valid \
    ${dir}_in_type \
    ${dir}_out_ready \
    ${dir}_in_ready \
    ${dir}_out_valid \
    ${dir}_out_type \
  ]
  for {set i 0} {$i < 8} {incr i} {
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

proc _mr4_bw_pins {prefix} {
  set pins [list ${prefix}_valid]
  for {set i 0} {$i < 16} {incr i} {
    lappend pins "${prefix}_data\[$i\]"
  }
  return $pins
}

set_io_pin_constraint -pin_names [concat [_mr4_dir_pins_8b n] [_mr4_bw_pins bw_n_in]]  -region top:*
set_io_pin_constraint -pin_names [concat [_mr4_dir_pins_8b s] [_mr4_bw_pins bw_s_out]] -region bottom:*
set_io_pin_constraint -pin_names [concat [_mr4_dir_pins_8b e] [_mr4_bw_pins bw_e_out]] -region right:*
set_io_pin_constraint -pin_names [concat [_mr4_dir_pins_8b w] [_mr4_bw_pins bw_w_in]]  -region left:*
