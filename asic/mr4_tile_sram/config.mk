# ==============================================================================
# FILE: asic/mr4_tile_sram/config.mk
# ORFS Macro Hardening Config for 130 nm Hard-SRAM `mr4_tile` (Track E.2.3)
#
# Hardens ONE reusable 130 nm MicroRISC4 compute tile (`CpuCore` + real hard
# SRAM macro(s) + `AsicBootRom` + `NocRouterNi` + `RegisteredNocHop` + `Uart`)
# and exports clean abstract views (`mr4_tile.lef`, `mr4_tile*.lib`, `6_final.gds`)
# for 4-tile hierarchical chip assembly (`mr4_quad_top`).
#
# Usage:
#   make asic-tile-sram-flow ASIC_SRAM_PLATFORM=ihp-sg13g2
#   make asic-tile-sram-flow ASIC_SRAM_PLATFORM=sky130hd
# ==============================================================================

MR4_TILE_SRAM_DIR := $(patsubst %/,%,$(dir $(abspath $(lastword $(MAKEFILE_LIST)))))
MR4_REPO_ROOT     := $(abspath $(MR4_TILE_SRAM_DIR)/../..)

export DESIGN_NICKNAME = mr4_tile_sram
export DESIGN_NAME     = mr4_tile
export PLATFORM       ?= ihp-sg13g2

export VERILOG_FILES   = $(MR4_REPO_ROOT)/build/asic_tile_sram/mr4_tile.sv
export SDC_FILE        = $(MR4_TILE_SRAM_DIR)/constraint.sdc

# Only tiny register files (iqRam, NoC RX FIFO) live in stdcells; main tile RAM
# is 100% real 130 nm foundry / OpenRAM hard SRAM macros.
export SYNTH_MEMORY_MAX_BITS ?= 4096

# Export abstract views from 5_route (BEFORE 6_1_fill dummy metal fill) so
# upper metal layers (TopMetal2 on ihp-sg13g2) stay 100% obstruction-free for
# top-level hierarchical `mr4_quad_top` PDN connections.
export ABSTRACT_SOURCE        ?= 5_route
export PLACE_DENSITY_LB_ADDON ?= 0.10
export MACRO_PLACE_HALO       ?= 15 15
export MACRO_PLACE_CHANNEL    ?= 30 30

ifeq ($(PLATFORM),ihp-sg13g2)
  # 10.0 ns = 100 MHz target (single-core E.2.2 closed at 167.88 MHz)
  export CLOCK_PERIOD ?= 10.0

  MR4_IHP_SRAM_MACRO ?= RM_IHPSG13_1P_1024x16_c2_bm_bist
  IHP_PLAT_DIR       := platforms/ihp-sg13g2

  IHP_SRAM_LEF      := $(abspath $(firstword $(MR4_SRAM_LEFS) $(shell find $(IHP_PLAT_DIR) -name "$(MR4_IHP_SRAM_MACRO).lef" 2>/dev/null | sort)))
  IHP_SRAM_LIB_TYP  := $(abspath $(firstword $(MR4_SRAM_LIBS) $(shell find $(IHP_PLAT_DIR) -name "$(MR4_IHP_SRAM_MACRO)*typ*1p20V*.lib" 2>/dev/null | sort) $(shell find $(IHP_PLAT_DIR) -name "$(MR4_IHP_SRAM_MACRO)*typ*.lib" 2>/dev/null | sort) $(shell find $(IHP_PLAT_DIR) -name "$(MR4_IHP_SRAM_MACRO)*.lib" 2>/dev/null | sort)))
  IHP_SRAM_LIB_FAST := $(abspath $(firstword $(shell find $(IHP_PLAT_DIR) -name "$(MR4_IHP_SRAM_MACRO)*fast*.lib" 2>/dev/null | sort) $(IHP_SRAM_LIB_TYP)))
  IHP_SRAM_LIB_SLOW := $(abspath $(firstword $(shell find $(IHP_PLAT_DIR) -name "$(MR4_IHP_SRAM_MACRO)*slow*.lib" 2>/dev/null | sort) $(IHP_SRAM_LIB_TYP)))
  IHP_SRAM_GDS      := $(abspath $(firstword $(MR4_SRAM_GDS) $(shell find $(IHP_PLAT_DIR) -name "$(MR4_IHP_SRAM_MACRO).gds" 2>/dev/null | sort)))

  $(info [MR4_TILE_SRAM] IHP macro=$(MR4_IHP_SRAM_MACRO) LEF=$(IHP_SRAM_LEF) TYP=$(IHP_SRAM_LIB_TYP))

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

  # Compact 800x800 um tile (~51% util with 2x 1024x16 SRAM + CpuCore + NoC + UART)
  export DIE_AREA              ?= 0 0 800 800
  export CORE_AREA             ?= 25 25 775 775
  # Cap tile signal/clock routing at Metal5; tile PDN exposes TopMetal1 pins
  # and leaves TopMetal2 100% clear for parent `mr4_quad_top` chip power straps.
  export MAX_ROUTING_LAYER     ?= Metal5
  export MAX_CLK_ROUTING_LAYER ?= Metal5
  export PDN_TCL               ?= $(MR4_TILE_SRAM_DIR)/pdn_ihp_sg13g2.tcl

else ifeq ($(PLATFORM),sky130hd)
  export CLOCK_PERIOD ?= 15.0

  SKY130_MACRO_DIR  := $(MR4_REPO_ROOT)/build/asic_sram/macros/sky130
  SKY130_SRAM_NAME  := sky130_sram_2kbyte_1rw1r_32x512_8

  SKY130_SRAM_LEF := $(firstword $(wildcard $(SKY130_MACRO_DIR)/$(SKY130_SRAM_NAME).lef $(MR4_SRAM_LEFS)))
  SKY130_SRAM_LIB := $(firstword $(wildcard $(SKY130_MACRO_DIR)/$(SKY130_SRAM_NAME)_TT_1p8V_25C.lib $(SKY130_MACRO_DIR)/$(SKY130_SRAM_NAME)*.lib $(MR4_SRAM_LIBS)))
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

  export DIE_AREA  ?= 0 0 1050 950
  export CORE_AREA ?= 20 20 1030 930
  export PDN_TCL   ?= $(MR4_REPO_ROOT)/asic/mr4_sram/pdn_sky130hd.tcl
endif
