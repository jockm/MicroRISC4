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
export SRAM_DIV       ?= 1

# Only tiny register files (4-8 entry iqRam) remain in standard cells; main RAM
# is 100% hard SRAM macros!
export SYNTH_MEMORY_MAX_BITS ?= 4096

# Explicit DIE_AREA / CORE_AREA are set per platform below (mutually exclusive
# with CORE_UTILIZATION / CORE_ASPECT_RATIO / CORE_MARGIN in ORFS floorplan.tcl).
export PLACE_DENSITY_LB_ADDON ?= 0.10
export TNS_END_PERCENT        ?= 100
export MACRO_PLACE_HALO       ?= 15 15
export MACRO_PLACE_CHANNEL    ?= 30 30

ifeq ($(PLATFORM),ihp-sg13g2)
  # 10.0 ns = 100 MHz target on IHP SG13G2 (tighten via CLOCK_PERIOD=...)
  export CLOCK_PERIOD ?= 10.0

  # Default to RM_IHPSG13_1P_1024x16_c2_bm_bist (2x interleaved = 2048x16 = 4 KB)
  # Override MR4_IHP_SRAM_MACRO=RM_IHPSG13_1P_4096x16_c3_bm_bist for 4K/8K words.
  MR4_IHP_SRAM_MACRO ?= RM_IHPSG13_1P_1024x16_c2_bm_bist
  IHP_PLAT_DIR       := platforms/ihp-sg13g2

  IHP_SRAM_LEF      := $(abspath $(firstword $(MR4_SRAM_LEFS) $(shell find $(IHP_PLAT_DIR) -name "$(MR4_IHP_SRAM_MACRO).lef" 2>/dev/null | sort)))
  IHP_SRAM_LIB_TYP  := $(abspath $(firstword $(MR4_SRAM_LIBS) $(shell find $(IHP_PLAT_DIR) -name "$(MR4_IHP_SRAM_MACRO)*typ*1p20V*.lib" 2>/dev/null | sort) $(shell find $(IHP_PLAT_DIR) -name "$(MR4_IHP_SRAM_MACRO)*typ*.lib" 2>/dev/null | sort) $(shell find $(IHP_PLAT_DIR) -name "$(MR4_IHP_SRAM_MACRO)*.lib" 2>/dev/null | sort)))
  IHP_SRAM_LIB_FAST := $(abspath $(firstword $(shell find $(IHP_PLAT_DIR) -name "$(MR4_IHP_SRAM_MACRO)*fast*.lib" 2>/dev/null | sort) $(IHP_SRAM_LIB_TYP)))
  IHP_SRAM_LIB_SLOW := $(abspath $(firstword $(shell find $(IHP_PLAT_DIR) -name "$(MR4_IHP_SRAM_MACRO)*slow*.lib" 2>/dev/null | sort) $(IHP_SRAM_LIB_TYP)))
  IHP_SRAM_GDS      := $(abspath $(firstword $(MR4_SRAM_GDS) $(shell find $(IHP_PLAT_DIR) -name "$(MR4_IHP_SRAM_MACRO).gds" 2>/dev/null | sort)))

  $(info [MR4_SRAM] IHP macro=$(MR4_IHP_SRAM_MACRO) LEF=$(IHP_SRAM_LEF) TYP=$(IHP_SRAM_LIB_TYP) GDS=$(IHP_SRAM_GDS))

  ifneq ($(IHP_SRAM_LEF),)
    export ADDITIONAL_LEFS += $(IHP_SRAM_LEF)
  endif
  ifneq ($(IHP_SRAM_LIB_TYP),)
    export ADDITIONAL_LIBS      += $(IHP_SRAM_LIB_TYP)
    export ADDITIONAL_TYP_LIBS  += $(IHP_SRAM_LIB_TYP)
    export ADDITIONAL_FAST_LIBS += $(IHP_SRAM_LIB_FAST)
    export ADDITIONAL_SLOW_LIBS += $(IHP_SRAM_LIB_SLOW)
  endif
  ifneq ($(IHP_SRAM_GDS),)
    export ADDITIONAL_GDS  += $(IHP_SRAM_GDS)
  endif

  # Dedicated die/core area with generous room for 1-2x 1024x16 SRAM macros +
  # CPU/BootROM/UART stdcells + 25um IHP PDN ring margin.
  export DIE_AREA  ?= 0 0 900 900
  export CORE_AREA ?= 25 25 875 875

else ifneq ($(filter sky130hd sky130hs,$(PLATFORM)),)
  # 15.0 ns = 66.7 MHz starting target on SkyWater 130 nm HD/HS (tighten via CLOCK_PERIOD=...)
  export CLOCK_PERIOD ?= 15.0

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

  # Sky130 OpenRAM 2KB macro is 683.1 x 416.54 um (284.5k um^2) + ~40k um^2 stdcells.
  export DIE_AREA  ?= 0 0 1000 900
  export CORE_AREA ?= 20 20 980 880
  export PDN_TCL   ?= $(MR4_SRAM_DIR)/pdn_sky130hd.tcl
endif
