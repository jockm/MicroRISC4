# ==============================================================================
# FILE: asic/mr4_fakeram/config.mk
# ORFS 2-Cycle Pipelined FakeRAM Closure for `mr4_asic_top` (Track G.1)
#
# Targets macro-inclusive GHz closure with `memReadLatency = 2`:
#   - nangate45 (45 nm): 2x fakeram45_1024x32 interleaved (4 KB), 1.0+ GHz target
#   - asap7     ( 7 nm): 1x fakeram7_2048x39              (4 KB), 2.5-3+ GHz target
#
# Usage:
#   make asic-fakeram-flow FAKERAM_PLATFORM=nangate45
#   make asic-fakeram-flow FAKERAM_PLATFORM=asap7
# ==============================================================================

MR4_FAKERAM_DIR := $(patsubst %/,%,$(dir $(abspath $(lastword $(MAKEFILE_LIST)))))
MR4_REPO_ROOT   := $(abspath $(MR4_FAKERAM_DIR)/../..)

export DESIGN_NICKNAME = mr4_asic_fakeram
export DESIGN_NAME     = mr4_asic_top
export PLATFORM       ?= nangate45

export VERILOG_FILES   = $(MR4_REPO_ROOT)/build/asic_fakeram/mr4_asic_top.sv
export SDC_FILE        = $(MR4_FAKERAM_DIR)/constraint.sdc
export SRAM_DIV       ?= 1

export SYNTH_MEMORY_MAX_BITS  ?= 4096
export TNS_END_PERCENT        ?= 100
export GDS_ALLOW_EMPTY        ?= fakeram.*

ifeq ($(PLATFORM),asap7)
  # Phase 5 Q.3b: Clean multi-Vt selector (space-free for Windows Git Bash!):
  #   ASAP7_VT_MODE=rvt   (default low-leakage RVT)
  #   ASAP7_VT_MODE=lvt   (Low-Vt)
  #   ASAP7_VT_MODE=slvt  (Super-Low-Vt peak speed)
  #   ASAP7_VT_MODE=mixed (RVT baseline + LVT/SLVT critical-path cells)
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

  # ASAP7 uses picoseconds in ORFS: 350 ps = 2.86 GHz target
  export CLOCK_PERIOD           ?= 350
  export PLACE_DENSITY_LB_ADDON ?= 0.15
  export MACRO_PLACE_HALO    ?= 2 2
  export MACRO_PLACE_CHANNEL ?= 6 6

  FAKERAM7_LEF := $(abspath $(firstword $(shell find platforms/asap7 -name "fakeram7_2048x39.lef" 2>/dev/null | sort)))
  FAKERAM7_LIB := $(abspath $(firstword $(shell find platforms/asap7 -name "fakeram7_2048x39.lib" 2>/dev/null | sort)))
  $(info [MR4_FAKERAM] asap7 LEF=$(FAKERAM7_LEF) LIB=$(FAKERAM7_LIB))

  export ADDITIONAL_LEFS += $(FAKERAM7_LEF)
  export ADDITIONAL_LIBS += $(FAKERAM7_LIB)

  # fakeram7_2048x39 is 20.33 x 166.60 um (3,354 um^2) + ~700 um^2 stdcells
  export DIE_AREA  ?= 0 0 80 210
  export CORE_AREA ?= 4 4 76 206

else
  # Nangate45 uses nanoseconds: 1.0 ns = 1.0 GHz target
  export CLOCK_PERIOD           ?= 1.0
  export PLACE_DENSITY_LB_ADDON ?= 0.25
  export MACRO_PLACE_HALO       ?= 4 4
  export MACRO_PLACE_CHANNEL    ?= 8 8

  FAKERAM45_LEF := $(abspath $(firstword $(shell find platforms/nangate45 -name "fakeram45_1024x32.lef" 2>/dev/null | sort)))
  FAKERAM45_LIB := $(abspath $(firstword $(shell find platforms/nangate45 -name "fakeram45_1024x32.lib" 2>/dev/null | sort)))
  $(info [MR4_FAKERAM] nangate45 LEF=$(FAKERAM45_LEF) LIB=$(FAKERAM45_LIB))

  export ADDITIONAL_LEFS += $(FAKERAM45_LEF)
  export ADDITIONAL_LIBS += $(FAKERAM45_LIB)

  # Tightened die with explicit side-by-side FakeRAM placement along the top
  # edge (skips rtl_macro_placer's 44.8 um channel requirement / MPL-0003) and
  # keeps one contiguous ~328x106 um stdcell region underneath.
  export DIE_AREA            ?= 0 0 344 240
  export CORE_AREA           ?= 8 8 336 232
  export MACRO_PLACEMENT_TCL ?= $(MR4_FAKERAM_DIR)/macro_placement_nangate45.tcl
endif
