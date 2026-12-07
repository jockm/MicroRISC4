# ==============================================================================
# FILE: asic/mr4_supertile16_asap7/macro_placement.tcl
# Deterministic 4x4 Grid Placement of 16x `mr4_mesh_tile_256` (96 x 215 um)
# inside `mr4_supertile_4x4` CORE_AREA (8 8 512 992)
# ==============================================================================

place_macro -macro_name u_tile_0_0 -location {24 744} -orientation R0
place_macro -macro_name u_tile_1_0 -location {144 744} -orientation R0
place_macro -macro_name u_tile_2_0 -location {264 744} -orientation R0
place_macro -macro_name u_tile_3_0 -location {384 744} -orientation R0

place_macro -macro_name u_tile_0_1 -location {24 504} -orientation R0
place_macro -macro_name u_tile_1_1 -location {144 504} -orientation R0
place_macro -macro_name u_tile_2_1 -location {264 504} -orientation R0
place_macro -macro_name u_tile_3_1 -location {384 504} -orientation R0

place_macro -macro_name u_tile_0_2 -location {24 264} -orientation R0
place_macro -macro_name u_tile_1_2 -location {144 264} -orientation R0
place_macro -macro_name u_tile_2_2 -location {264 264} -orientation R0
place_macro -macro_name u_tile_3_2 -location {384 264} -orientation R0

place_macro -macro_name u_tile_0_3 -location {24 24} -orientation R0
place_macro -macro_name u_tile_1_3 -location {144 24} -orientation R0
place_macro -macro_name u_tile_2_3 -location {264 24} -orientation R0
place_macro -macro_name u_tile_3_3 -location {384 24} -orientation R0
