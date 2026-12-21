# ==============================================================================
# FILE: asic/mr4_node256_tile_asap7/config.mk
# ORFS 7 nm ASAP7 Level-0 Hardened 256-Core Tile (`mr4_mesh_tile_256`, Track M.3)
#
# Hardens 1x reusable 7 nm compute tile (8-bit tile_id, 5-port pipelined
# 16x16 MeshRouter, Hardware Boot Broadcast Wave, 4 KB fakeram7_2048x39 SRAM)
# with routing capped at M5 (M6-M9 clear for Level-1 supertile PDN).
# ==============================================================================

MR4_NODE256_TILE_DIR := $(patsubst %/,%,$(dir $(abspath $(lastword $(MAKEFILE_LIST)))))
MR4_REPO_ROOT        := $(abspath $(MR4_NODE256_TILE_DIR)/../..)

export DESIGN_NICKNAME = mr4_node256_tile_asap7
export DESIGN_NAME     = mr4_mesh_tile_256
export PLATFORM        = asap7

export VERILOG_FILES   = $(MR4_REPO_ROOT)/build/asic_node256_asap7/mr4_mesh_tile_256.sv
export SDC_FILE        = $(MR4_REPO_ROOT)/asic/mr4_fakeram/constraint.sdc
export SRAM_DIV       ?= 1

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

export SYNTH_MEMORY_MAX_BITS  ?= 4096
export ABSTRACT_SOURCE        ?= 5_route
export PLACE_DENSITY_LB_ADDON ?= 0.15
export TNS_END_PERCENT        ?= 100
export GDS_ALLOW_EMPTY        ?= fakeram.*

# 400 ps = 2.50 GHz target on 7 nm ASAP7
export CLOCK_PERIOD          ?= 400
export MACRO_PLACE_HALO      ?= 2 2
export MACRO_PLACE_CHANNEL   ?= 6 6

FAKERAM7_LEF := $(abspath $(firstword $(shell find platforms/asap7 -name "fakeram7_2048x39.lef" 2>/dev/null | sort)))
FAKERAM7_LIB := $(abspath $(firstword $(shell find platforms/asap7 -name "fakeram7_2048x39.lib" 2>/dev/null | sort)))
$(info [MR4_NODE256_TILE_ASAP7] LEF=$(FAKERAM7_LEF) LIB=$(FAKERAM7_LIB))

export ADDITIONAL_LEFS += $(FAKERAM7_LEF)
export ADDITIONAL_LIBS += $(FAKERAM7_LIB)

# Compact 96 x 215 um tile (~0.0206 mm^2), routing capped at M6 (matches mr4_mesh_tile_asap7;
# M6 provides horizontal routing above M1-M4 FakeRAM7 blockage while M7-M9 stay clear for supertile/top PDN)
export DIE_AREA              ?= 0 0 96 215
export CORE_AREA             ?= 4 4 92 211
export MAX_ROUTING_LAYER     ?= M6
export MAX_CLK_ROUTING_LAYER ?= M6
export IO_CONSTRAINTS        ?= $(MR4_NODE256_TILE_DIR)/io_constraints.tcl
