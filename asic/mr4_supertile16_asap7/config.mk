# ==============================================================================
# FILE: asic/mr4_supertile16_asap7/config.mk
# ORFS 7 nm ASAP7 Level-1 Hardened 4x4 Supertile (`mr4_supertile_4x4`, Track M.3)
#
# Assembles 16x hardened `mr4_mesh_tile_256` macros (16 cores, 64 KB SRAM) in
# 520 x 1000 um (~0.52 mm^2) with routing capped at M7 and M8 PDN pins exposed
# for Level-2 4x4 (256-core) `mr4_node256_top` assembly!
# ==============================================================================

MR4_ST16_DIR  := $(patsubst %/,%,$(dir $(abspath $(lastword $(MAKEFILE_LIST)))))
MR4_REPO_ROOT := $(abspath $(MR4_ST16_DIR)/../..)

export DESIGN_NICKNAME = mr4_supertile16_asap7
export DESIGN_NAME     = mr4_supertile_4x4
export PLATFORM        = asap7

export VERILOG_FILES   = $(MR4_REPO_ROOT)/build/asic_node256_asap7/mr4_supertile_4x4.sv
export SDC_FILE        = $(MR4_ST16_DIR)/constraint.sdc

MR4_TILE_OUT := $(abspath $(MR4_REPO_ROOT)/build/asic/orfs/results/asap7/mr4_node256_tile_asap7/base)
MR4_TILE_LEF := $(MR4_TILE_OUT)/mr4_mesh_tile_256.lef
MR4_TILE_LIB := $(firstword $(wildcard $(MR4_TILE_OUT)/mr4_mesh_tile_256_typ.lib $(MR4_TILE_OUT)/mr4_mesh_tile_256.lib $(MR4_TILE_OUT)/mr4_mesh_tile_256*.lib))
MR4_TILE_GDS := $(MR4_TILE_OUT)/6_final.gds

$(info [MR4_SUPERTILE16_ASAP7] TILE_LEF=$(MR4_TILE_LEF) TILE_LIB=$(MR4_TILE_LIB))

export ADDITIONAL_LEFS += $(MR4_TILE_LEF)
export ADDITIONAL_LIBS += $(MR4_TILE_LIB)
export ADDITIONAL_GDS  += $(MR4_TILE_GDS)

# Phase 5 Q.4: Clean multi-Vt selector (space-free for Windows Git Bash)
ASAP7_VT_MODE ?= rvt
ifeq ($(ASAP7_VT_MODE),mixed)
  export ASAP7_USE_VT := RVT LVT SLVT
else ifeq ($(ASAP7_VT_MODE),slvt)
  export ASAP7_USE_VT := SLVT
else ifeq ($(ASAP7_VT_MODE),lvt)
  export ASAP7_USE_VT := LVT
else
  export ASAP7_USE_VT := RVT
endif

export CLOCK_PERIOD           ?= 500
export ABSTRACT_SOURCE        ?= 5_route
export PLACE_DENSITY_LB_ADDON ?= 0.15
export TNS_END_PERCENT        ?= 100
export MACRO_PLACE_HALO       ?= 2 2
export MACRO_PLACE_CHANNEL    ?= 10 10
export GDS_ALLOW_EMPTY        ?= fakeram.*

# 4x4 grid of 96 x 215 um tiles + 24/25 um routing channels = 520 x 1000 um
export DIE_AREA              ?= 0 0 520 1000
export CORE_AREA             ?= 8 8 512 992
export MAX_ROUTING_LAYER     ?= M7
export MAX_CLK_ROUTING_LAYER ?= M7
export PDN_TCL               ?= $(MR4_ST16_DIR)/pdn_asap7.tcl
export MACRO_PLACEMENT_TCL   ?= $(MR4_ST16_DIR)/macro_placement.tcl
export IO_CONSTRAINTS        ?= $(MR4_ST16_DIR)/io_constraints.tcl
