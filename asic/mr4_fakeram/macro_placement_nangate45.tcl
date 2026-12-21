# Explicit side-by-side placement for the 2x fakeram45_1024x32 banks
# (152.19 x 107.80 um each) inside CORE_AREA {8 8 336 232}, leaving one
# contiguous 328 x 106 um stdcell region underneath to minimize wire RC.
set bank0 "cpu_core.cpu_core_ram.cpu_core_ram_sram.cpu_core_ram_sram_bank0.u_sram"
set bank1 "cpu_core.cpu_core_ram.cpu_core_ram_sram.cpu_core_ram_sram_bank1.u_sram"

place_macro -macro_name $bank0 -location {12 118} -orientation R0
place_macro -macro_name $bank1 -location {176 118} -orientation R0
