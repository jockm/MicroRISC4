# ==============================================================================
# FILE: asic/mr4_quad_asap7/config.mk
# ORFS 7 nm ASAP7 4-Tile Hierarchical Cluster Assembly (`mr4_quad_top`, G.1)
#
# Assembles 4x pre-hardened 7 nm `mr4_tile` macros (`u_tile_0..u_tile_3` =
# 4 cores + 4x `fakeram7_2048x39` = 16 KB) in ~0.10 mm^2 at 2.5+ GHz!
# ==============================================================================

MR4_QUAD_A7_DIR := $(patsubst %/,%,$(dir $(abspath $(lastword $(MAKEFILE_LIST)))))
MR4_REPO_ROOT   := $(abspath $(MR4_QUAD_A7_DIR)/../..)

export DESIGN_NICKNAME = mr4_quad_top_asap7
export DESIGN_NAME     = mr4_quad_top
export PLATFORM        = asap7

export VERILOG_FILES   = $(MR4_REPO_ROOT)/build/asic_quad_asap7/mr4_quad_top.sv
export SDC_FILE        = $(MR4_REPO_ROOT)/asic/mr4_fakeram/constraint.sdc

MR4_TILE_OUT := $(abspath $(MR4_REPO_ROOT)/build/asic/orfs/results/asap7/mr4_tile_asap7/base)
MR4_TILE_LEF := $(MR4_TILE_OUT)/mr4_tile.lef
MR4_TILE_LIB := $(firstword $(wildcard $(MR4_TILE_OUT)/mr4_tile_typ.lib $(MR4_TILE_OUT)/mr4_tile.lib $(MR4_TILE_OUT)/mr4_tile*.lib))
MR4_TILE_GDS := $(MR4_TILE_OUT)/6_final.gds

$(info [MR4_QUAD_ASAP7] TILE_LEF=$(MR4_TILE_LEF) TILE_LIB=$(MR4_TILE_LIB))

export ADDITIONAL_LEFS += $(MR4_TILE_LEF)
export ADDITIONAL_LIBS += $(MR4_TILE_LIB)
export ADDITIONAL_GDS  += $(MR4_TILE_GDS)

export CLOCK_PERIOD           ?= 400
export PLACE_DENSITY_LB_ADDON ?= 0.15
export MACRO_PLACE_HALO       ?= 2 2
export MACRO_PLACE_CHANNEL    ?= 8 8
export GDS_ALLOW_EMPTY        ?= fakeram.*

# 2x2 grid of 90 x 215 um tiles + >=20 um rtl_macro_placer channels = 260 x 520 um (~0.135 mm^2 die!)
export DIE_AREA  ?= 0 0 260 520
export CORE_AREA ?= 8 8 252 512
export PDN_TCL   ?= $(MR4_QUAD_A7_DIR)/pdn_asap7.tcl
