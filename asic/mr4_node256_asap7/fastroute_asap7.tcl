# ==============================================================================
# FILE: asic/mr4_node256_asap7/fastroute_asap7.tcl
# Top-level FastRoute layer range for 256-Core `mr4_node256_top` (7 nm ASAP7)
#
# Unlocks M8 (Horizontal) and M9 (Vertical) above Level-1 `mr4_supertile_4x4`
# M1-M7 obstructions with 0.0 adjustment on M8-M9 so coarse upper-metal GCells
# aren't artificially rounded down to 0 capacity next to M8 PDN stripes.
# ==============================================================================

set_global_routing_layer_adjustment M2-M7 0.25
set_global_routing_layer_adjustment M8-M9 0.0
set_routing_layers -signal M2-M9 -clock M3-M9
