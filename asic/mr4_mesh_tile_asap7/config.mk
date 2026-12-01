# ==============================================================================
# FILE: asic/mr4_mesh_tile_asap7/config.mk
# ORFS 7 nm ASAP7 Hardened 2D Mesh Tile Macro (`mr4_mesh_tile`, Track F.2)
#
# Hardens 1x reusable 7 nm 2D XY-routed compute tile (`CpuCore` + 1x
# `fakeram7_2048x39` 4 KB 2-cycle SRAM + `AsicBootRom` + `NocRouterNi` +
# 5-port `Mr4MeshRouter` + `Uart`) and exports clean abstracts (`mr4_mesh_tile.lef`,
# `mr4_mesh_tile*.lib`, `6_final.gds`) with M7-M9 clear for 4x4 assembly.
# ==============================================================================

MR4_MESH_TILE_DIR := $(patsubst %/,%,$(dir $(abspath $(lastword $(MAKEFILE_LIST)))))
MR4_REPO_ROOT     := $(abspath $(MR4_MESH_TILE_DIR)/../..)

export DESIGN_NICKNAME = mr4_mesh_tile_asap7
export DESIGN_NAME     = mr4_mesh_tile
export PLATFORM        = asap7

export VERILOG_FILES   = $(MR4_REPO_ROOT)/build/asic_mesh16_asap7/mr4_mesh_tile.sv
export SDC_FILE        = $(MR4_REPO_ROOT)/asic/mr4_fakeram/constraint.sdc

export SYNTH_MEMORY_MAX_BITS  ?= 4096
export ABSTRACT_SOURCE        ?= 5_route
export PLACE_DENSITY_LB_ADDON ?= 0.15
export GDS_ALLOW_EMPTY        ?= fakeram.*

# 400 ps = 2.50 GHz target on 7 nm ASAP7
export CLOCK_PERIOD          ?= 400
export MACRO_PLACE_HALO      ?= 2 2
export MACRO_PLACE_CHANNEL   ?= 6 6

FAKERAM7_LEF := $(abspath $(firstword $(shell find platforms/asap7 -name "fakeram7_2048x39.lef" 2>/dev/null | sort)))
FAKERAM7_LIB := $(abspath $(firstword $(shell find platforms/asap7 -name "fakeram7_2048x39.lib" 2>/dev/null | sort)))
$(info [MR4_MESH_TILE_ASAP7] LEF=$(FAKERAM7_LEF) LIB=$(FAKERAM7_LIB))

export ADDITIONAL_LEFS += $(FAKERAM7_LEF)
export ADDITIONAL_LIBS += $(FAKERAM7_LIB)

# Compact 96 x 215 um tile (~0.0206 mm^2) with M7-M9 clear above M6 PDN pins
export DIE_AREA              ?= 0 0 96 215
export CORE_AREA             ?= 4 4 92 211
export MAX_ROUTING_LAYER     ?= M6
export MAX_CLK_ROUTING_LAYER ?= M6
export IO_CONSTRAINTS        ?= $(MR4_MESH_TILE_DIR)/io_constraints.tcl
