# ==============================================================================
# FILE: asic/mr4_node256_asap7/macro_placement.tcl
# Deterministic 4x4 Grid Placement of 16x `mr4_supertile_4x4` (520 x 1000 um)
# inside `mr4_node256_top` CORE_AREA (16 16 2256 4240) — 9.67 mm^2 die
# 48 um X channels (pitch 568 um), 64 um Y channels (pitch 1064 um)
# ==============================================================================

place_macro -macro_name u_st_0_0 -location {24 3224} -orientation R0
place_macro -macro_name u_st_1_0 -location {592 3224} -orientation R0
place_macro -macro_name u_st_2_0 -location {1160 3224} -orientation R0
place_macro -macro_name u_st_3_0 -location {1728 3224} -orientation R0

place_macro -macro_name u_st_0_1 -location {24 2160} -orientation R0
place_macro -macro_name u_st_1_1 -location {592 2160} -orientation R0
place_macro -macro_name u_st_2_1 -location {1160 2160} -orientation R0
place_macro -macro_name u_st_3_1 -location {1728 2160} -orientation R0

place_macro -macro_name u_st_0_2 -location {24 1096} -orientation R0
place_macro -macro_name u_st_1_2 -location {592 1096} -orientation R0
place_macro -macro_name u_st_2_2 -location {1160 1096} -orientation R0
place_macro -macro_name u_st_3_2 -location {1728 1096} -orientation R0

place_macro -macro_name u_st_0_3 -location {24 32} -orientation R0
place_macro -macro_name u_st_1_3 -location {592 32} -orientation R0
place_macro -macro_name u_st_2_3 -location {1160 32} -orientation R0
place_macro -macro_name u_st_3_3 -location {1728 32} -orientation R0
