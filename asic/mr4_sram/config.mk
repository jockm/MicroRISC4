# ==============================================================================
# FILE: asic/mr4_sram/config.mk
# OpenROAD-flow-scripts (ORFS) Hard-SRAM 130 nm Config for `mr4_asic_top` (E.2.2)
#
# Integrates REAL 130 nm foundry / OpenRAM hard SRAM macros (zero mocked
# memories, zero flop-RAM arrays):
#   - ihp-sg13g2 : 1x or 2x IHP foundry RM_IHPSG13_1P_1024x16_c2_bm_bist
#                  (or RM_IHPSG13_1P_4096x16_c3_bm_bist), auto-discovered
#                  directly from ORFS `platforms/ihp-sg13g2/{lef,lib,gds}/`!
#   - sky130hd   : 1x or 2x OpenRAM sky130_sram_2kbyte_1rw1r_32x512_8
#                  (512x32 1RW+1R = 1024x16 true dual-port per macro),
#                  auto-fetched via `make sky130-sram-fetch` into
#                  `build/asic_sram/macros/sky130/`.
#
# Usage:
#   make asic-sram-flow ASIC_SRAM_PLATFORM=ihp-sg13g2
#   make asic-sram-flow ASIC_SRAM_PLATFORM=sky130hd
# ==============================================================================

MR4_SRAM_DIR  := $(patsubst %/,%,$(dir $(abspath $(lastword $(MAKEFILE_LIST)))))
MR4_REPO_ROOT := $(abspath $(MR4_SRAM_DIR)/../..)

export DESIGN_NICKNAME = mr4_asic_sram
export DESIGN_NAME     = mr4_asic_top
export PLATFORM       ?= ihp-sg13g2

export VERILOG_FILES   = $(MR4_REPO_ROOT)/build/asic_sram/mr4_asic_top.sv
export SDC_FILE        = $(MR4_SRAM_DIR)/constraint.sdc

# Only tiny register files (4-8 entry iqRam) remain in standard cells; main RAM
# is 100% hard SRAM macros!
export SYNTH_MEMORY_MAX_BITS ?= 4096

# Conservative floorplan & macro halo defaults for clean PDN + routing around
# hard SRAM blocks.
export CORE_UTILIZATION       ?= 30
export CORE_ASPECT_RATIO      ?= 1
export PLACE_DENSITY_LB_ADDON ?= 0.10
export MACRO_PLACE_HALO       ?= 15 15
export MACRO_PLACE_CHANNEL    ?= 30 30

ifeq ($(PLATFORM),ihp-sg13g2)
  # 10.0 ns = 100 MHz target on IHP SG13G2 (tighten via CLOCK_PERIOD=...)
  export CLOCK_PERIOD ?= 10.0
  export CORE_MARGIN  ?= 20

  # Default to RM_IHPSG13_1P_1024x16_c2_bm_bist (2x interleaved = 2048x16 = 4 KB)
  # Override MR4_IHP_SRAM_MACRO=RM_IHPSG13_1P_4096x16_c3_bm_bist for 4K/8K words.
  MR4_IHP_SRAM_MACRO ?= RM_IHPSG13_1P_1024x16_c2_bm_bist
  IHP_PLAT_DIR       := platforms/ihp-sg13g2

  IHP_SRAM_LEF := $(firstword $(wildcard $(IHP_PLAT_DIR)/lef/$(MR4_IHP_SRAM_MACRO).lef $(MR4_SRAM_LEFS)))
  IHP_SRAM_LIB := $(firstword $(wildcard $(IHP_PLAT_DIR)/lib/$(MR4_IHP_SRAM_MACRO)_typ_1p20V_25C.lib $(IHP_PLAT_DIR)/lib/$(MR4_IHP_SRAM_MACRO)_typ*.lib $(MR4_SRAM_LIBS)))
  IHP_SRAM_GDS := $(firstword $(wildcard $(IHP_PLAT_DIR)/gds/$(MR4_IHP_SRAM_MACRO).gds $(MR4_SRAM_GDS)))

  ifneq ($(IHP_SRAM_LEF),)
    export ADDITIONAL_LEFS += $(IHP_SRAM_LEF)
  endif
  ifneq ($(IHP_SRAM_LIB),)
    export ADDITIONAL_LIBS += $(IHP_SRAM_LIB)
  endif
  ifneq ($(IHP_SRAM_GDS),)
    export ADDITIONAL_GDS  += $(IHP_SRAM_GDS)
  endif

  # Dedicated die/core area with generous room for 1-2x 1024x16 SRAM macros +
  # CPU/BootROM/UART stdcells + 20um IHP PDN ring.
  export DIE_AREA  ?= 0 0 900 900
  export CORE_AREA ?= 25 25 875 875

else ifeq ($(PLATFORM),sky130hd)
  # 15.0 ns = 66.7 MHz starting target on SkyWater 130 nm HD
  export CLOCK_PERIOD ?= 15.0
  export CORE_MARGIN  ?= 10

  SKY130_MACRO_DIR  := $(MR4_REPO_ROOT)/build/asic_sram/macros/sky130
  SKY130_SRAM_NAME  := sky130_sram_2kbyte_1rw1r_32x512_8

  SKY130_SRAM_LEF := $(firstword $(wildcard $(SKY130_MACRO_DIR)/$(SKY130_SRAM_NAME).lef $(MR4_SRAM_LEFS)))
  SKY130_SRAM_LIB := $(firstword $(wildcard $(SKY130_MACRO_DIR)/$(SKY130_SRAM_NAME)_TT_1p8V_25C.lib $(SKY130_MACRO_DIR)/$(SKY130_SRAM_NAME)_tt_025C_1v80.lib $(SKY130_MACRO_DIR)/$(SKY130_SRAM_NAME)*.lib $(MR4_SRAM_LIBS)))
  SKY130_SRAM_GDS := $(firstword $(wildcard $(SKY130_MACRO_DIR)/$(SKY130_SRAM_NAME).gds $(MR4_SRAM_GDS)))

  ifneq ($(SKY130_SRAM_LEF),)
    export ADDITIONAL_LEFS += $(SKY130_SRAM_LEF)
  endif
  ifneq ($(SKY130_SRAM_LIB),)
    export ADDITIONAL_LIBS += $(SKY130_SRAM_LIB)
  endif
  ifneq ($(SKY130_SRAM_GDS),)
    export ADDITIONAL_GDS  += $(SKY130_SRAM_GDS)
  endif

  # Sky130 OpenRAM 2KB macro is ~683 x 416 um; size die cleanly for 1x macro +
  # CPU/BootROM/UART stdcells (override DIE_AREA/CORE_AREA for 2x 2048w).
  export DIE_AREA  ?= 0 0 1100 1000
  export CORE_AREA ?= 20 20 1080 980
  export PDN_TCL   ?= $(MR4_SRAM_DIR)/pdn_sky130hd.tcl
endif
