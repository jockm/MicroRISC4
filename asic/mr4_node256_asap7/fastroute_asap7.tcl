# ==============================================================================
# FILE: asic/mr4_node256_asap7/fastroute_asap7.tcl
# Top-level FastRoute layer range for 256-Core `mr4_node256_top` (7 nm ASAP7)
#
# Unlocks M8 (Horizontal) and M9 (Vertical) above Level-1 `mr4_supertile_4x4`
# M1-M7 obstructions so global routing can cross supertile boundaries cleanly
# even when resuming Stage 5 from an existing `4_cts.odb` checkpoint.
# ==============================================================================

set_global_routing_layer_adjustment M2-M9 0.25
set_routing_layers -signal M2-M9 -clock M3-M9
