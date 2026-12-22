# ==============================================================================
# FILE: asic/mr4_node256_asap7/config.mk
# ORFS 7 nm ASAP7 Level-2 256-Core Node (`mr4_node256_top`, Track M.3)
#
# Assembles 16x pre-hardened 7 nm `mr4_supertile_4x4` macros (`u_st_0_0..u_st_3_3`
# = 256 MicroRISC4 cores + 256x `fakeram7_2048x39` = 1 MB distributed SRAM)
# in 2200 x 4160 um (9.15 mm^2 die)!
# ==============================================================================

MR4_NODE256_DIR := $(patsubst %/,%,$(dir $(abspath $(lastword $(MAKEFILE_LIST)))))
MR4_REPO_ROOT   := $(abspath $(MR4_NODE256_DIR)/../..)

export DESIGN_NICKNAME = mr4_node256_asap7
export DESIGN_NAME     = mr4_node256_top
export PLATFORM        = asap7

export VERILOG_FILES   = $(MR4_REPO_ROOT)/build/asic_node256_asap7/mr4_node256_top.sv
export SDC_FILE        = $(MR4_NODE256_DIR)/constraint.sdc

MR4_ST_OUT := $(abspath $(MR4_REPO_ROOT)/build/asic/orfs/results/asap7/mr4_supertile16_asap7/base)
MR4_ST_LEF := $(MR4_ST_OUT)/mr4_supertile_4x4.lef
MR4_ST_LIB := $(firstword $(wildcard $(MR4_ST_OUT)/mr4_supertile_4x4_typ.lib $(MR4_ST_OUT)/mr4_supertile_4x4.lib $(MR4_ST_OUT)/mr4_supertile_4x4*.lib))
MR4_ST_GDS := $(MR4_ST_OUT)/6_final.gds

$(info [MR4_NODE256_ASAP7] ST_LEF=$(MR4_ST_LEF) ST_LIB=$(MR4_ST_LIB))

export ADDITIONAL_LEFS += $(MR4_ST_LEF)
export ADDITIONAL_LIBS += $(MR4_ST_LIB)
export ADDITIONAL_GDS  += $(MR4_ST_GDS)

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
export PLACE_DENSITY_LB_ADDON ?= 0.15
export TNS_END_PERCENT        ?= 100
export MACRO_PLACE_HALO       ?= 4 4
export MACRO_PLACE_CHANNEL    ?= 16 16
export GDS_ALLOW_EMPTY        ?= fakeram.*

# 4x4 grid of 520 x 1000 um supertiles + 48/64 um routing channels = 2272 x 4256 um (9.67 mm^2)
# (2x wider channels than Phase 5 to give 192 RegisteredNocHop skid buffers routing headroom)
export DIE_AREA              ?= 0 0 2272 4256
export CORE_AREA             ?= 16 16 2256 4240
# Unlock M8 (H) and M9 (V) above Level-1 supertile M1-M7 obstructions (ASAP7 defaults to M7)
export MAX_ROUTING_LAYER       = M9
export MAX_CLK_ROUTING_LAYER   = M9
export FASTROUTE_TCL           = $(MR4_NODE256_DIR)/fastroute_asap7.tcl
export PRE_GLOBAL_ROUTE_TCL    = $(MR4_NODE256_DIR)/fastroute_asap7.tcl
export GLOBAL_ROUTE_USE_CUGR   = 1
export SKIP_INCREMENTAL_REPAIR = 1
export SKIP_ANTENNA_REPAIR     = 1
export PDN_TCL               ?= $(MR4_NODE256_DIR)/pdn_asap7.tcl
export MACRO_PLACEMENT_TCL   ?= $(MR4_NODE256_DIR)/macro_placement.tcl
