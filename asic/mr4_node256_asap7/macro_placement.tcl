# ==============================================================================
# FILE: asic/mr4_node256_asap7/macro_placement.tcl
# Deterministic 4x4 Grid Placement of 16x `mr4_supertile_4x4` (520 x 1000 um)
# inside `mr4_node256_top` CORE_AREA (16 16 2184 4144) — 9.15 mm^2 die
# ==============================================================================

place_macro -macro_name u_st_0_0 -location {24 3128} -orientation R0
place_macro -macro_name u_st_1_0 -location {568 3128} -orientation R0
place_macro -macro_name u_st_2_0 -location {1112 3128} -orientation R0
place_macro -macro_name u_st_3_0 -location {1656 3128} -orientation R0

place_macro -macro_name u_st_0_1 -location {24 2096} -orientation R0
place_macro -macro_name u_st_1_1 -location {568 2096} -orientation R0
place_macro -macro_name u_st_2_1 -location {1112 2096} -orientation R0
place_macro -macro_name u_st_3_1 -location {1656 2096} -orientation R0

place_macro -macro_name u_st_0_2 -location {24 1064} -orientation R0
place_macro -macro_name u_st_1_2 -location {568 1064} -orientation R0
place_macro -macro_name u_st_2_2 -location {1112 1064} -orientation R0
place_macro -macro_name u_st_3_2 -location {1656 1064} -orientation R0

place_macro -macro_name u_st_0_3 -location {24 32} -orientation R0
place_macro -macro_name u_st_1_3 -location {568 32} -orientation R0
place_macro -macro_name u_st_2_3 -location {1112 32} -orientation R0
place_macro -macro_name u_st_3_3 -location {1656 32} -orientation R0
