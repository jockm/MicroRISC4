# ==============================================================================
# FILE: asic/mr4_supertile16_asap7/io_constraints.tcl
# 4-Lane Directional Cardinal Perimeter Pins for `mr4_supertile_4x4` (Track M.3)
# ==============================================================================

proc _st_dir_pins {dir} {
  set pins {}
  for {set k 0} {$k < 4} {incr k} {
    lappend pins \
      ${dir}${k}_in_valid \
      ${dir}${k}_in_type \
      ${dir}${k}_out_ready \
      ${dir}${k}_in_ready \
      ${dir}${k}_out_valid \
      ${dir}${k}_out_type
    for {set i 0} {$i < 8} {incr i} {
      lappend pins "${dir}${k}_in_src\[$i\]"
      lappend pins "${dir}${k}_in_dst\[$i\]"
      lappend pins "${dir}${k}_out_src\[$i\]"
      lappend pins "${dir}${k}_out_dst\[$i\]"
    }
    for {set i 0} {$i < 16} {incr i} {
      lappend pins "${dir}${k}_in_payload\[$i\]"
      lappend pins "${dir}${k}_out_payload\[$i\]"
    }
  }
  return $pins
}

proc _st_bw_pins {dir io} {
  set pins {}
  for {set k 0} {$k < 4} {incr k} {
    lappend pins bw_${dir}${k}_${io}_valid
    for {set i 0} {$i < 16} {incr i} {
      lappend pins "bw_${dir}${k}_${io}_data\[$i\]"
    }
  }
  return $pins
}

set_io_pin_constraint -pin_names [concat [_st_dir_pins n] [_st_bw_pins n in]]  -region top:*
set_io_pin_constraint -pin_names [concat [_st_dir_pins s] [_st_bw_pins s out]] -region bottom:*
set_io_pin_constraint -pin_names [concat [_st_dir_pins e] [_st_bw_pins e out]] -region right:*
set_io_pin_constraint -pin_names [concat [_st_dir_pins w] [_st_bw_pins w in]]  -region left:*
