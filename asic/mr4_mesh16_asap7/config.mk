# ==============================================================================
# FILE: asic/mr4_mesh16_asap7/config.mk
# ORFS 7 nm ASAP7 4x4 (16-Tile) Hierarchical 2D Mesh Cluster (`mr4_mesh16_top`)
#
# Assembles 16x pre-hardened 7 nm `mr4_mesh_tile` macros (`u_tile_0_0..u_tile_3_3`
# = 16 cores + 16x `fakeram7_2048x39` = 64 KB SRAM) in ~0.52 mm^2!
# ==============================================================================

MR4_MESH16_DIR := $(patsubst %/,%,$(dir $(abspath $(lastword $(MAKEFILE_LIST)))))
MR4_REPO_ROOT  := $(abspath $(MR4_MESH16_DIR)/../..)

export DESIGN_NICKNAME = mr4_mesh16_top_asap7
export DESIGN_NAME     = mr4_mesh16_top
export PLATFORM        = asap7

export VERILOG_FILES   = $(MR4_REPO_ROOT)/build/asic_mesh16_asap7/mr4_mesh16_top.sv
export SDC_FILE        = $(MR4_REPO_ROOT)/asic/mr4_fakeram/constraint.sdc

MR4_TILE_OUT := $(abspath $(MR4_REPO_ROOT)/build/asic/orfs/results/asap7/mr4_mesh_tile_asap7/base)
MR4_TILE_LEF := $(MR4_TILE_OUT)/mr4_mesh_tile.lef
MR4_TILE_LIB := $(firstword $(wildcard $(MR4_TILE_OUT)/mr4_mesh_tile_typ.lib $(MR4_TILE_OUT)/mr4_mesh_tile.lib $(MR4_TILE_OUT)/mr4_mesh_tile*.lib))
MR4_TILE_GDS := $(MR4_TILE_OUT)/6_final.gds

$(info [MR4_MESH16_ASAP7] TILE_LEF=$(MR4_TILE_LEF) TILE_LIB=$(MR4_TILE_LIB))

export ADDITIONAL_LEFS += $(MR4_TILE_LEF)
export ADDITIONAL_LIBS += $(MR4_TILE_LIB)
export ADDITIONAL_GDS  += $(MR4_TILE_GDS)

export CLOCK_PERIOD           ?= 500
export PLACE_DENSITY_LB_ADDON ?= 0.15
export MACRO_PLACE_HALO       ?= 2 2
export MACRO_PLACE_CHANNEL    ?= 10 10
export GDS_ALLOW_EMPTY        ?= fakeram.*

# 4x4 grid of 96 x 215 um tiles + routing channels = 520 x 1000 um (~0.52 mm^2 die!)
export DIE_AREA            ?= 0 0 520 1000
export CORE_AREA           ?= 8 8 512 992
export PDN_TCL             ?= $(MR4_MESH16_DIR)/pdn_asap7.tcl
export MACRO_PLACEMENT_TCL ?= $(MR4_MESH16_DIR)/macro_placement.tcl
