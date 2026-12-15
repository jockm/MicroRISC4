# ==============================================================================
# Makefile - MicroRISC4 Master Build, Simulation & ULX3S-85F FPGA Automation
# ==============================================================================

SHELL          := /bin/bash

# Local per-checkout / per-machine overrides (copied from local.mk.example,
# ignored by git). Included before defaults below so local.mk replaces
# defaults, and command-line make NAME=value replaces both.
-include $(dir $(lastword $(MAKEFILE_LIST)))local.mk
DART           ?= dart
PYTHON         ?= $(if $(shell command -v python3 2>/dev/null),python3,python)

# The most likely loction for the ThinServer binary is in the build directory of
# the ThinServer project in a sibling directory.  This should be addressed in a 
# better way.
THINSRV        ?= ../ThinServer/target/release/thinsrv
THIN_CONFIG    ?= thinsrv.toml


ROHD_DIR       := hdl/mr4
BUILD_DIR      := build
LIB_DIR        := lib
TOOLS_DIR      := tools

MR4ASM         := $(PYTHON) $(TOOLS_DIR)/mr4asm.py
ACT4C          := $(PYTHON) $(TOOLS_DIR)/act4c.py
MR4SIM         := $(PYTHON) $(TOOLS_DIR)/mr4sim.py

# macOS writes ._ metadata files on non-Apple file systems (such as exFAT).
# Where dot_clean exists, targets run it once at the end.
DOT_CLEAN      := $(shell command -v dot_clean 2>/dev/null)
DOT_CLEAN_CMD   = $(if $(and $(DOT_CLEAN),$(filter $@,$(or $(MAKECMDGOALS),all))),$(DOT_CLEAN) "$(CURDIR)" > /dev/null 2>&1 || true,true)

# Source discovery (excluding macOS ._* metadata files)
ASM_SRCS       := $(filter-out mr4src/asm/._%,$(wildcard mr4src/asm/*.asm))
ASM_BINS       := $(patsubst mr4src/asm/%.asm,$(BUILD_DIR)/%.bin,$(ASM_SRCS))
ASM_HEXS       := $(patsubst mr4src/asm/%.asm,$(BUILD_DIR)/%.hex,$(ASM_SRCS))

ACT4_SRCS      := $(filter-out mr4src/act4/._%,$(wildcard mr4src/act4/*.a4))
ACT4_ASMS      := $(patsubst mr4src/act4/%.a4,$(BUILD_DIR)/act4/%.asm,$(ACT4_SRCS))
ACT4_BINS      := $(patsubst mr4src/act4/%.a4,$(BUILD_DIR)/act4_%.bin,$(ACT4_SRCS))

# ULX3S-85F FPGA, Multi-Core NoC & SDRAM Cache build settings
# Override any of these on the command line, e.g.:
#   make ulx3s-bit ULX3S_SDRAM_CACHE=1
#   make ulx3s-bit ULX3S_SDRAM_CACHE=1 ULX3S_NOC_CORES=4
#   make ulx3s-bit ULX3S_NOC_CORES=4 ULX3S_MEM_WORDS=2048 ULX3S_WORKER_MEM_WORDS=2048
ULX3S_BLD              := $(BUILD_DIR)/ulx3s
ULX3S_PROGRAM          ?= mr4src/asm/monitor.asm
ULX3S_WORKER_PROGRAM   ?=
ULX3S_NOC_CORES        ?= 0
ULX3S_NOC_TOPOLOGY     ?= ring
ULX3S_MESH_COLS        ?= 0
ULX3S_MESH_ROWS        ?= 0
ULX3S_PIPELINE_ROUTER  ?= 0
ULX3S_SDRAM_CACHE      ?= 0
ULX3S_CACHE_LINES      ?= 64
ifeq ($(ULX3S_SDRAM_CACHE),1)
ULX3S_MEM_WORDS        ?= 2048
else
ULX3S_MEM_WORDS        ?= 65536
endif
ULX3S_WORKER_MEM_WORDS ?= 2048
ULX3S_NOC_CHANNELS     ?= 1
ULX3S_NOC_FIFO_DEPTH   ?= 16
ULX3S_DEVICE           ?= 85k
ULX3S_PACKAGE          ?= CABGA381
ULX3S_CLOCK_MHZ        ?= 48
ULX3S_ENABLE_SPI       ?= 0
ULX3S_ENABLE_MATH      ?= 0
ULX3S_ENABLE_FPU       ?= 0
ULX3S_ENABLE_5STAGE    ?= 0
ULX3S_PIPELINE_DEPTH   ?= 4
ULX3S_BTB_ENTRIES      ?= 0
ULX3S_LPF              := $(ROHD_DIR)/boards/ulx3s/ulx3s_v20.lpf
ULX3S_TOP              := Ulx3sTop
ULX3S_SV               := ulx3s_top_rohd.sv
ULX3S_BIT              := $(ULX3S_BLD)/ulx3s_top_rohd.bit

# Colorlight 5A-75B rev 8.0 (LFE5U-25F-6BG256C) FPGA targets (Track CL5)
# J19 USB-UART wiring: DATA_LED- = TX (T6), KEY+ = RX (R7); ESP-Prog = ft2232
CL5_BLD                := $(BUILD_DIR)/cl5
CL5_PROGRAM            ?= mr4src/asm/monitor.asm
CL5_WORKER_PROGRAM     ?=
CL5_NOC_CORES          ?= 0
CL5_NOC_TOPOLOGY       ?= ring
CL5_MESH_COLS          ?= 0
CL5_MESH_ROWS          ?= 0
CL5_PIPELINE_ROUTER    ?= 0
CL5_SDRAM_CACHE        ?= 0
CL5_CACHE_LINES        ?= 64
ifeq ($(CL5_SDRAM_CACHE),1)
CL5_MEM_WORDS          ?= 2048
else
CL5_MEM_WORDS          ?= 32768
endif
CL5_WORKER_MEM_WORDS   ?= 2048
CL5_NOC_CHANNELS       ?= 1
CL5_NOC_FIFO_DEPTH     ?= 16
CL5_CLOCK_MHZ          ?= 48
CL5_ENABLE_MATH        ?= 0
CL5_ENABLE_FPU         ?= 0
CL5_ENABLE_ETH         ?= 0
CL5_ETH_PORT           ?= 0
CL5_ETH_RX_DELAY_TAPS  ?= 0
CL5_ENABLE_5STAGE      ?= 0
CL5_PIPELINE_DEPTH     ?= 4
CL5_BTB_ENTRIES        ?= 0
CL5_DEVICE             ?= 25k
CL5_PACKAGE            ?= CABGA256
CL5_SPEED              ?= 6
ifeq ($(CL5_ENABLE_ETH),1)
CL5_LPF                := $(ROHD_DIR)/boards/cl5/cl5_v8_eth$(CL5_ETH_PORT).lpf
else
CL5_LPF                := $(ROHD_DIR)/boards/cl5/cl5_v8.lpf
endif
CL5_TOP                := Cl5Top
CL5_SV                 := cl5_top_rohd.sv
CL5_BIT                := $(CL5_BLD)/cl5_top_rohd.bit
CL5_BLINKY_LPF         := $(ROHD_DIR)/boards/cl5/cl5_blinky.lpf
CL5_BLINKY_SV          := $(ROHD_DIR)/boards/cl5/cl5_blinky.sv
CL5_BLINKY_BIT         := $(CL5_BLD)/cl5_blinky.bit
CL5_UART_SV            := $(ROHD_DIR)/boards/cl5/cl5_uart_test.sv
CL5_UART_BIT           := $(CL5_BLD)/cl5_uart_test.bit
CL5_CABLE              ?= ft2232
CL5_PORT               ?= $(firstword $(wildcard /dev/cu.usbserial-* /dev/cu.SLAB_USBtoUART* /dev/cu.wchusbserial* /dev/cu.usbmodem* /dev/ttyUSB* /dev/ttyACM*))
CL5_BAUD               ?= 115200

# ASIC RTL-to-GDS generation, preflight & ORFS Docker settings (separate from ULX3S FPGA)
ASIC_BLD               := $(BUILD_DIR)/asic
ASIC_TOP               := mr4_asic_top
ASIC_SV                := $(ASIC_BLD)/mr4_asic_top.sv
ASIC_BOOT_PROGRAM      ?= mr4src/asm/asic_boot.asm
ASIC_MEM_TARGET        ?= sram
ASIC_MEM_WORDS         ?= 2048
ASIC_MEM_LATENCY       ?= 1
ASIC_BOOT_ROM_BASE     ?= 256
ASIC_BOOT_ROM_WORDS    ?= 512
ASIC_CLOCK_MHZ         ?= 100
ASIC_UART_DIVISOR      ?= 868
ASIC_ENABLE_SPI        ?= 0
ASIC_ENABLE_MATH       ?= 0
ASIC_ENABLE_FPU        ?= 0
ASIC_ENABLE_5STAGE     ?= 0
ASIC_PIPELINE_DEPTH    ?= 4
ASIC_BTB_ENTRIES       ?= 0
ASIC_SRAM_DIV          ?= 1
ASIC_L0_WORDS          ?= 16
ASIC_PLATFORM          ?= nangate45
ORFS_USE_DOCKER        ?= 1
ORFS_DOCKER_IMAGE      ?= openroad/orfs:latest
ORFS_ROOT              ?= $(HOME)/OpenROAD-flow-scripts
ORFS_TARGET            ?= finish
ORFS_EXTRA_ARGS         = $(if $(CLOCK_PERIOD),CLOCK_PERIOD="$(CLOCK_PERIOD)",) \
                          $(if $(CORE_UTILIZATION),CORE_UTILIZATION="$(CORE_UTILIZATION)",) \
                          $(if $(SYNTH_MOCK_LARGE_MEMORIES),SYNTH_MOCK_LARGE_MEMORIES="$(SYNTH_MOCK_LARGE_MEMORIES)",)

# Hierarchical Multi-Core ASIC Tile & Cluster settings (Track D.4)
ASIC_TILE_BLD          := $(BUILD_DIR)/asic_tile
ASIC_TILE_BOOT_PROGRAM ?= mr4src/asm/asic_tile_boot.asm
ASIC_TILE_CORES        ?= 4
ASIC_TILE_NOC_FIFO     ?= 16
ASIC_QUAD_TOP          ?= mr4_quad_top

# Tiny Tapeout MicroRISC4 (`tt_um_mr4`, Track E.1)
TINY_BLD               := $(BUILD_DIR)/asic_tiny
TINY_TOP               := tt_um_mr4
TINY_SV                := $(TINY_BLD)/tt_um_mr4.sv
TINY_BOOT_PROGRAM      ?= mr4src/asm/tiny_boot.asm
TINY_BOOT_ROM_BASE     ?= 256
TINY_BOOT_ROM_WORDS    ?= 256
TINY_LOCAL_RAM_WORDS   ?= 8
TINY_CLOCK_MHZ         ?= 50
TINY_UART_DIVISOR      ?= 432
TINY_PLATFORM          ?= $(if $(filter command line,$(origin ASIC_PLATFORM)),$(ASIC_PLATFORM),sky130hd)

# 130 nm Hard-SRAM ASIC Flow (`mr4_asic_top` + IHP SG13G2 / Sky130 OpenRAM, Track E.2.2)
ASIC_SRAM_BLD          := $(BUILD_DIR)/asic_sram
ASIC_SRAM_SV           := $(ASIC_SRAM_BLD)/mr4_asic_top.sv
ASIC_SRAM_PLATFORM     ?= $(if $(filter command line,$(origin ASIC_PLATFORM)),$(ASIC_PLATFORM),ihp-sg13g2)
ifneq ($(filter sky130hd sky130hs,$(ASIC_SRAM_PLATFORM)),)
ASIC_SRAM_MEM_TARGET   ?= sram
ASIC_SRAM_MEM_WORDS    ?= 1024
ASIC_SRAM_INTERLEAVED  ?= 0
ASIC_SRAM_CLOCK_MHZ    ?= 66
ASIC_SRAM_UART_DIVISOR ?= 572
ASIC_SRAM_BB           := asic/mr4_sram/bb/sky130_sram_bb.sv
else
ASIC_SRAM_MEM_TARGET   ?= sram1p
ASIC_SRAM_MEM_WORDS    ?= 2048
ASIC_SRAM_INTERLEAVED  ?= 1
ASIC_SRAM_CLOCK_MHZ    ?= 100
ASIC_SRAM_UART_DIVISOR ?= 868
ASIC_SRAM_BB           := asic/mr4_sram/bb/ihp_sg13g2_sram_bb.sv
endif
ASIC_SRAM_SIM_DIV      ?= 16
ASIC_TILE_SRAM_BLD     := $(BUILD_DIR)/asic_tile_sram
SKY130_SRAM_DIR        := $(ASIC_SRAM_BLD)/macros/sky130
SKY130_SRAM_NAME       := sky130_sram_2kbyte_1rw1r_32x512_8
SKY130_SRAM_URL        := https://raw.githubusercontent.com/VLSIDA/sky130_sram_macros/main/$(SKY130_SRAM_NAME)

# 45 nm & 7 nm 2-Cycle Pipelined FakeRAM Flow + 7 nm 4-Tile Cluster (Track G.1)
ASIC_FAKERAM_BLD       := $(BUILD_DIR)/asic_fakeram
ASIC_FAKERAM_SV        := $(ASIC_FAKERAM_BLD)/mr4_asic_top.sv
FAKERAM_PLATFORM       ?= $(if $(filter command line,$(origin ASIC_PLATFORM)),$(ASIC_PLATFORM),nangate45)
ifeq ($(FAKERAM_PLATFORM),asap7)
FAKERAM_INTERLEAVED    ?= 0
FAKERAM_CLOCK_MHZ      ?= 2800
else
FAKERAM_INTERLEAVED    ?= 1
FAKERAM_CLOCK_MHZ      ?= 1000
endif
FAKERAM_MEM_WORDS      ?= 2048
FAKERAM_MEM_LATENCY    ?= 2
FAKERAM_UART_DIVISOR   ?= 868
ASIC_QUAD_ASAP7_BLD    := $(BUILD_DIR)/asic_quad_asap7

# 2D Mesh / Torus NoC 4x4 (16-Tile) Hierarchical ASIC Cluster (Track F.2)
ASIC_MESH16_BLD        := $(BUILD_DIR)/asic_mesh16_asap7
ASIC_MESH_TOP          ?= mr4_mesh16_top
ASIC_MESH_COLS         ?= 4
ASIC_MESH_ROWS         ?= 4
ASIC_MESH_TORUS        ?= 0
ASIC_MESH_PIPELINE_ROUTER ?= 0

# 256-Core (16x16) 2-Level Hierarchical MR4 Node (Phase 4 Track M)
ASIC_NODE256_BLD       := $(BUILD_DIR)/asic_node256_asap7
ASIC_NODE256_BOOT      ?= mr4src/asm/node256_boot.asm
ASIC_NODE256_TOP       ?= mr4_node256_top
ASIC_NODE256_TORUS     ?= 0

YOSYS          ?= yosys
IVERILOG       ?= iverilog
VVP            ?= vvp
VERILATOR      ?= verilator
NEXTPNR_ECP5   ?= nextpnr-ecp5
ECPPACK        ?= ecppack
OPENFPGALOADER ?= openFPGALoader

# Serial terminal settings (3 Mbaud 8-N-1)
ULX3S_PORT     ?= $(firstword $(wildcard /dev/cu.usbserial-* /dev/ttyUSB*))
ULX3S_BAUD     ?= 3000000

# Simulator defaults
SIM_PROGRAM    ?= $(BUILD_DIR)/monitor.bin

.PHONY: all help setup analyze build apps \
        test test-rohd test-act4c test-act4c-opt test-csp test-fp16 test-fp4 test-vec test-mat test-mesh2d test-xi test-asm test-thinsrv sim debug \
        generate generate-ulx3s ulx3s-bit ulx3s-mr4os ulx3s-mesh16-mr4os ulx3s-mesh32 ulx3s-mesh40 ulx3s-timing ulx3s-prog ulx3s-flash ulx3s-term \
        cl5-detect cl5-blinky cl5-blinky-prog cl5-uart-test cl5-uart-prog \
        generate-cl5 cl5-bit cl5-mr4os cl5-sdram-8core cl5-timing cl5-prog cl5-flash cl5-term \
        generate-asic asic-check asic-flow \
        generate-asic-tile asic-tile-check asic-tile-flow asic-quad-flow \
        generate-tiny tiny-check tiny-sim tiny-flow tiny-gls \
        generate-asic-sram asic-sram-check asic-sram-sim sky130-sram-fetch asic-sram-flow asic-sram-gls \
        generate-asic-tile-sram asic-tile-sram-check asic-quad-sram-sim \
        asic-tile-sram-flow asic-quad-sram-flow asic-quad-sram-gls \
        generate-asic-fakeram asic-fakeram-check asic-fakeram-sim asic-fakeram-flow \
        generate-asap7-quad asap7-quad-check asap7-quad-sim asap7-tile-flow asap7-quad-flow \
        generate-asic-mesh asic-mesh-check asic-mesh-sim asic-mesh-verilator \
        asap7-mesh-tile-flow asap7-mesh16-flow \
        orfs-preflight orfs-report \
        asic-clean \
        dot-clean clean

# ------------------------------------------------------------------------------
# Top-Level Targets
# ------------------------------------------------------------------------------

all: build test
	@$(DOT_CLEAN_CMD)

help:
	@echo "MicroRISC4 Build, Test & ULX3S-85F Automation"
	@echo "============================================"
	@echo "  make setup            - Fetch Dart dependencies for $(ROHD_DIR)"
	@echo "  make analyze          - Run dart analyze on the ROHD HDL"
	@echo "  make build            - Build ASM & ACT4 apps and generate ULX3S SystemVerilog"
	@echo "  make apps             - Assemble mr4src/asm/*.asm and compile mr4src/act4/*.a4"
	@echo "  make test             - Run all ROHD unit and firmware boot tests"
	@echo "  make test-rohd        - Run ROHD Dart test suite (assembles monitor hex first)"
	@echo "  make test-act4c       - Run focused ACT4 host-compiler baseline fixtures"
	@echo "  make test-act4c-opt   - Run ACT4 optimizing backend equivalence & shrink suite (Track H.2)"
	@echo "  make test-csp         - Run ACT4 first-class CSP primitives test suite (Track F.3)"
	@echo "  make test-xi          - Run xi editor + /WORK + BOOT.DO + cwd prompt suite (Track H.1)"
	@echo "  make test-asm         - Run on-board self-hosting xi + ASM.PRG workflow suite (Track H.3)"
	@echo "  make os-test          - Run OS, compiler, FAT32, and multi-core regression tests (alias: test-os)"
	@echo "  make test-thinsrv     - Run ThinServer UART protocol, UI, proxy & VFS suite"
	@echo "  make test-eth         - Run native RGMII Ethernet ThinServer end-to-end suite (S.7b + S.7d)"
	@echo "  make test-bootos      - Run BootOS stage-1 bootloader suite (SD + Ethernet + UART)"
	@echo "  make thin-root        - Stage ThinServer root directory at $(THIN_ROOT_DIR) (MR.OS = os_main_thin.bin)"
	@echo "  make sim              - Run a binary in mr4sim.py (SIM_PROGRAM=build/monitor.bin)"
	@echo "  make sim-os           - Run the OS boot test in mr4sim.py"
	@echo "  make sim-bootos       - Boot Mr OS through Stage-1 BootOS over virtual SD card"
	@echo "  make sim-eth-thinsrv  - Boot 8-core BootOS-Thin over virtual RGMII Ethernet -> UDP $(ETH_THINSRV_UDP)"
	@echo "  make sim-eth-mock     - Boot 8-core BootOS-Thin over virtual RGMII Ethernet -> built-in MockThinServer"
	@echo "  make debug            - Run mr4sim.py in interactive m4db debugger mode"
	@echo "  make generate         - Alias for generate-ulx3s"
	@echo "  make generate-ulx3s   - Assemble ULX3S_PROGRAM and generate SV in $(ULX3S_BLD)"
	@echo "                          Options: ULX3S_CLOCK_MHZ=48|60|72|84|96 ULX3S_SDRAM_CACHE=0|1"
	@echo "                                   ULX3S_CACHE_LINES=64 ULX3S_NOC_CORES=0|2|3|4..."
	@echo "                                   ULX3S_MEM_WORDS=65536|2048 ULX3S_WORKER_MEM_WORDS=2048"
	@echo "                                   ULX3S_WORKER_PROGRAM=... ULX3S_NOC_FIFO_DEPTH=16"
	@echo "  make ulx3s-bit        - Synthesize, place & route, and pack $(ULX3S_BIT)"
	@echo "  make ulx3s-mr4os      - Build live 4-core Mr OS + SDRAM + SPI + Math ULX3S bitstream"
	@echo "  make ulx3s-timing     - Show Fmax and critical path from $(ULX3S_BLD)/nextpnr.log"
	@echo "  make ulx3s-prog       - Load $(ULX3S_BIT) into ULX3S SRAM ($(OPENFPGALOADER))"
	@echo "  make ulx3s-flash      - Write $(ULX3S_BIT) to ULX3S SPI flash"
	@echo "  make ulx3s-term       - Open 3 Mbaud FTDI serial terminal (ULX3S_PORT=..., ULX3S_BAUD=3000000)"
	@echo "  make cl5-detect       - Probe Colorlight 5A-75B rev 8.0 JTAG chain via $(CL5_CABLE) (ESP-Prog)"
	@echo "  make cl5-blinky       - Build Colorlight 5A-75B rev 8.0 LED blinky sanity bitstream ($(CL5_BLINKY_BIT))"
	@echo "  make cl5-blinky-prog  - Load $(CL5_BLINKY_BIT) into Colorlight 5A-75B SRAM via $(CL5_CABLE)"
	@echo "  make cl5-uart-test    - Build Colorlight 5A-75B J19 UART test bitstream ($(CL5_UART_BIT))"
	@echo "  make cl5-uart-prog    - Load $(CL5_UART_BIT) into Colorlight 5A-75B SRAM via $(CL5_CABLE)"
	@echo "  make generate-cl5     - Assemble CL5_PROGRAM and generate SV in $(CL5_BLD)"
	@echo "                          Options: CL5_CLOCK_MHZ=48|60|72|84|96 CL5_BAUD=115200"
	@echo "                                   CL5_MEM_WORDS=32768 CL5_NOC_CORES=0|2|3|4..."
	@echo "                                   CL5_WORKER_MEM_WORDS=2048 CL5_ENABLE_MATH=0|core0|all"
	@echo "                                   CL5_ENABLE_ETH=0|1 CL5_ETH_PORT=0|1 (0=U11, 1=U13)"
	@echo "  make cl5-bit          - Synthesize, place & route, and pack $(CL5_BIT) (ECP5-25F)"
	@echo "  make cl5-sdram-8core  - Build 8-core SDRAM + BootOS-Thin + RGMII Ethernet bitstream (72 MHz)"
	@echo "  make cl5-timing       - Show Fmax and critical path from $(CL5_BLD)/nextpnr.log"
	@echo "  make cl5-prog         - Load $(CL5_BIT) into Colorlight 5A-75B SRAM via $(CL5_CABLE)"
	@echo "  make cl5-flash        - Write $(CL5_BIT) to Colorlight 5A-75B SPI flash via $(CL5_CABLE)"
	@echo "  make cl5-term         - Open Colorlight J19 UART serial terminal (CL5_PORT=..., CL5_BAUD=$(CL5_BAUD))"
	@echo "  make generate-asic    - Generate clean ASIC SystemVerilog ($(ASIC_SV))"
	@echo "  make asic-check       - Run Yosys structural preflight on $(ASIC_SV)"
	@echo "  make asic-flow        - Run OpenROAD-flow-scripts RTL-to-GDS via Docker (ASIC_PLATFORM=nangate45|asap7|sky130hd)"
	@echo "  make generate-asic-tile - Generate hardened mr4_tile.sv + hierarchical mr4_quad_top.sv (Track D.4)"
	@echo "  make asic-tile-check  - Run Yosys structural preflight on mr4_tile and hierarchical mr4_quad_top"
	@echo "  make asic-tile-flow   - Harden 1x mr4_tile macro & export LEF/LIB/GDS abstracts via ORFS Docker"
	@echo "  make asic-quad-flow   - Assemble 4-tile mr4_quad_top chip from hardened mr4_tile macro via ORFS Docker"
	@echo "  make generate-tiny    - Assemble tiny_boot.asm & generate Tiny Tapeout tt_um_mr4.sv (Track E.1)"
	@echo "  make tiny-check       - Run Yosys structural & synth preflight on build/asic_tiny/tt_um_mr4.sv"
	@echo "  make tiny-sim         - Run 4-state Icarus Verilog RTL sim of tt_um_mr4 + QSPI PSRAM + UART"
	@echo "  make tiny-flow        - Run ORFS RTL-to-GDS for 2x2 Tiny Tapeout tile (TINY_PLATFORM=sky130hd|ihp-sg13g2)"
	@echo "  make tiny-gls         - Run post-route Gate-Level Simulation (GLS) on routed 6_final.v netlist"
	@echo "  make generate-asic-sram - Generate 130nm hard-SRAM mr4_asic_top.sv (ASIC_SRAM_PLATFORM=ihp-sg13g2|sky130hd)"
	@echo "  make asic-sram-check  - Run Yosys structural preflight on 130nm hard-SRAM mr4_asic_top.sv"
	@echo "  make asic-sram-sim    - Run 4-state Icarus sim of -DSYNTHESIS hard-SRAM RTL + foundry SRAM models"
	@echo "  make sky130-sram-fetch - Download official VLSIDA OpenRAM sky130 2KB macro views into $(SKY130_SRAM_DIR)"
	@echo "  make asic-sram-flow   - Run ORFS RTL-to-GDS with real 130nm hard SRAM macros (ihp-sg13g2|sky130hd)"
	@echo "  make asic-sram-gls    - Run post-route GLS on routed 130nm hard-SRAM 6_final.v netlist"
	@echo "  make generate-asic-tile-sram - Generate 130nm hard-SRAM mr4_tile.sv + 4-tile mr4_quad_top.sv (Track E.2.3)"
	@echo "  make asic-tile-sram-check    - Run Yosys structural preflight on 130nm hard-SRAM mr4_tile & mr4_quad_top"
	@echo "  make asic-quad-sram-sim      - Run 4-state Icarus sim of 4-tile hard-SRAM mr4_quad_top + foundry SRAMs"
	@echo "  make asic-tile-sram-flow     - Harden 130nm hard-SRAM mr4_tile macro & export LEF/LIB/GDS via ORFS Docker"
	@echo "  make asic-quad-sram-flow     - Assemble 4-tile 130nm shuttle chip mr4_quad_top from hardened mr4_tile"
	@echo "  make asic-quad-sram-gls      - Run hierarchical post-route GLS on routed 4-tile + tile 6_final.v netlists"
	@echo "  make asic-fakeram-flow       - Run 2-cycle pipelined FakeRAM ORFS flow (FAKERAM_PLATFORM=nangate45|asap7, Track G.1)"
	@echo "  make asic-fakeram-sim        - Run 4-state Icarus sim of 2-cycle FakeRAM RTL + behavioral FakeRAM models"
	@echo "  make asap7-tile-flow         - Harden 7nm ASAP7 mr4_tile (fakeram7_2048x39, 2-cycle SRAM) via ORFS Docker"
	@echo "  make asap7-quad-flow         - Assemble 4-tile 7nm ASAP7 mr4_quad_top (16KB FakeRAM7) from hardened tile"
	@echo "  make asic-clean       - Clean cached ORFS outputs (ASIC_PLATFORM=nangate45|asap7|all, optional ASIC_DESIGN=...)"
	@echo "  make dot-clean        - Remove macOS ._ metadata files (where dot_clean exists)"
	@echo "  make clean            - Remove $(BUILD_DIR)/ and generated SV/bitstream artifacts"
	@echo "  make install-hooks    - Install the project's git hooks (tools/git-hooks) into this clone"
	@echo "  make run-thinsrv      - Starts a Thin Server serssion via '$(THINSRV) --config $(THIN_CONFIG)'"

setup:
	@echo "==> Fetching Dart dependencies for MicroRISC4 ROHD..."
	@cd $(ROHD_DIR) && $(DART) pub get

analyze: setup
	@echo "==> Analyzing MicroRISC4 ROHD..."
	@cd $(ROHD_DIR) && $(DART) analyze

# ------------------------------------------------------------------------------
# Software Build Targets (ASM & ACT4)
# ------------------------------------------------------------------------------

build: apps generate-ulx3s
	@$(DOT_CLEAN_CMD)

apps: $(ASM_BINS) $(ASM_HEXS) $(ACT4_BINS)
	@$(DOT_CLEAN_CMD)

$(BUILD_DIR)/%.bin: mr4src/asm/%.asm
	@mkdir -p $(BUILD_DIR)
	@echo "==> Assembling $< -> $@"
	@$(MR4ASM) -I $(LIB_DIR) "$<" -o "$@" -l "$(BUILD_DIR)/$*.lst"

$(BUILD_DIR)/%.hex: mr4src/asm/%.asm
	@mkdir -p $(BUILD_DIR)
	@echo "==> Assembling $< -> $@ (hex)"
	@$(MR4ASM) -I $(LIB_DIR) "$<" --hex -o "$@"

$(BUILD_DIR)/act4/%.asm: mr4src/act4/%.a4 | $(BUILD_DIR)/act4
	@echo "==> Compiling ACT4 $< -> $@"
	@$(ACT4C) -I $(LIB_DIR) "$<" -o "$@"

$(BUILD_DIR)/act4_%.bin: $(BUILD_DIR)/act4/%.asm
	@mkdir -p $(BUILD_DIR)
	@echo "==> Assembling $< -> $@"
	@$(MR4ASM) -I $(LIB_DIR) "$<" -o "$@" -l "$(BUILD_DIR)/act4_$*.lst"

$(BUILD_DIR)/act4 $(ULX3S_BLD) $(CL5_BLD):
	@mkdir -p $@

# ------------------------------------------------------------------------------
# Verification & Simulation Targets
# ------------------------------------------------------------------------------

test: test-rohd
	@$(DOT_CLEAN_CMD)

test-rohd: setup
	@echo "==> Assembling monitor.asm for ROHD boot test..."
	@$(MR4ASM) -I $(LIB_DIR) mr4src/asm/monitor.asm --hex -o $(ROHD_DIR)/system_image.hex
	@echo "==> Running MicroRISC4 ROHD test suite..."
	@cd $(ROHD_DIR) && $(DART) test
	@$(DOT_CLEAN_CMD)

test-act4c-opt:
	@echo "==> Running Track H.2 ACT4 optimizing backend test suite..."
	@$(PYTHON) tools/test_act4c_opt.py
	@$(DOT_CLEAN_CMD)

test-csp:
	@echo "==> Running ACT4 First-Class CSP Primitives test suite (Track F.3)..."
	@$(PYTHON) tools/test_csp.py
	@$(DOT_CLEAN_CMD)

test-fp16:
	@echo "==> Running ACT4 Native FP16 (f16 + --hw-fpu + fp16_soft) test suite (Track K)..."
	@$(PYTHON) tools/test_fp16.py
	@$(DOT_CLEAN_CMD)

test-fp4:
	@echo "==> Running OCP MXFP4 (E2M1) fp4x4 Co-Sim suite (Phase 5 Track R.1)..."
	@$(PYTHON) tools/test_fp4.py
	@$(DOT_CLEAN_CMD)

test-vec:
	@echo "==> Running SRAM-Streaming VectorEngine Co-Sim & Benchmark suite (Phase 5 Track R.3)..."
	@$(PYTHON) tools/test_vec.py
	@$(DOT_CLEAN_CMD)

test-mat:
	@echo "==> Running Matrix Library & 4x4 2D-Mesh Cannon GEMM suite (Phase 5 Track R.4)..."
	@$(PYTHON) tools/test_mat.py
	@$(DOT_CLEAN_CMD)

test-mesh2d:
	@echo "==> Running Track L 2D Mesh topology discovery, Mr OS ps, and mesh_heat suite..."
	@$(PYTHON) tools/test_mesh2d.py
	@$(DOT_CLEAN_CMD)

test-xi:
	@echo "==> Running Track H.1 xi + /WORK + BOOT.DO + cwd prompt test suite..."
	@$(PYTHON) tools/test_xi.py
	@$(DOT_CLEAN_CMD)

test-asm:
	@echo "==> Running Track H.3 on-board self-hosting xi + ASM.PRG test suite..."
	@$(PYTHON) tools/test_asm.py
	@$(DOT_CLEAN_CMD)

sim: $(SIM_PROGRAM)
	@echo "==> Running $(SIM_PROGRAM) in mr4sim.py..."
	@$(MR4SIM) "$(SIM_PROGRAM)"

debug: $(SIM_PROGRAM)
	@echo "==> Debugging $(SIM_PROGRAM) in mr4sim.py (m4db)..."
	@$(MR4SIM) --debug --sym "$(SIM_PROGRAM:.bin=.lst)" "$(SIM_PROGRAM)"

# ------------------------------------------------------------------------------
# ULX3S-85F FPGA Synthesis, Timing, Programming & Serial Terminal
# ------------------------------------------------------------------------------

generate: generate-ulx3s

generate-ulx3s: setup | $(ULX3S_BLD)
	@echo "==> Building $(ULX3S_PROGRAM) for ULX3S-85F block RAM..."
	@case "$(ULX3S_PROGRAM)" in \
		*.a4) \
			$(ACT4C) $(if $(filter 1,$(ULX3S_ENABLE_FPU)),--hw-fpu,) -I "$(dir $(ULX3S_PROGRAM))" -I $(LIB_DIR) "$(ULX3S_PROGRAM)" -o "$(ULX3S_BLD)/program.asm" && \
			$(MR4ASM) -I $(LIB_DIR) "$(ULX3S_BLD)/program.asm" --hex -o "$(ULX3S_BLD)/system_image.hex" -l "$(ULX3S_BLD)/program.lst" ;; \
		*) \
			$(MR4ASM) -I $(LIB_DIR) "$(ULX3S_PROGRAM)" --hex -o "$(ULX3S_BLD)/system_image.hex" -l "$(ULX3S_BLD)/program.lst" ;; \
	esac
	@if [ -n "$(ULX3S_WORKER_PROGRAM)" ]; then \
		echo "==> Building worker $(ULX3S_WORKER_PROGRAM) for worker cores 1..N-1..."; \
		case "$(ULX3S_WORKER_PROGRAM)" in \
			*.a4) \
				$(ACT4C) $(if $(filter 1,$(ULX3S_ENABLE_FPU)),--hw-fpu,) -I "$(dir $(ULX3S_WORKER_PROGRAM))" -I $(LIB_DIR) "$(ULX3S_WORKER_PROGRAM)" -o "$(ULX3S_BLD)/worker.asm" && \
				$(MR4ASM) -I $(LIB_DIR) "$(ULX3S_BLD)/worker.asm" --hex -o "$(ULX3S_BLD)/worker_image.hex" -l "$(ULX3S_BLD)/worker.lst" ;; \
			*) \
				$(MR4ASM) -I $(LIB_DIR) "$(ULX3S_WORKER_PROGRAM)" --hex -o "$(ULX3S_BLD)/worker_image.hex" -l "$(ULX3S_BLD)/worker.lst" ;; \
		esac; \
	fi
	@echo "==> Generating SystemVerilog ($(ULX3S_BLD)/$(ULX3S_SV))..."
	@cd $(ROHD_DIR) && $(DART) run bin/generate.dart \
		--hex system_image.hex \
		--out "$(CURDIR)/$(ULX3S_BLD)" \
		--clk-mhz "$(ULX3S_CLOCK_MHZ)" \
		--mem-words "$(ULX3S_MEM_WORDS)" \
		--worker-mem-words "$(ULX3S_WORKER_MEM_WORDS)" \
		--noc-cores "$(ULX3S_NOC_CORES)" \
		--noc-topology "$(ULX3S_NOC_TOPOLOGY)" \
		$(if $(filter-out 0,$(ULX3S_MESH_COLS)),--mesh-cols "$(ULX3S_MESH_COLS)",) \
		$(if $(filter-out 0,$(ULX3S_MESH_ROWS)),--mesh-rows "$(ULX3S_MESH_ROWS)",) \
		$(if $(filter 1,$(ULX3S_PIPELINE_ROUTER)),--pipeline-router,) \
		--noc-channels "$(ULX3S_NOC_CHANNELS)" \
		--noc-fifo-depth "$(ULX3S_NOC_FIFO_DEPTH)" \
		$(if $(filter 1,$(ULX3S_SDRAM_CACHE)),--sdram-cache --cache-lines "$(ULX3S_CACHE_LINES)",) \
		$(if $(filter 1,$(ULX3S_ENABLE_SPI)),--enable-spi,) \
		$(if $(filter-out 0 none,$(ULX3S_ENABLE_MATH)),--enable-math "$(ULX3S_ENABLE_MATH)",) \
		$(if $(filter 1,$(ULX3S_ENABLE_FPU)),--enable-fpu,) \
		$(if $(filter 1,$(ULX3S_ENABLE_5STAGE)),--enable-5stage,) \
		$(if $(filter 5 7,$(ULX3S_PIPELINE_DEPTH)),--pipeline-depth $(ULX3S_PIPELINE_DEPTH),) \
		$(if $(filter-out 0,$(ULX3S_BTB_ENTRIES)),--btb-entries "$(ULX3S_BTB_ENTRIES)",) \
		$(if $(ULX3S_WORKER_PROGRAM),--worker-hex worker_image.hex,)
	@$(DOT_CLEAN_CMD)

ulx3s-bit: generate-ulx3s
	@echo "==> Synthesizing with Yosys (log: $(ULX3S_BLD)/yosys.log)..."
	@cd $(ULX3S_BLD) && $(YOSYS) -q -l yosys.log \
		-p "read_verilog -sv $(ULX3S_SV); synth_ecp5 -top $(ULX3S_TOP) -json ulx3s_top_rohd.json"
	@grep -E "DP16KD|LUT4|TRELLIS_FF" $(ULX3S_BLD)/yosys.log | tail -5 || true
	@echo "==> Placing and routing for ECP5-$(ULX3S_DEVICE) (log: $(ULX3S_BLD)/nextpnr.log)..."
	@cd $(ULX3S_BLD) && $(NEXTPNR_ECP5) -q --$(ULX3S_DEVICE) --package $(ULX3S_PACKAGE) \
		--lpf "$(CURDIR)/$(ULX3S_LPF)" --json ulx3s_top_rohd.json \
		--placer-heap-timingweight 25 --placer-heap-critexp 3 \
		--textcfg ulx3s_top_rohd.config --freq $(ULX3S_CLOCK_MHZ) -l nextpnr.log
	@cd $(ULX3S_BLD) && $(ECPPACK) --compress ulx3s_top_rohd.config ulx3s_top_rohd.bit
	@grep "Max frequency for clock" $(ULX3S_BLD)/nextpnr.log | tail -1
	@echo "==> Bitstream ready: $(ULX3S_BIT)"
	@$(DOT_CLEAN_CMD)

ulx3s-mr4os:
	@"$(MAKE)" ulx3s-bit \
		ULX3S_PROGRAM=mr4src/act4/os/os_main.a4 \
		ULX3S_WORKER_PROGRAM=mr4src/asm/worker_stub.asm \
		ULX3S_NOC_CORES=4 \
		ULX3S_NOC_FIFO_DEPTH=64 \
		ULX3S_SDRAM_CACHE=1 \
		ULX3S_ENABLE_SPI=1 \
		ULX3S_ENABLE_MATH=all \
		ULX3S_MEM_WORDS=65536 \
		ULX3S_WORKER_MEM_WORDS=2048 \
		ULX3S_CLOCK_MHZ=72

ulx3s-mr4os-bootos: $(OS_BUILD)/bootos.asm
	@"$(MAKE)" ulx3s-bit \
		ULX3S_PROGRAM=$(OS_BUILD)/bootos.asm \
		ULX3S_WORKER_PROGRAM=mr4src/asm/worker_stub.asm \
		ULX3S_NOC_CORES=4 \
		ULX3S_NOC_FIFO_DEPTH=64 \
		ULX3S_SDRAM_CACHE=1 \
		ULX3S_ENABLE_SPI=1 \
		ULX3S_ENABLE_MATH=all \
		ULX3S_MEM_WORDS=8192 \
		ULX3S_WORKER_MEM_WORDS=2048 \
		ULX3S_CLOCK_MHZ=72

ulx3s-mesh16-mr4os:
	@"$(MAKE)" ulx3s-bit \
		ULX3S_PROGRAM=mr4src/act4/os/os_main.a4 \
		ULX3S_WORKER_PROGRAM=mr4src/asm/worker_stub.asm \
		ULX3S_NOC_CORES=16 \
		ULX3S_NOC_TOPOLOGY=mesh \
		ULX3S_MESH_COLS=4 \
		ULX3S_MESH_ROWS=4 \
		ULX3S_PIPELINE_ROUTER=1 \
		ULX3S_NOC_FIFO_DEPTH=64 \
		ULX3S_SDRAM_CACHE=1 \
		ULX3S_ENABLE_SPI=1 \
		ULX3S_ENABLE_MATH=core0 \
		ULX3S_MEM_WORDS=65536 \
		ULX3S_WORKER_MEM_WORDS=2048 \
		ULX3S_CLOCK_MHZ=72

ulx3s-mesh32:
	@"$(MAKE)" ulx3s-bit \
		ULX3S_PROGRAM=mr4src/asm/stress_manycore_master.asm \
		ULX3S_WORKER_PROGRAM=mr4src/asm/stress_manycore_worker.asm \
		ULX3S_NOC_CORES=32 \
		ULX3S_NOC_TOPOLOGY=mesh \
		ULX3S_MESH_COLS=8 \
		ULX3S_MESH_ROWS=4 \
		ULX3S_PIPELINE_ROUTER=0 \
		ULX3S_MEM_WORDS=2048 \
		ULX3S_WORKER_MEM_WORDS=2048 \
		ULX3S_CLOCK_MHZ=72

ulx3s-mesh40:
	@"$(MAKE)" ulx3s-bit \
		ULX3S_PROGRAM=mr4src/asm/stress_manycore_master.asm \
		ULX3S_WORKER_PROGRAM=mr4src/asm/stress_manycore_worker.asm \
		ULX3S_NOC_CORES=40 \
		ULX3S_NOC_TOPOLOGY=mesh \
		ULX3S_MESH_COLS=8 \
		ULX3S_MESH_ROWS=5 \
		ULX3S_PIPELINE_ROUTER=0 \
		ULX3S_MEM_WORDS=2048 \
		ULX3S_WORKER_MEM_WORDS=2048 \
		ULX3S_CLOCK_MHZ=72

ulx3s-mr4os-8core:
	@"$(MAKE)" ulx3s-bit \
		ULX3S_PROGRAM=mr4src/act4/os/os_main.a4 \
		ULX3S_WORKER_PROGRAM=mr4src/asm/worker_stub.asm \
		ULX3S_NOC_CORES=8 \
		ULX3S_SDRAM_CACHE=1 \
		ULX3S_ENABLE_SPI=1 \
		ULX3S_ENABLE_MATH=all \
		ULX3S_MEM_WORDS=65536 \
		ULX3S_WORKER_MEM_WORDS=2048 \
		ULX3S_CLOCK_MHZ=72

ulx3s-mr4os-16core:
	@"$(MAKE)" ulx3s-bit \
		ULX3S_PROGRAM=mr4src/act4/os/os_main.a4 \
		ULX3S_WORKER_PROGRAM=mr4src/asm/worker_stub.asm \
		ULX3S_NOC_CORES=16 \
		ULX3S_SDRAM_CACHE=1 \
		ULX3S_ENABLE_SPI=1 \
		ULX3S_ENABLE_MATH=core0 \
		ULX3S_MEM_WORDS=32768 \
		ULX3S_WORKER_MEM_WORDS=2048 \
		ULX3S_CLOCK_MHZ=60

ulx3s-manycore-48:
	@"$(MAKE)" ulx3s-bit \
		ULX3S_PROGRAM=mr4src/asm/stress_manycore_master.asm \
		ULX3S_WORKER_PROGRAM=mr4src/asm/stress_manycore_worker.asm \
		ULX3S_NOC_CORES=48 \
		ULX3S_MEM_WORDS=2048 \
		ULX3S_WORKER_MEM_WORDS=2048 \
		ULX3S_CLOCK_MHZ=72

ulx3s-manycore-56:
	@"$(MAKE)" ulx3s-bit \
		ULX3S_PROGRAM=mr4src/asm/stress_manycore_master.asm \
		ULX3S_WORKER_PROGRAM=mr4src/asm/stress_manycore_worker.asm \
		ULX3S_NOC_CORES=56 \
		ULX3S_MEM_WORDS=2048 \
		ULX3S_WORKER_MEM_WORDS=2048 \
		ULX3S_CLOCK_MHZ=60

ulx3s-timing:
	@if [ ! -f "$(ULX3S_BLD)/nextpnr.log" ]; then \
		echo "[FAIL] $(ULX3S_BLD)/nextpnr.log not found: run 'make ulx3s-bit' first."; exit 1; \
	fi
	@grep "Max frequency for clock" $(ULX3S_BLD)/nextpnr.log | tail -1
	@sed -n '/Critical path report for clock/,/^Info: *$$/p' $(ULX3S_BLD)/nextpnr.log | \
		awk '$$2=="clk-to-q" || $$2=="logic" || $$2=="routing" || $$2=="setup" { \
			n = $$6; if (length(n) > 90) n = substr(n, 1, 90) "..."; \
			printf "%-9s %6s %7s  %s\n", $$2, $$3, $$4, n }'

ulx3s-prog:
	@if [ ! -f "$(ULX3S_BIT)" ]; then \
		echo "[FAIL] $(ULX3S_BIT) not found: run 'make ulx3s-bit' first."; exit 1; \
	fi
	$(OPENFPGALOADER) -b ulx3s "$(ULX3S_BIT)"

ulx3s-flash:
	@if [ ! -f "$(ULX3S_BIT)" ]; then \
		echo "[FAIL] $(ULX3S_BIT) not found: run 'make ulx3s-bit' first."; exit 1; \
	fi
	$(OPENFPGALOADER) -b ulx3s -f "$(ULX3S_BIT)"

ulx3s-term:
	@if [ -z "$(ULX3S_PORT)" ]; then \
		echo "[FAIL] No USB serial port found: connect the ULX3S, or pass ULX3S_PORT=/dev/..."; exit 1; \
	fi
	@$(PYTHON) $(ROHD_DIR)/boards/ulx3s/ulx3s_term.py "$(ULX3S_PORT)" $(ULX3S_BAUD)

term: ulx3s-term

# ------------------------------------------------------------------------------
# Colorlight 5A-75B rev 8.0 (ECP5-25F) FPGA Bring-Up & Build Targets (Track CL5)
# ------------------------------------------------------------------------------

cl5-detect:
	$(OPENFPGALOADER) -c $(CL5_CABLE) --detect

cl5-blinky: | $(CL5_BLD)
	@echo "==> Synthesizing Colorlight 5A-75B rev 8.0 blinky ($(CL5_BLINKY_SV))..."
	@cd $(CL5_BLD) && $(YOSYS) -q -l blinky_yosys.log \
		-p "read_verilog -sv $(CURDIR)/$(CL5_BLINKY_SV); synth_ecp5 -top cl5_blinky -json cl5_blinky.json"
	@grep -E "DP16KD|DPR16X4|LUT4|TRELLIS_FF|IOLOGIC" $(CL5_BLD)/blinky_yosys.log | tail -10 || true
	@echo "==> Placing and routing for ECP5-$(CL5_DEVICE) $(CL5_PACKAGE) speed $(CL5_SPEED)..."
	@cd $(CL5_BLD) && $(NEXTPNR_ECP5) -q --$(CL5_DEVICE) --package $(CL5_PACKAGE) --speed $(CL5_SPEED) \
		--lpf "$(CURDIR)/$(CL5_BLINKY_LPF)" --json cl5_blinky.json \
		--textcfg cl5_blinky.config --freq 25 -l blinky_nextpnr.log
	@cd $(CL5_BLD) && $(ECPPACK) --compress cl5_blinky.config cl5_blinky.bit
	@grep "Max frequency for clock" $(CL5_BLD)/blinky_nextpnr.log | tail -1
	@echo "==> Colorlight blinky bitstream ready: $(CL5_BLINKY_BIT)"
	@$(DOT_CLEAN_CMD)

cl5-blinky-prog:
	@if [ ! -f "$(CL5_BLINKY_BIT)" ]; then \
		echo "[FAIL] $(CL5_BLINKY_BIT) not found: run 'make cl5-blinky' first."; exit 1; \
	fi
	$(OPENFPGALOADER) -c $(CL5_CABLE) "$(CL5_BLINKY_BIT)"

cl5-uart-test: | $(CL5_BLD)
	@echo "==> Synthesizing Colorlight 5A-75B rev 8.0 J19 UART test ($(CL5_UART_SV), $(CL5_BAUD) baud)..."
	@cd $(CL5_BLD) && $(YOSYS) -q -l uart_yosys.log \
		-p "read_verilog -sv $(CURDIR)/$(CL5_UART_SV); chparam -set BAUD $(CL5_BAUD) cl5_uart_test; synth_ecp5 -top cl5_uart_test -json cl5_uart_test.json"
	@grep -E "DP16KD|DPR16X4|LUT4|TRELLIS_FF|IOLOGIC" $(CL5_BLD)/uart_yosys.log | tail -10 || true
	@echo "==> Placing and routing for ECP5-$(CL5_DEVICE) $(CL5_PACKAGE) speed $(CL5_SPEED)..."
	@cd $(CL5_BLD) && $(NEXTPNR_ECP5) -q --$(CL5_DEVICE) --package $(CL5_PACKAGE) --speed $(CL5_SPEED) \
		--lpf "$(CURDIR)/$(CL5_LPF)" --json cl5_uart_test.json \
		--textcfg cl5_uart_test.config --freq 25 -l uart_nextpnr.log
	@cd $(CL5_BLD) && $(ECPPACK) --compress cl5_uart_test.config cl5_uart_test.bit
	@grep "Max frequency for clock" $(CL5_BLD)/uart_nextpnr.log | tail -1
	@echo "==> Colorlight UART test bitstream ready: $(CL5_UART_BIT)"
	@$(DOT_CLEAN_CMD)

cl5-uart-prog:
	@if [ ! -f "$(CL5_UART_BIT)" ]; then \
		echo "[FAIL] $(CL5_UART_BIT) not found: run 'make cl5-uart-test' first."; exit 1; \
	fi
	$(OPENFPGALOADER) -c $(CL5_CABLE) "$(CL5_UART_BIT)"

generate-cl5: setup | $(CL5_BLD)
	@echo "==> Building $(CL5_PROGRAM) for Colorlight 5A-75B rev 8.0 block RAM..."
	@case "$(CL5_PROGRAM)" in \
		*.a4) \
			$(ACT4C) $(if $(filter 1,$(CL5_ENABLE_FPU)),--hw-fpu,) -I "$(dir $(CL5_PROGRAM))" -I $(LIB_DIR) "$(CL5_PROGRAM)" -o "$(CL5_BLD)/program.asm" && \
			$(MR4ASM) -I $(LIB_DIR) "$(CL5_BLD)/program.asm" --hex -o "$(CL5_BLD)/system_image.hex" -l "$(CL5_BLD)/program.lst" ;; \
		*) \
			$(MR4ASM) -I $(LIB_DIR) "$(CL5_PROGRAM)" --hex -o "$(CL5_BLD)/system_image.hex" -l "$(CL5_BLD)/program.lst" ;; \
	esac
	@if [ -n "$(CL5_WORKER_PROGRAM)" ]; then \
		echo "==> Building worker $(CL5_WORKER_PROGRAM) for worker cores 1..N-1..."; \
		case "$(CL5_WORKER_PROGRAM)" in \
			*.a4) \
				$(ACT4C) $(if $(filter 1,$(CL5_ENABLE_FPU)),--hw-fpu,) -I "$(dir $(CL5_WORKER_PROGRAM))" -I $(LIB_DIR) "$(CL5_WORKER_PROGRAM)" -o "$(CL5_BLD)/worker.asm" && \
				$(MR4ASM) -I $(LIB_DIR) "$(CL5_BLD)/worker.asm" --hex -o "$(CL5_BLD)/worker_image.hex" -l "$(CL5_BLD)/worker.lst" ;; \
			*) \
				$(MR4ASM) -I $(LIB_DIR) "$(CL5_WORKER_PROGRAM)" --hex -o "$(CL5_BLD)/worker_image.hex" -l "$(CL5_BLD)/worker.lst" ;; \
		esac; \
	fi
	@echo "==> Generating SystemVerilog ($(CL5_BLD)/$(CL5_SV))..."
	@cd $(ROHD_DIR) && $(DART) run bin/generate_cl5.dart \
		--hex system_image.hex \
		--out "$(CURDIR)/$(CL5_BLD)" \
		--clk-mhz "$(CL5_CLOCK_MHZ)" \
		--baud "$(CL5_BAUD)" \
		--mem-words "$(CL5_MEM_WORDS)" \
		--worker-mem-words "$(CL5_WORKER_MEM_WORDS)" \
		--noc-cores "$(CL5_NOC_CORES)" \
		--noc-topology "$(CL5_NOC_TOPOLOGY)" \
		$(if $(filter-out 0,$(CL5_MESH_COLS)),--mesh-cols "$(CL5_MESH_COLS)",) \
		$(if $(filter-out 0,$(CL5_MESH_ROWS)),--mesh-rows "$(CL5_MESH_ROWS)",) \
		$(if $(filter 1,$(CL5_PIPELINE_ROUTER)),--pipeline-router,) \
		--noc-channels "$(CL5_NOC_CHANNELS)" \
		--noc-fifo-depth "$(CL5_NOC_FIFO_DEPTH)" \
		$(if $(filter 1,$(CL5_SDRAM_CACHE)),--enable-sdram-cache --cache-lines "$(CL5_CACHE_LINES)",) \
		$(if $(filter-out 0 none,$(CL5_ENABLE_MATH)),--enable-math "$(CL5_ENABLE_MATH)",) \
		$(if $(filter 1,$(CL5_ENABLE_FPU)),--enable-fpu,) \
		$(if $(filter 1,$(CL5_ENABLE_ETH)),--enable-eth --eth-rx-delay-taps "$(CL5_ETH_RX_DELAY_TAPS)",) \
		$(if $(filter 1,$(CL5_ENABLE_5STAGE)),--enable-5stage,) \
		$(if $(filter 5 7,$(CL5_PIPELINE_DEPTH)),--pipeline-depth $(CL5_PIPELINE_DEPTH),) \
		$(if $(filter-out 0,$(CL5_BTB_ENTRIES)),--btb-entries "$(CL5_BTB_ENTRIES)",) \
		$(if $(CL5_WORKER_PROGRAM),--worker-hex worker_image.hex,)
	@$(DOT_CLEAN_CMD)

cl5-bit: generate-cl5
	@echo "==> Synthesizing $(CL5_TOP) with Yosys (log: $(CL5_BLD)/yosys.log)..."
	@cd $(CL5_BLD) && $(YOSYS) -q -l yosys.log \
		-p "read_verilog -sv $(CL5_SV); synth_ecp5 -top $(CL5_TOP) -json cl5_top_rohd.json"
	@grep -E "DP16KD|DPR16X4|LUT4|TRELLIS_FF|IOLOGIC" $(CL5_BLD)/yosys.log | tail -10 || true
	@echo "==> Placing and routing for ECP5-$(CL5_DEVICE) $(CL5_PACKAGE) speed $(CL5_SPEED) (log: $(CL5_BLD)/nextpnr.log)..."
	@cd $(CL5_BLD) && $(NEXTPNR_ECP5) -q --$(CL5_DEVICE) --package $(CL5_PACKAGE) --speed $(CL5_SPEED) \
		--lpf "$(CURDIR)/$(CL5_LPF)" --json cl5_top_rohd.json \
		--placer-heap-timingweight 25 --placer-heap-critexp 3 \
		--textcfg cl5_top_rohd.config --freq $(CL5_CLOCK_MHZ) -l nextpnr.log
	@cd $(CL5_BLD) && $(ECPPACK) --compress cl5_top_rohd.config cl5_top_rohd.bit
	@grep "Max frequency for clock" $(CL5_BLD)/nextpnr.log | tail -1
	@echo "==> Colorlight bitstream ready: $(CL5_BIT)"
	@$(DOT_CLEAN_CMD)

cl5-mr4os:
	@"$(MAKE)" cl5-bit \
		CL5_PROGRAM=mr4src/act4/os/os_main_thin.a4 \
		CL5_WORKER_PROGRAM=mr4src/asm/worker_stub.asm \
		CL5_NOC_CORES=4 \
		CL5_SDRAM_CACHE=1 \
		CL5_MEM_WORDS=32768 \
		CL5_WORKER_MEM_WORDS=2048 \
		CL5_CLOCK_MHZ=48

cl5-sdram-8core:
	@"$(MAKE)" cl5-bit \
		CL5_PROGRAM=mr4src/asm/bootos_thin.asm \
		CL5_WORKER_PROGRAM=mr4src/asm/worker_stub.asm \
		CL5_NOC_CORES=8 \
		CL5_SDRAM_CACHE=1 \
		CL5_ENABLE_ETH=1 \
		CL5_MEM_WORDS=4096 \
		CL5_WORKER_MEM_WORDS=2048 \
		CL5_CLOCK_MHZ=72

cl5-timing:
	@if [ ! -f "$(CL5_BLD)/nextpnr.log" ]; then \
		echo "[FAIL] $(CL5_BLD)/nextpnr.log not found: run 'make cl5-bit' first."; exit 1; \
	fi
	@grep "Max frequency for clock" $(CL5_BLD)/nextpnr.log | tail -1
	@sed -n '/Critical path report for clock/,/^Info: *$$/p' $(CL5_BLD)/nextpnr.log | \
		awk '$$2=="clk-to-q" || $$2=="logic" || $$2=="routing" || $$2=="setup" { \
			n = $$6; if (length(n) > 90) n = substr(n, 1, 90) "..."; \
			printf "%-9s %6s %7s  %s\n", $$2, $$3, $$4, n }'

cl5-prog:
	@if [ ! -f "$(CL5_BIT)" ]; then \
		echo "[FAIL] $(CL5_BIT) not found: run 'make cl5-bit' first."; exit 1; \
	fi
	$(OPENFPGALOADER) -c $(CL5_CABLE) "$(CL5_BIT)"

cl5-flash:
	@if [ ! -f "$(CL5_BIT)" ]; then \
		echo "[FAIL] $(CL5_BIT) not found: run 'make cl5-bit' first."; exit 1; \
	fi
	$(OPENFPGALOADER) -c $(CL5_CABLE) -f "$(CL5_BIT)"

cl5-term:
	@if [ -z "$(CL5_PORT)" ]; then \
		echo "[FAIL] No USB serial port found: connect the J19 USB-UART adapter, or pass CL5_PORT=/dev/..."; exit 1; \
	fi
	@$(PYTHON) $(ROHD_DIR)/boards/ulx3s/ulx3s_term.py "$(CL5_PORT)" $(CL5_BAUD)

# ------------------------------------------------------------------------------
# ASIC RTL Generation & Structural Preflight (Road to OpenROAD, Track D.2)
# ------------------------------------------------------------------------------

$(ASIC_BLD):
	mkdir -p $(ASIC_BLD)

generate-asic: setup | $(ASIC_BLD)
	@echo "==> Assembling ASIC Boot ROM ($(ASIC_BOOT_PROGRAM)) -> $(ASIC_BLD)/boot_rom.hex..."
	@case "$(ASIC_BOOT_PROGRAM)" in \
		*.a4) \
			$(ACT4C) -I "$(dir $(ASIC_BOOT_PROGRAM))" -I $(LIB_DIR) "$(ASIC_BOOT_PROGRAM)" -o "$(ASIC_BLD)/boot_rom.asm" && \
			$(MR4ASM) -I $(LIB_DIR) "$(ASIC_BLD)/boot_rom.asm" --hex -o "$(ASIC_BLD)/boot_rom.hex" -l "$(ASIC_BLD)/boot_rom.lst" ;; \
		*) \
			$(MR4ASM) -I $(LIB_DIR) "$(ASIC_BOOT_PROGRAM)" --hex -o "$(ASIC_BLD)/boot_rom.hex" -l "$(ASIC_BLD)/boot_rom.lst" ;; \
	esac
	@echo "==> Generating ASIC SystemVerilog ($(ASIC_SV))..."
	@cd $(ROHD_DIR) && $(DART) run bin/generate_asic.dart \
		--boot-hex "$(CURDIR)/$(ASIC_BLD)/boot_rom.hex" \
		--boot-rom-base "$(ASIC_BOOT_ROM_BASE)" \
		--boot-rom-words "$(ASIC_BOOT_ROM_WORDS)" \
		--out "$(CURDIR)/$(ASIC_BLD)" \
		--mem-target "$(ASIC_MEM_TARGET)" \
		--mem-words "$(ASIC_MEM_WORDS)" \
		--mem-latency "$(ASIC_MEM_LATENCY)" \
		--clk-mhz "$(ASIC_CLOCK_MHZ)" \
		--uart-divisor "$(ASIC_UART_DIVISOR)" \
		$(if $(filter 1,$(ASIC_ENABLE_SPI)),--enable-spi,) \
		$(if $(filter 1,$(ASIC_ENABLE_MATH)),--enable-math,) \
		$(if $(filter 1,$(ASIC_ENABLE_FPU)),--enable-fpu,) \
		$(if $(filter 1,$(ASIC_ENABLE_5STAGE)),--enable-5stage,) \
		$(if $(filter 5 7 8,$(ASIC_PIPELINE_DEPTH)),--pipeline-depth $(ASIC_PIPELINE_DEPTH),) \
		$(if $(filter-out 0,$(ASIC_BTB_ENTRIES)),--btb-entries "$(ASIC_BTB_ENTRIES)",)
	@$(DOT_CLEAN_CMD)

asic-check: generate-asic
	@echo "==> Checking $(ASIC_SV) for forbidden FPGA/ECP5 primitives..."
	@if grep -n -E "EHXPLLL|ODDRX1F|ram_style|syn_useioff|\\\$$readmemh" "$(ASIC_SV)"; then \
		echo "[FAIL] Forbidden FPGA primitive or \$$readmemh found in $(ASIC_SV)!"; exit 1; \
	fi
	@echo "==> Running Yosys ASIC structural preflight (log: $(ASIC_BLD)/asic_check.log)..."
	@$(YOSYS) -l "$(ASIC_BLD)/asic_check.log" \
		-p "read_verilog -sv -DSYNTHESIS $(ASIC_SV); hierarchy -check -top $(ASIC_TOP); proc; opt; check -assert; stat" | tail -n 35
	@echo "==> [PASS] ASIC structural preflight clean: $(ASIC_SV)"
	@$(DOT_CLEAN_CMD)

# End-to-end OpenROAD-flow-scripts RTL-to-GDS flow.
# Defaults to standalone flop-RAM mode (1024w) when running public-PDK dry runs
# without foundry SRAM macros; override ASIC_MEM_TARGET=sram when supplying LEF/LIB.
asic-flow:
	@"$(MAKE)" generate-asic \
		ASIC_MEM_TARGET="$(if $(filter command line,$(origin ASIC_MEM_TARGET)),$(ASIC_MEM_TARGET),flop)" \
		ASIC_MEM_WORDS="$(if $(filter command line,$(origin ASIC_MEM_WORDS)),$(ASIC_MEM_WORDS),1024)"
	@mkdir -p "$(ASIC_BLD)/orfs"
	@if [ "$(ORFS_USE_DOCKER)" = "1" ]; then \
		command -v docker >/dev/null 2>&1 || { \
			echo "[FAIL] docker not found in PATH. See GettingStarted.md for Docker + ORFS setup."; exit 1; \
		}; \
		HOST_ROOT="$(CURDIR)"; \
		if command -v cygpath >/dev/null 2>&1; then \
			HOST_ROOT="$$(cygpath -w "$(CURDIR)")"; \
		fi; \
		DOCKER_USER_FLAG=""; \
		if [ "$$(uname -s)" = "Linux" ]; then \
			DOCKER_USER_FLAG="-u $$(id -u):$$(id -g)"; \
		fi; \
		echo "==> Running ORFS ($(ASIC_PLATFORM), target=$(ORFS_TARGET)) in Docker ($(ORFS_DOCKER_IMAGE))..."; \
		MSYS_NO_PATHCONV=1 docker run --rm $$DOCKER_USER_FLAG \
			-v "$$HOST_ROOT:/work/mr4" \
			"$(ORFS_DOCKER_IMAGE)" \
			bash -c 'cd /OpenROAD-flow-scripts && [ -f ./env.sh ] && source ./env.sh; exec make -C /OpenROAD-flow-scripts/flow DESIGN_CONFIG=/work/mr4/asic/mr4/config.mk WORK_HOME=/work/mr4/build/asic/orfs PLATFORM="$(ASIC_PLATFORM)" $(ORFS_EXTRA_ARGS) $(ORFS_TARGET)'; \
	else \
		if [ ! -f "$(ORFS_ROOT)/flow/Makefile" ]; then \
			echo "[FAIL] ORFS Makefile not found at $(ORFS_ROOT)/flow/Makefile (set ORFS_ROOT or ORFS_USE_DOCKER=1)."; exit 1; \
		fi; \
		echo "==> Running native ORFS ($(ASIC_PLATFORM), target=$(ORFS_TARGET)) from $(ORFS_ROOT)..."; \
		bash -c 'cd "$(ORFS_ROOT)" && [ -f ./env.sh ] && source ./env.sh; exec "$(MAKE)" -C "$(ORFS_ROOT)/flow" DESIGN_CONFIG="$(CURDIR)/asic/mr4/config.mk" WORK_HOME="$(CURDIR)/$(ASIC_BLD)/orfs" PLATFORM="$(ASIC_PLATFORM)" $(ORFS_EXTRA_ARGS) $(ORFS_TARGET)'; \
	fi
	@echo "==> ORFS outputs under: $(ASIC_BLD)/orfs/results/$(ASIC_PLATFORM)/$(ASIC_TOP)/base/"
	@$(DOT_CLEAN_CMD)

# ------------------------------------------------------------------------------
# Hierarchical Multi-Core ASIC Tile Macro & Cluster Flow (Track D.4)
# ------------------------------------------------------------------------------

$(ASIC_TILE_BLD):
	mkdir -p $(ASIC_TILE_BLD)

generate-asic-tile: setup | $(ASIC_TILE_BLD)
	@echo "==> Assembling unified Tile Boot ROM ($(ASIC_TILE_BOOT_PROGRAM)) -> $(ASIC_TILE_BLD)/tile_boot.hex..."
	@$(MR4ASM) -I $(LIB_DIR) "$(ASIC_TILE_BOOT_PROGRAM)" --hex -o "$(ASIC_TILE_BLD)/tile_boot.hex" -l "$(ASIC_TILE_BLD)/tile_boot.lst"
	@echo "==> Generating mr4_tile.sv, hierarchical $(ASIC_QUAD_TOP).sv, and $(ASIC_QUAD_TOP)_sim.sv..."
	@cd $(ROHD_DIR) && $(DART) run bin/generate_asic_tile.dart \
		--boot-hex "$(CURDIR)/$(ASIC_TILE_BLD)/tile_boot.hex" \
		--boot-rom-base "$(ASIC_BOOT_ROM_BASE)" \
		--boot-rom-words "$(ASIC_BOOT_ROM_WORDS)" \
		--out "$(CURDIR)/$(ASIC_TILE_BLD)" \
		--mem-target "$(if $(filter command line,$(origin ASIC_MEM_TARGET)),$(ASIC_MEM_TARGET),flop)" \
		--mem-words "$(if $(filter command line,$(origin ASIC_MEM_WORDS)),$(ASIC_MEM_WORDS),1024)" \
		--mem-latency "$(ASIC_MEM_LATENCY)" \
		--clk-mhz "$(ASIC_CLOCK_MHZ)" \
		--uart-divisor "$(ASIC_UART_DIVISOR)" \
		--num-tiles "$(ASIC_TILE_CORES)" \
		--noc-fifo-depth "$(ASIC_TILE_NOC_FIFO)" \
		--top-name "$(ASIC_QUAD_TOP)" \
		$(if $(filter 1,$(ASIC_ENABLE_MATH)),--enable-math,) \
		$(if $(filter 1,$(ASIC_ENABLE_FPU)),--enable-fpu,) \
		$(if $(filter 1,$(ASIC_ENABLE_5STAGE)),--enable-5stage,) \
		$(if $(filter 5 7 8,$(ASIC_PIPELINE_DEPTH)),--pipeline-depth $(ASIC_PIPELINE_DEPTH),) \
		$(if $(filter-out 0,$(ASIC_BTB_ENTRIES)),--btb-entries "$(ASIC_BTB_ENTRIES)",)
	@$(DOT_CLEAN_CMD)

asic-tile-check: generate-asic-tile
	@echo "==> Checking $(ASIC_TILE_BLD)/mr4_tile.sv and $(ASIC_TILE_BLD)/$(ASIC_QUAD_TOP).sv for forbidden FPGA primitives..."
	@if grep -n -E "EHXPLLL|ODDRX1F|ram_style|syn_useioff|\\\$$readmemh" "$(ASIC_TILE_BLD)/mr4_tile.sv" "$(ASIC_TILE_BLD)/$(ASIC_QUAD_TOP).sv"; then \
		echo "[FAIL] Forbidden FPGA primitive or \$$readmemh found in tile ASIC RTL!"; exit 1; \
	fi
	@echo "==> Running Yosys preflight on mr4_tile (log: $(ASIC_TILE_BLD)/tile_check.log)..."
	@$(YOSYS) -l "$(ASIC_TILE_BLD)/tile_check.log" \
		-p "read_verilog -sv -DSYNTHESIS $(ASIC_TILE_BLD)/mr4_tile.sv; hierarchy -check -top mr4_tile; proc; opt; check -assert; stat" | tail -n 25
	@echo "==> Running Yosys preflight on hierarchical $(ASIC_QUAD_TOP) (log: $(ASIC_TILE_BLD)/quad_check.log)..."
	@$(YOSYS) -l "$(ASIC_TILE_BLD)/quad_check.log" \
		-p "read_verilog -sv -DSYNTHESIS $(ASIC_TILE_BLD)/$(ASIC_QUAD_TOP).sv; hierarchy -check -top $(ASIC_QUAD_TOP); proc; opt; check -assert; stat" | tail -n 20
	@echo "==> [PASS] Hierarchical mr4_tile + $(ASIC_QUAD_TOP) ASIC structural preflight clean!"
	@$(DOT_CLEAN_CMD)

# Step 1 (Track D.4): Harden 1x reusable `mr4_tile` macro and export LEF/LIB/GDS abstracts.
asic-tile-flow:
	@"$(MAKE)" generate-asic-tile \
		ASIC_MEM_TARGET="$(if $(filter command line,$(origin ASIC_MEM_TARGET)),$(ASIC_MEM_TARGET),flop)" \
		ASIC_MEM_WORDS="$(if $(filter command line,$(origin ASIC_MEM_WORDS)),$(ASIC_MEM_WORDS),1024)"
	@mkdir -p "$(ASIC_BLD)/orfs"
	@if [ "$(ORFS_USE_DOCKER)" = "1" ]; then \
		command -v docker >/dev/null 2>&1 || { \
			echo "[FAIL] docker not found in PATH. See GettingStarted.md for Docker + ORFS setup."; exit 1; \
		}; \
		HOST_ROOT="$(CURDIR)"; \
		if command -v cygpath >/dev/null 2>&1; then \
			HOST_ROOT="$$(cygpath -w "$(CURDIR)")"; \
		fi; \
		DOCKER_USER_FLAG=""; \
		if [ "$$(uname -s)" = "Linux" ]; then \
			DOCKER_USER_FLAG="-u $$(id -u):$$(id -g)"; \
		fi; \
		echo "==> Hardening reusable mr4_tile macro ($(ASIC_PLATFORM)) in Docker ($(ORFS_DOCKER_IMAGE))..."; \
		MSYS_NO_PATHCONV=1 docker run --rm $$DOCKER_USER_FLAG \
			-v "$$HOST_ROOT:/work/mr4" \
			"$(ORFS_DOCKER_IMAGE)" \
			bash -c 'cd /OpenROAD-flow-scripts && [ -f ./env.sh ] && source ./env.sh; exec make -C /OpenROAD-flow-scripts/flow DESIGN_CONFIG=/work/mr4/asic/mr4_tile/config.mk WORK_HOME=/work/mr4/build/asic/orfs PLATFORM="$(ASIC_PLATFORM)" $(ORFS_EXTRA_ARGS) finish generate_abstract'; \
	else \
		bash -c 'cd "$(ORFS_ROOT)" && [ -f ./env.sh ] && source ./env.sh; exec "$(MAKE)" -C "$(ORFS_ROOT)/flow" DESIGN_CONFIG="$(CURDIR)/asic/mr4_tile/config.mk" WORK_HOME="$(CURDIR)/$(ASIC_BLD)/orfs" PLATFORM="$(ASIC_PLATFORM)" $(ORFS_EXTRA_ARGS) finish generate_abstract'; \
	fi
	@echo "==> Hardened mr4_tile abstracts ready under: $(ASIC_BLD)/orfs/results/$(ASIC_PLATFORM)/mr4_tile/base/"
	@$(DOT_CLEAN_CMD)

# Step 2 (Track D.4): Assemble 4-tile hierarchical `mr4_quad_top` chip from hardened `mr4_tile` macro.
asic-quad-flow:
	@if [ ! -f "$(ASIC_BLD)/orfs/results/$(ASIC_PLATFORM)/mr4_tile/base/mr4_tile.lef" ] || \
	    ( [ ! -f "$(ASIC_BLD)/orfs/results/$(ASIC_PLATFORM)/mr4_tile/base/mr4_tile_typ.lib" ] && \
	      [ ! -f "$(ASIC_BLD)/orfs/results/$(ASIC_PLATFORM)/mr4_tile/base/mr4_tile.lib" ] ); then \
		echo "[FAIL] Hardened mr4_tile abstracts not found for $(ASIC_PLATFORM). Run 'make asic-tile-flow ASIC_PLATFORM=$(ASIC_PLATFORM)' first."; exit 1; \
	fi
	@if [ ! -f "$(ASIC_TILE_BLD)/$(ASIC_QUAD_TOP).sv" ]; then \
		"$(MAKE)" generate-asic-tile; \
	fi
	@TILE_LEF="$(ASIC_BLD)/orfs/results/$(ASIC_PLATFORM)/mr4_tile/base/mr4_tile.lef"; \
	QUAD_FP="$(ASIC_BLD)/orfs/results/$(ASIC_PLATFORM)/$(ASIC_QUAD_TOP)/base/2_1_floorplan.odb"; \
	if [ -f "$$QUAD_FP" ] && [ "$$TILE_LEF" -nt "$$QUAD_FP" ]; then \
		echo "==> Hardened mr4_tile.lef is newer than $(ASIC_QUAD_TOP) floorplan; clearing stale $(ASIC_QUAD_TOP) stages..."; \
		rm -rf "$(ASIC_BLD)/orfs/results/$(ASIC_PLATFORM)/$(ASIC_QUAD_TOP)" \
		       "$(ASIC_BLD)/orfs/objects/$(ASIC_PLATFORM)/$(ASIC_QUAD_TOP)"; \
	fi
	@if [ "$(ORFS_USE_DOCKER)" = "1" ]; then \
		command -v docker >/dev/null 2>&1 || { \
			echo "[FAIL] docker not found in PATH. See GettingStarted.md for Docker + ORFS setup."; exit 1; \
		}; \
		HOST_ROOT="$(CURDIR)"; \
		if command -v cygpath >/dev/null 2>&1; then \
			HOST_ROOT="$$(cygpath -w "$(CURDIR)")"; \
		fi; \
		DOCKER_USER_FLAG=""; \
		if [ "$$(uname -s)" = "Linux" ]; then \
			DOCKER_USER_FLAG="-u $$(id -u):$$(id -g)"; \
		fi; \
		echo "==> Assembling hierarchical 4-tile $(ASIC_QUAD_TOP) ($(ASIC_PLATFORM)) in Docker ($(ORFS_DOCKER_IMAGE))..."; \
		MSYS_NO_PATHCONV=1 docker run --rm $$DOCKER_USER_FLAG \
			-v "$$HOST_ROOT:/work/mr4" \
			"$(ORFS_DOCKER_IMAGE)" \
			bash -c 'cd /OpenROAD-flow-scripts && [ -f ./env.sh ] && source ./env.sh; exec make -C /OpenROAD-flow-scripts/flow DESIGN_CONFIG=/work/mr4/asic/mr4_quad/config.mk WORK_HOME=/work/mr4/build/asic/orfs PLATFORM="$(ASIC_PLATFORM)" $(ORFS_EXTRA_ARGS) $(ORFS_TARGET)'; \
	else \
		bash -c 'cd "$(ORFS_ROOT)" && [ -f ./env.sh ] && source ./env.sh; exec "$(MAKE)" -C "$(ORFS_ROOT)/flow" DESIGN_CONFIG="$(CURDIR)/asic/mr4_quad/config.mk" WORK_HOME="$(CURDIR)/$(ASIC_BLD)/orfs" PLATFORM="$(ASIC_PLATFORM)" $(ORFS_EXTRA_ARGS) $(ORFS_TARGET)'; \
	fi
	@echo "==> Hierarchical 4-tile $(ASIC_QUAD_TOP) GDSII ready under: $(ASIC_BLD)/orfs/results/$(ASIC_PLATFORM)/$(ASIC_QUAD_TOP)/base/"
	@$(DOT_CLEAN_CMD)

# ------------------------------------------------------------------------------
# Tiny Tapeout MicroRISC4 (`tt_um_mr4`, Track E.1)
# ------------------------------------------------------------------------------

$(TINY_BLD):
	mkdir -p $(TINY_BLD)

generate-tiny: setup | $(TINY_BLD)
	@echo "==> Assembling Tiny Tapeout Boot ROM ($(TINY_BOOT_PROGRAM)) -> $(TINY_BLD)/tiny_boot.hex..."
	@$(MR4ASM) -I $(LIB_DIR) "$(TINY_BOOT_PROGRAM)" --hex -o "$(TINY_BLD)/tiny_boot.hex" -l "$(TINY_BLD)/tiny_boot.lst"
	@echo "==> Generating Tiny Tapeout SystemVerilog ($(TINY_SV))..."
	@cd $(ROHD_DIR) && $(DART) run bin/generate_tiny.dart \
		--boot-hex "$(CURDIR)/$(TINY_BLD)/tiny_boot.hex" \
		--boot-rom-base "$(TINY_BOOT_ROM_BASE)" \
		--boot-rom-words "$(TINY_BOOT_ROM_WORDS)" \
		--local-ram-words "$(TINY_LOCAL_RAM_WORDS)" \
		--clk-mhz "$(TINY_CLOCK_MHZ)" \
		--uart-divisor "$(TINY_UART_DIVISOR)" \
		--out "$(CURDIR)/$(TINY_BLD)"
	@$(DOT_CLEAN_CMD)

tiny-check: generate-tiny
	@echo "==> Checking $(TINY_SV) for forbidden FPGA/ECP5 primitives..."
	@if grep -n -E "EHXPLLL|ODDRX1F|ram_style|syn_useioff|\\\$$readmemh" "$(TINY_SV)"; then \
		echo "[FAIL] Forbidden FPGA primitive or \$$readmemh found in $(TINY_SV)!"; exit 1; \
	fi
	@echo "==> Running Yosys Tiny Tapeout structural + synth preflight (log: $(TINY_BLD)/tiny_check.log)..."
	@$(YOSYS) -l "$(TINY_BLD)/tiny_check.log" \
		-p "read_verilog -sv -DSYNTHESIS $(TINY_SV); hierarchy -check -top $(TINY_TOP); proc; opt; check -assert; synth -top $(TINY_TOP); stat" | tail -n 35
	@echo "==> [PASS] Tiny Tapeout structural & synthesis preflight clean: $(TINY_SV)"
	@$(DOT_CLEAN_CMD)

tiny-flow: generate-tiny
	@mkdir -p "$(ASIC_BLD)/orfs"
	@if [ "$(ORFS_USE_DOCKER)" = "1" ]; then \
		command -v docker >/dev/null 2>&1 || { \
			echo "[FAIL] docker not found in PATH. See GettingStarted.md for Docker + ORFS setup."; exit 1; \
		}; \
		HOST_ROOT="$(CURDIR)"; \
		if command -v cygpath >/dev/null 2>&1; then \
			HOST_ROOT="$$(cygpath -w "$(CURDIR)")"; \
		fi; \
		DOCKER_USER_FLAG=""; \
		if [ "$$(uname -s)" = "Linux" ]; then \
			DOCKER_USER_FLAG="-u $$(id -u):$$(id -g)"; \
		fi; \
		echo "==> Running ORFS Tiny Tapeout flow ($(TINY_PLATFORM), target=$(ORFS_TARGET)) in Docker ($(ORFS_DOCKER_IMAGE))..."; \
		MSYS_NO_PATHCONV=1 docker run --rm $$DOCKER_USER_FLAG \
			-v "$$HOST_ROOT:/work/mr4" \
			"$(ORFS_DOCKER_IMAGE)" \
			bash -c 'cd /OpenROAD-flow-scripts && [ -f ./env.sh ] && source ./env.sh; exec make -C /OpenROAD-flow-scripts/flow DESIGN_CONFIG=/work/mr4/asic/mr4_tiny/config.mk WORK_HOME=/work/mr4/build/asic/orfs PLATFORM="$(TINY_PLATFORM)" $(ORFS_EXTRA_ARGS) $(ORFS_TARGET)'; \
	else \
		bash -c 'cd "$(ORFS_ROOT)" && [ -f ./env.sh ] && source ./env.sh; exec "$(MAKE)" -C "$(ORFS_ROOT)/flow" DESIGN_CONFIG="$(CURDIR)/asic/mr4_tiny/config.mk" WORK_HOME="$(CURDIR)/$(ASIC_BLD)/orfs" PLATFORM="$(TINY_PLATFORM)" $(ORFS_EXTRA_ARGS) $(ORFS_TARGET)'; \
	fi
	@echo "==> Tiny Tapeout $(TINY_TOP) GDSII ready under: $(ASIC_BLD)/orfs/results/$(TINY_PLATFORM)/$(TINY_TOP)/base/"
	@$(DOT_CLEAN_CMD)

# 4-state Icarus Verilog RTL simulation of tt_um_mr4 (cold boot, UART loader -> QSPI PSRAM -> execute)
tiny-sim: generate-tiny
	@echo "==> Assembling Tiny Tapeout test payload (asic/mr4_tiny/tiny_payload.asm)..."
	@$(MR4ASM) -I $(LIB_DIR) asic/mr4_tiny/tiny_payload.asm --hex -o "$(TINY_BLD)/tiny_payload.hex"
	@echo "==> Compiling 4-state RTL testbench with $(IVERILOG)..."
	@$(IVERILOG) -g2012 -DSYNTHESIS -Ptb_tt_um_mr4.UART_DIV=$(TINY_UART_DIVISOR) \
		-o "$(TINY_BLD)/tb_tt_um_mr4_rtl.vvp" \
		asic/mr4_tiny/tb_tt_um_mr4.sv "$(TINY_SV)"
	@echo "==> Running 4-state RTL simulation ($(VVP))..."
	@$(VVP) "$(TINY_BLD)/tb_tt_um_mr4_rtl.vvp" "+PAYLOAD_HEX=$(TINY_BLD)/tiny_payload.hex"
	@$(DOT_CLEAN_CMD)

# Post-Route Gate-Level Simulation (GLS) of routed ORFS 6_final.v netlist
# Usage:
#   make tiny-gls TINY_PLATFORM=sky130hd
#   make tiny-gls TINY_PLATFORM=ihp-sg13g2
# Automatically extracts official PDK .v models (e.g. sg13g2_stdcell.v) or generates
# exact 4-state Liberty behavioral cell models via tools/lib2vlog.py from ORFS Docker,
# then runs Icarus Verilog (`iverilog`/`vvp`) on the actual post-route `6_final.v`!
tiny-gls:
	@NETLIST="$(ASIC_BLD)/orfs/results/$(TINY_PLATFORM)/$(TINY_TOP)/base/6_final.v"; \
	if [ ! -f "$$NETLIST" ]; then \
		echo "[FAIL] Routed netlist not found: $$NETLIST. Run 'make tiny-flow TINY_PLATFORM=$(TINY_PLATFORM)' first."; exit 1; \
	fi
	@mkdir -p "$(TINY_BLD)"
	@$(MR4ASM) -I $(LIB_DIR) asic/mr4_tiny/tiny_payload.asm --hex -o "$(TINY_BLD)/tiny_payload.hex"
	@CELL_MODELS="$(GLS_STDCELL_V)"; \
	if [ -z "$$CELL_MODELS" ]; then \
		OUT_CELLS="$(TINY_BLD)/gls_$(TINY_PLATFORM)_cells.v"; \
		HOST_ROOT="$(CURDIR)"; \
		if command -v cygpath >/dev/null 2>&1; then HOST_ROOT="$$(cygpath -w "$(CURDIR)")"; fi; \
		echo "==> Preparing $(TINY_PLATFORM) standard-cell GLS models -> $$OUT_CELLS..."; \
		MSYS_NO_PATHCONV=1 docker run --rm -v "$$HOST_ROOT:/work/mr4" "$(ORFS_DOCKER_IMAGE)" \
			bash -c 'set -e; LIBS=$$(find /OpenROAD-flow-scripts/flow/platforms/$(TINY_PLATFORM)/lib -name "*.lib" | grep -E "stdcell.*typ|sc_hd.*tt|Nangate|asap7" | head -n 4); if [ -z "$$LIBS" ]; then LIBS=$$(find /OpenROAD-flow-scripts/flow/platforms/$(TINY_PLATFORM)/lib -name "*.lib"); fi; echo "Using Liberty: $$LIBS"; python3 /work/mr4/tools/lib2vlog.py --lib $$LIBS --netlist /work/mr4/build/asic/orfs/results/$(TINY_PLATFORM)/$(TINY_TOP)/base/6_final.v --out /work/mr4/build/asic_tiny/gls_$(TINY_PLATFORM)_cells.v'; \
		CELL_MODELS="$$OUT_CELLS"; \
	fi; \
	echo "==> Compiling post-route GLS netlist ($(TINY_PLATFORM)) with $(IVERILOG)..."; \
	$(IVERILOG) -g2012 -DFUNCTIONAL -DUNIT_DELAY=#0 -Ptb_tt_um_mr4.UART_DIV=$(TINY_UART_DIVISOR) \
		-o "$(TINY_BLD)/tb_tt_um_mr4_gls_$(TINY_PLATFORM).vvp" \
		asic/mr4_tiny/tb_tt_um_mr4.sv \
		"$(ASIC_BLD)/orfs/results/$(TINY_PLATFORM)/$(TINY_TOP)/base/6_final.v" \
		$$CELL_MODELS && \
	echo "==> Running post-route Gate-Level Simulation ($(VVP))..." && \
	$(VVP) "$(TINY_BLD)/tb_tt_um_mr4_gls_$(TINY_PLATFORM).vvp" "+PAYLOAD_HEX=$(TINY_BLD)/tiny_payload.hex"
	@$(DOT_CLEAN_CMD)

# ------------------------------------------------------------------------------
# 130 nm Real Hard SRAM Macro Integration & ORFS Flow (Track E.2.2)
# ------------------------------------------------------------------------------

$(ASIC_SRAM_BLD):
	mkdir -p $(ASIC_SRAM_BLD)

generate-asic-sram: setup | $(ASIC_SRAM_BLD)
	@echo "==> Assembling ASIC Boot ROM ($(ASIC_BOOT_PROGRAM)) -> $(ASIC_SRAM_BLD)/boot_rom.hex..."
	@$(MR4ASM) -I $(LIB_DIR) "$(ASIC_BOOT_PROGRAM)" --hex -o "$(ASIC_SRAM_BLD)/boot_rom.hex" -l "$(ASIC_SRAM_BLD)/boot_rom.lst"
	@echo "==> Generating 130nm hard-SRAM ASIC RTL ($(ASIC_SRAM_SV), platform=$(ASIC_SRAM_PLATFORM))..."
	@cd $(ROHD_DIR) && $(DART) run bin/generate_asic.dart \
		--boot-hex "$(CURDIR)/$(ASIC_SRAM_BLD)/boot_rom.hex" \
		--boot-rom-base "$(ASIC_BOOT_ROM_BASE)" \
		--boot-rom-words "$(ASIC_BOOT_ROM_WORDS)" \
		--out "$(CURDIR)/$(ASIC_SRAM_BLD)" \
		--mem-target "$(ASIC_SRAM_MEM_TARGET)" \
		--sram-pdk "$(ASIC_SRAM_PLATFORM)" \
		$(if $(filter 1,$(ASIC_SRAM_INTERLEAVED)),--sram-interleaved,) \
		--mem-words "$(ASIC_SRAM_MEM_WORDS)" \
		--mem-latency "$(ASIC_MEM_LATENCY)" \
		--clk-mhz "$(ASIC_SRAM_CLOCK_MHZ)" \
		--uart-divisor "$(ASIC_SRAM_UART_DIVISOR)" \
		$(if $(filter 1,$(ASIC_ENABLE_SPI)),--enable-spi,) \
		$(if $(filter 1,$(ASIC_ENABLE_MATH)),--enable-math,) \
		$(if $(filter 1,$(ASIC_ENABLE_FPU)),--enable-fpu,) \
		$(if $(filter 1,$(ASIC_ENABLE_5STAGE)),--enable-5stage,) \
		$(if $(filter 5 7 8,$(ASIC_PIPELINE_DEPTH)),--pipeline-depth $(ASIC_PIPELINE_DEPTH),) \
		$(if $(filter-out 0,$(ASIC_BTB_ENTRIES)),--btb-entries "$(ASIC_BTB_ENTRIES)",) \
		$(if $(filter-out 1,$(ASIC_SRAM_DIV)),--sram-div "$(ASIC_SRAM_DIV)" --l0-words "$(ASIC_L0_WORDS)",)
	@$(DOT_CLEAN_CMD)

asic-sram-check: generate-asic-sram
	@echo "==> Checking $(ASIC_SRAM_SV) for forbidden FPGA primitives..."
	@if grep -n -E "EHXPLLL|ODDRX1F|ram_style|syn_useioff|\\\$$readmemh" "$(ASIC_SRAM_SV)"; then \
		echo "[FAIL] Forbidden FPGA primitive or \$$readmemh found in $(ASIC_SRAM_SV)!"; exit 1; \
	fi
	@echo "==> Running Yosys structural preflight with $(ASIC_SRAM_BB) (log: $(ASIC_SRAM_BLD)/sram_check.log)..."
	@$(YOSYS) -l "$(ASIC_SRAM_BLD)/sram_check.log" \
		-p "read_verilog -sv -DSYNTHESIS $(ASIC_SRAM_BB) $(ASIC_SRAM_SV); hierarchy -check -top $(ASIC_TOP); proc; opt; check -assert; stat" | tail -n 35
	@echo "==> [PASS] 130nm hard-SRAM structural preflight clean ($(ASIC_SRAM_PLATFORM)): $(ASIC_SRAM_SV)"
	@$(DOT_CLEAN_CMD)

# 4-state Icarus Verilog simulation of -DSYNTHESIS RTL exercising the real
# foundry SRAM macro wrappers (IHP RM_IHPSG13_1P_* / Sky130 OpenRAM 1RW+1R).
asic-sram-sim:
	@"$(MAKE)" generate-asic-sram \
		ASIC_SRAM_PLATFORM="$(ASIC_SRAM_PLATFORM)" \
		ASIC_SRAM_UART_DIVISOR="$(ASIC_SRAM_SIM_DIV)"
	@echo "==> Compiling 4-state -DSYNTHESIS hard-SRAM testbench ($(ASIC_SRAM_PLATFORM)) with $(IVERILOG)..."
	@$(IVERILOG) -g2012 -DSYNTHESIS -DUART_DIV_OVERRIDE=$(ASIC_SRAM_SIM_DIV) \
		-o "$(ASIC_SRAM_BLD)/tb_mr4_sram_$(ASIC_SRAM_PLATFORM).vvp" \
		asic/mr4_sram/sim/sram_130nm_models.sv \
		asic/mr4_sram/sim/tb_mr4_sram.sv \
		"$(ASIC_SRAM_SV)"
	@echo "==> Running 4-state hard-SRAM simulation ($(VVP))..."
	@$(VVP) "$(ASIC_SRAM_BLD)/tb_mr4_sram_$(ASIC_SRAM_PLATFORM).vvp"
	@$(DOT_CLEAN_CMD)

# Download official Apache-2.0 OpenRAM SkyWater 130nm 2KB macro views (LEF/LIB/GDS/V)
sky130-sram-fetch:
	@mkdir -p "$(SKY130_SRAM_DIR)"
	@for f in "$(SKY130_SRAM_NAME).lef" "$(SKY130_SRAM_NAME)_TT_1p8V_25C.lib" "$(SKY130_SRAM_NAME).gds" "$(SKY130_SRAM_NAME).v"; do \
		if [ ! -s "$(SKY130_SRAM_DIR)/$$f" ]; then \
			echo "==> Downloading $$f from VLSIDA/sky130_sram_macros..."; \
			curl -fL "$(SKY130_SRAM_URL)/$$f" -o "$(SKY130_SRAM_DIR)/$$f"; \
		else \
			echo "==> Cached: $(SKY130_SRAM_DIR)/$$f"; \
		fi; \
	done
	@$(DOT_CLEAN_CMD)

# End-to-end ORFS RTL-to-GDS flow with real 130nm hard SRAM macros
# Usage:
#   make asic-sram-flow ASIC_SRAM_PLATFORM=ihp-sg13g2
#   make asic-sram-flow ASIC_SRAM_PLATFORM=sky130hd
asic-sram-flow: generate-asic-sram
	@if [ "$(ASIC_SRAM_PLATFORM)" = "sky130hd" ] || [ "$(ASIC_SRAM_PLATFORM)" = "sky130hs" ]; then \
		"$(MAKE)" sky130-sram-fetch; \
	fi
	@mkdir -p "$(ASIC_BLD)/orfs/logs/$(ASIC_SRAM_PLATFORM)/mr4_asic_sram/base" \
		"$(ASIC_BLD)/orfs/objects/$(ASIC_SRAM_PLATFORM)/mr4_asic_sram/base" \
		"$(ASIC_BLD)/orfs/reports/$(ASIC_SRAM_PLATFORM)/mr4_asic_sram/base" \
		"$(ASIC_BLD)/orfs/results/$(ASIC_SRAM_PLATFORM)/mr4_asic_sram/base"
	@if [ "$(ORFS_USE_DOCKER)" = "1" ]; then \
		command -v docker >/dev/null 2>&1 || { \
			echo "[FAIL] docker not found in PATH. See GettingStarted.md for Docker + ORFS setup."; exit 1; \
		}; \
		HOST_ROOT="$(CURDIR)"; \
		if command -v cygpath >/dev/null 2>&1; then \
			HOST_ROOT="$$(cygpath -w "$(CURDIR)")"; \
		fi; \
		DOCKER_USER_FLAG=""; \
		if [ "$$(uname -s)" = "Linux" ]; then \
			DOCKER_USER_FLAG="-u $$(id -u):$$(id -g)"; \
		fi; \
		echo "==> Running 130nm hard-SRAM ORFS ($(ASIC_SRAM_PLATFORM), sramDiv=$(ASIC_SRAM_DIV), target=$(ORFS_TARGET)) in Docker ($(ORFS_DOCKER_IMAGE))..."; \
		MSYS_NO_PATHCONV=1 docker run --rm $$DOCKER_USER_FLAG \
			-v "$$HOST_ROOT:/work/mr4" \
			"$(ORFS_DOCKER_IMAGE)" \
			bash -c 'cd /OpenROAD-flow-scripts && [ -f ./env.sh ] && source ./env.sh; exec make -C /OpenROAD-flow-scripts/flow DESIGN_CONFIG=/work/mr4/asic/mr4_sram/config.mk WORK_HOME=/work/mr4/build/asic/orfs PLATFORM="$(ASIC_SRAM_PLATFORM)" SRAM_DIV="$(ASIC_SRAM_DIV)" $(ORFS_EXTRA_ARGS) $(ORFS_TARGET)'; \
	else \
		bash -c 'cd "$(ORFS_ROOT)" && [ -f ./env.sh ] && source ./env.sh; exec "$(MAKE)" -C "$(ORFS_ROOT)/flow" DESIGN_CONFIG="$(CURDIR)/asic/mr4_sram/config.mk" WORK_HOME="$(CURDIR)/$(ASIC_BLD)/orfs" PLATFORM="$(ASIC_SRAM_PLATFORM)" SRAM_DIV="$(ASIC_SRAM_DIV)" $(ORFS_EXTRA_ARGS) $(ORFS_TARGET)'; \
	fi
	@echo "==> 130nm hard-SRAM GDSII ready under: $(ASIC_BLD)/orfs/results/$(ASIC_SRAM_PLATFORM)/mr4_asic_sram/base/"
	@$(DOT_CLEAN_CMD)

# Post-Route Gate-Level Simulation (GLS) of routed 130nm hard-SRAM 6_final.v netlist
asic-sram-gls:
	@NETLIST="$(ASIC_BLD)/orfs/results/$(ASIC_SRAM_PLATFORM)/mr4_asic_sram/base/6_final.v"; \
	if [ ! -f "$$NETLIST" ]; then \
		echo "[FAIL] Routed netlist not found: $$NETLIST. Run 'make asic-sram-flow ASIC_SRAM_PLATFORM=$(ASIC_SRAM_PLATFORM)' first."; exit 1; \
	fi
	@mkdir -p "$(ASIC_SRAM_BLD)"
	@CELL_MODELS="$(GLS_STDCELL_V)"; \
	if [ -z "$$CELL_MODELS" ]; then \
		OUT_CELLS="$(ASIC_SRAM_BLD)/gls_$(ASIC_SRAM_PLATFORM)_cells.v"; \
		HOST_ROOT="$(CURDIR)"; \
		if command -v cygpath >/dev/null 2>&1; then HOST_ROOT="$$(cygpath -w "$(CURDIR)")"; fi; \
		echo "==> Preparing $(ASIC_SRAM_PLATFORM) standard-cell GLS models -> $$OUT_CELLS..."; \
		MSYS_NO_PATHCONV=1 docker run --rm -v "$$HOST_ROOT:/work/mr4" "$(ORFS_DOCKER_IMAGE)" \
			bash -c 'set -e; LIBS=$$(find /OpenROAD-flow-scripts/flow/platforms/$(ASIC_SRAM_PLATFORM)/lib -name "*.lib" | grep -E "stdcell.*typ|sc_hd.*tt" | head -n 4); echo "Using Liberty: $$LIBS"; python3 /work/mr4/tools/lib2vlog.py --lib $$LIBS --netlist /work/mr4/build/asic/orfs/results/$(ASIC_SRAM_PLATFORM)/mr4_asic_sram/base/6_final.v --exclude-regex "^(RM_IHPSG13_|sky130_sram_)" --out /work/mr4/build/asic_sram/gls_$(ASIC_SRAM_PLATFORM)_cells.v'; \
		CELL_MODELS="$$OUT_CELLS"; \
	fi; \
	echo "==> Compiling post-route 130nm hard-SRAM GLS netlist ($(ASIC_SRAM_PLATFORM)) with $(IVERILOG)..."; \
	$(IVERILOG) -g2012 -DFUNCTIONAL -DUNIT_DELAY=#0 -DUART_DIV_OVERRIDE=$(ASIC_SRAM_UART_DIVISOR) \
		-o "$(ASIC_SRAM_BLD)/tb_mr4_sram_gls_$(ASIC_SRAM_PLATFORM).vvp" \
		asic/mr4_sram/sim/sram_130nm_models.sv \
		asic/mr4_sram/sim/tb_mr4_sram.sv \
		"$(ASIC_BLD)/orfs/results/$(ASIC_SRAM_PLATFORM)/mr4_asic_sram/base/6_final.v" \
		$$CELL_MODELS && \
	echo "==> Running post-route hard-SRAM Gate-Level Simulation ($(VVP))..." && \
	$(VVP) "$(ASIC_SRAM_BLD)/tb_mr4_sram_gls_$(ASIC_SRAM_PLATFORM).vvp"
	@$(DOT_CLEAN_CMD)

# ------------------------------------------------------------------------------
# 4-Tile 130 nm Hard-SRAM Shuttle Cluster Assembly & Hierarchical GLS (Track E.2.3)
# ------------------------------------------------------------------------------

$(ASIC_TILE_SRAM_BLD):
	mkdir -p $(ASIC_TILE_SRAM_BLD)

generate-asic-tile-sram: setup | $(ASIC_TILE_SRAM_BLD)
	@echo "==> Assembling unified Tile Boot ROM ($(ASIC_TILE_BOOT_PROGRAM)) -> $(ASIC_TILE_SRAM_BLD)/tile_boot.hex..."
	@$(MR4ASM) -I $(LIB_DIR) "$(ASIC_TILE_BOOT_PROGRAM)" --hex -o "$(ASIC_TILE_SRAM_BLD)/tile_boot.hex" -l "$(ASIC_TILE_SRAM_BLD)/tile_boot.lst"
	@echo "==> Generating 130nm hard-SRAM mr4_tile.sv, $(ASIC_QUAD_TOP).sv, and $(ASIC_QUAD_TOP)_sim.sv ($(ASIC_SRAM_PLATFORM))..."
	@cd $(ROHD_DIR) && $(DART) run bin/generate_asic_tile.dart \
		--boot-hex "$(CURDIR)/$(ASIC_TILE_SRAM_BLD)/tile_boot.hex" \
		--boot-rom-base "$(ASIC_BOOT_ROM_BASE)" \
		--boot-rom-words "$(ASIC_BOOT_ROM_WORDS)" \
		--out "$(CURDIR)/$(ASIC_TILE_SRAM_BLD)" \
		--mem-target "$(ASIC_SRAM_MEM_TARGET)" \
		--sram-pdk "$(ASIC_SRAM_PLATFORM)" \
		$(if $(filter 1,$(ASIC_SRAM_INTERLEAVED)),--sram-interleaved,) \
		--mem-words "$(ASIC_SRAM_MEM_WORDS)" \
		--mem-latency "$(ASIC_MEM_LATENCY)" \
		--clk-mhz "$(ASIC_SRAM_CLOCK_MHZ)" \
		--uart-divisor "$(ASIC_SRAM_UART_DIVISOR)" \
		--num-tiles "$(ASIC_TILE_CORES)" \
		--noc-fifo-depth "$(ASIC_TILE_NOC_FIFO)" \
		--top-name "$(ASIC_QUAD_TOP)" \
		$(if $(filter 1,$(ASIC_ENABLE_MATH)),--enable-math,) \
		$(if $(filter 1,$(ASIC_ENABLE_FPU)),--enable-fpu,) \
		$(if $(filter 1,$(ASIC_ENABLE_5STAGE)),--enable-5stage,) \
		$(if $(filter 5 7 8,$(ASIC_PIPELINE_DEPTH)),--pipeline-depth $(ASIC_PIPELINE_DEPTH),) \
		$(if $(filter-out 0,$(ASIC_BTB_ENTRIES)),--btb-entries "$(ASIC_BTB_ENTRIES)",)
	@$(DOT_CLEAN_CMD)

asic-tile-sram-check: generate-asic-tile-sram
	@echo "==> Checking 130nm hard-SRAM tile & quad RTL for forbidden FPGA primitives..."
	@if grep -n -E "EHXPLLL|ODDRX1F|ram_style|syn_useioff|\\\$$readmemh" \
		"$(ASIC_TILE_SRAM_BLD)/mr4_tile.sv" "$(ASIC_TILE_SRAM_BLD)/$(ASIC_QUAD_TOP).sv"; then \
		echo "[FAIL] Forbidden FPGA primitive or \$$readmemh found in tile/quad RTL!"; exit 1; \
	fi
	@echo "==> Running Yosys preflight on 130nm hard-SRAM mr4_tile (log: $(ASIC_TILE_SRAM_BLD)/tile_check.log)..."
	@$(YOSYS) -l "$(ASIC_TILE_SRAM_BLD)/tile_check.log" \
		-p "read_verilog -sv -DSYNTHESIS $(ASIC_SRAM_BB) $(ASIC_TILE_SRAM_BLD)/mr4_tile.sv; hierarchy -check -top mr4_tile; proc; opt; check -assert; stat" | tail -n 30
	@echo "==> Running Yosys preflight on hierarchical $(ASIC_QUAD_TOP) (log: $(ASIC_TILE_SRAM_BLD)/quad_check.log)..."
	@$(YOSYS) -l "$(ASIC_TILE_SRAM_BLD)/quad_check.log" \
		-p "read_verilog -sv -DSYNTHESIS $(ASIC_TILE_SRAM_BLD)/$(ASIC_QUAD_TOP).sv; hierarchy -check -top $(ASIC_QUAD_TOP); proc; opt; check -assert; stat" | tail -n 20
	@echo "==> [PASS] 130nm hard-SRAM mr4_tile + $(ASIC_QUAD_TOP) structural preflight clean ($(ASIC_SRAM_PLATFORM))!"
	@$(DOT_CLEAN_CMD)

# 4-state Icarus Verilog RTL simulation of full 4-tile hard-SRAM cluster (-DSYNTHESIS)
asic-quad-sram-sim:
	@"$(MAKE)" generate-asic-tile-sram \
		ASIC_SRAM_PLATFORM="$(ASIC_SRAM_PLATFORM)" \
		ASIC_SRAM_UART_DIVISOR="$(ASIC_SRAM_SIM_DIV)"
	@echo "==> Compiling 4-state -DSYNTHESIS 4-tile hard-SRAM testbench ($(ASIC_SRAM_PLATFORM)) with $(IVERILOG)..."
	@$(IVERILOG) -g2012 -DSYNTHESIS -DUART_DIV_OVERRIDE=$(ASIC_SRAM_SIM_DIV) \
		-o "$(ASIC_TILE_SRAM_BLD)/tb_mr4_quad_sram_$(ASIC_SRAM_PLATFORM).vvp" \
		asic/mr4_sram/sim/sram_130nm_models.sv \
		asic/mr4_quad_sram/tb_mr4_quad_sram.sv \
		"$(ASIC_TILE_SRAM_BLD)/$(ASIC_QUAD_TOP)_sim.sv"
	@echo "==> Running 4-state 4-tile hard-SRAM simulation ($(VVP))..."
	@$(VVP) "$(ASIC_TILE_SRAM_BLD)/tb_mr4_quad_sram_$(ASIC_SRAM_PLATFORM).vvp"
	@$(DOT_CLEAN_CMD)

# Step 1 (Track E.2.3): Harden 1x reusable 130nm hard-SRAM `mr4_tile` macro + abstracts
asic-tile-sram-flow: generate-asic-tile-sram
	@if [ "$(ASIC_SRAM_PLATFORM)" = "sky130hd" ]; then \
		"$(MAKE)" sky130-sram-fetch; \
	fi
	@mkdir -p "$(ASIC_BLD)/orfs"
	@if [ "$(ORFS_USE_DOCKER)" = "1" ]; then \
		command -v docker >/dev/null 2>&1 || { \
			echo "[FAIL] docker not found in PATH."; exit 1; \
		}; \
		HOST_ROOT="$(CURDIR)"; \
		if command -v cygpath >/dev/null 2>&1; then HOST_ROOT="$$(cygpath -w "$(CURDIR)")"; fi; \
		DOCKER_USER_FLAG=""; \
		if [ "$$(uname -s)" = "Linux" ]; then DOCKER_USER_FLAG="-u $$(id -u):$$(id -g)"; fi; \
		echo "==> Hardening 130nm hard-SRAM mr4_tile macro ($(ASIC_SRAM_PLATFORM)) in Docker ($(ORFS_DOCKER_IMAGE))..."; \
		MSYS_NO_PATHCONV=1 docker run --rm $$DOCKER_USER_FLAG \
			-v "$$HOST_ROOT:/work/mr4" \
			"$(ORFS_DOCKER_IMAGE)" \
			bash -c 'cd /OpenROAD-flow-scripts && [ -f ./env.sh ] && source ./env.sh; exec make -C /OpenROAD-flow-scripts/flow DESIGN_CONFIG=/work/mr4/asic/mr4_tile_sram/config.mk WORK_HOME=/work/mr4/build/asic/orfs PLATFORM="$(ASIC_SRAM_PLATFORM)" $(ORFS_EXTRA_ARGS) finish generate_abstract'; \
	else \
		bash -c 'cd "$(ORFS_ROOT)" && [ -f ./env.sh ] && source ./env.sh; exec "$(MAKE)" -C "$(ORFS_ROOT)/flow" DESIGN_CONFIG="$(CURDIR)/asic/mr4_tile_sram/config.mk" WORK_HOME="$(CURDIR)/$(ASIC_BLD)/orfs" PLATFORM="$(ASIC_SRAM_PLATFORM)" $(ORFS_EXTRA_ARGS) finish generate_abstract'; \
	fi
	@echo "==> Hardened 130nm mr4_tile abstracts ready under: $(ASIC_BLD)/orfs/results/$(ASIC_SRAM_PLATFORM)/mr4_tile_sram/base/"
	@$(DOT_CLEAN_CMD)

# Step 2 (Track E.2.3): Assemble 4-tile hierarchical `mr4_quad_top` chip from hardened `mr4_tile`
asic-quad-sram-flow:
	@TILE_OUT="$(ASIC_BLD)/orfs/results/$(ASIC_SRAM_PLATFORM)/mr4_tile_sram/base"; \
	if [ ! -f "$$TILE_OUT/mr4_tile.lef" ] || [ ! -f "$$TILE_OUT/6_final.gds" ]; then \
		echo "[FAIL] Hardened mr4_tile abstracts not found under $$TILE_OUT. Run 'make asic-tile-sram-flow ASIC_SRAM_PLATFORM=$(ASIC_SRAM_PLATFORM)' first."; exit 1; \
	fi
	@if [ ! -f "$(ASIC_TILE_SRAM_BLD)/$(ASIC_QUAD_TOP).sv" ]; then \
		"$(MAKE)" generate-asic-tile-sram ASIC_SRAM_PLATFORM="$(ASIC_SRAM_PLATFORM)"; \
	fi
	@mkdir -p "$(ASIC_BLD)/orfs"
	@if [ "$(ORFS_USE_DOCKER)" = "1" ]; then \
		command -v docker >/dev/null 2>&1 || { \
			echo "[FAIL] docker not found in PATH."; exit 1; \
		}; \
		HOST_ROOT="$(CURDIR)"; \
		if command -v cygpath >/dev/null 2>&1; then HOST_ROOT="$$(cygpath -w "$(CURDIR)")"; fi; \
		DOCKER_USER_FLAG=""; \
		if [ "$$(uname -s)" = "Linux" ]; then DOCKER_USER_FLAG="-u $$(id -u):$$(id -g)"; fi; \
		echo "==> Assembling 4-tile 130nm shuttle chip $(ASIC_QUAD_TOP) ($(ASIC_SRAM_PLATFORM)) in Docker ($(ORFS_DOCKER_IMAGE))..."; \
		MSYS_NO_PATHCONV=1 docker run --rm $$DOCKER_USER_FLAG \
			-v "$$HOST_ROOT:/work/mr4" \
			"$(ORFS_DOCKER_IMAGE)" \
			bash -c 'cd /OpenROAD-flow-scripts && [ -f ./env.sh ] && source ./env.sh; exec make -C /OpenROAD-flow-scripts/flow DESIGN_CONFIG=/work/mr4/asic/mr4_quad_sram/config.mk WORK_HOME=/work/mr4/build/asic/orfs PLATFORM="$(ASIC_SRAM_PLATFORM)" $(ORFS_EXTRA_ARGS) $(ORFS_TARGET)'; \
	else \
		bash -c 'cd "$(ORFS_ROOT)" && [ -f ./env.sh ] && source ./env.sh; exec "$(MAKE)" -C "$(ORFS_ROOT)/flow" DESIGN_CONFIG="$(CURDIR)/asic/mr4_quad_sram/config.mk" WORK_HOME="$(CURDIR)/$(ASIC_BLD)/orfs" PLATFORM="$(ASIC_SRAM_PLATFORM)" $(ORFS_EXTRA_ARGS) $(ORFS_TARGET)'; \
	fi
	@echo "==> 4-Tile 130nm shuttle chip GDSII ready under: $(ASIC_BLD)/orfs/results/$(ASIC_SRAM_PLATFORM)/mr4_quad_top_sram/base/"
	@$(DOT_CLEAN_CMD)

# Step 3 (Track E.2.3): Hierarchical Post-Route Gate-Level Simulation of 4x routed mr4_tile + routed mr4_quad_top
asic-quad-sram-gls:
	@QUAD_NET="$(ASIC_BLD)/orfs/results/$(ASIC_SRAM_PLATFORM)/mr4_quad_top_sram/base/6_final.v"; \
	TILE_NET="$(ASIC_BLD)/orfs/results/$(ASIC_SRAM_PLATFORM)/mr4_tile_sram/base/6_final.v"; \
	if [ ! -f "$$QUAD_NET" ] || [ ! -f "$$TILE_NET" ]; then \
		echo "[FAIL] Routed netlists not found (need $$TILE_NET and $$QUAD_NET). Run asic-tile-sram-flow + asic-quad-sram-flow first."; exit 1; \
	fi
	@mkdir -p "$(ASIC_TILE_SRAM_BLD)"
	@CELL_MODELS="$(GLS_STDCELL_V)"; \
	if [ -z "$$CELL_MODELS" ]; then \
		OUT_CELLS="$(ASIC_TILE_SRAM_BLD)/gls_$(ASIC_SRAM_PLATFORM)_cells.v"; \
		HOST_ROOT="$(CURDIR)"; \
		if command -v cygpath >/dev/null 2>&1; then HOST_ROOT="$$(cygpath -w "$(CURDIR)")"; fi; \
		echo "==> Preparing $(ASIC_SRAM_PLATFORM) standard-cell GLS models (quad + tile) -> $$OUT_CELLS..."; \
		MSYS_NO_PATHCONV=1 docker run --rm -v "$$HOST_ROOT:/work/mr4" "$(ORFS_DOCKER_IMAGE)" \
			bash -c 'set -e; LIBS=$$(find /OpenROAD-flow-scripts/flow/platforms/$(ASIC_SRAM_PLATFORM)/lib -name "*.lib" | grep -E "stdcell.*typ|sc_hd.*tt" | head -n 4); echo "Using Liberty: $$LIBS"; python3 /work/mr4/tools/lib2vlog.py --lib $$LIBS --netlist /work/mr4/build/asic/orfs/results/$(ASIC_SRAM_PLATFORM)/mr4_quad_top_sram/base/6_final.v /work/mr4/build/asic/orfs/results/$(ASIC_SRAM_PLATFORM)/mr4_tile_sram/base/6_final.v --exclude-regex "^(mr4_tile|RM_IHPSG13_|sky130_sram_)" --out /work/mr4/build/asic_tile_sram/gls_$(ASIC_SRAM_PLATFORM)_cells.v'; \
		CELL_MODELS="$$OUT_CELLS"; \
	fi; \
	echo "==> Compiling hierarchical 4-tile post-route GLS netlists ($(ASIC_SRAM_PLATFORM)) with $(IVERILOG)..."; \
	$(IVERILOG) -g2012 -DFUNCTIONAL -DUNIT_DELAY=#0 -DUART_DIV_OVERRIDE=$(ASIC_SRAM_UART_DIVISOR) \
		-o "$(ASIC_TILE_SRAM_BLD)/tb_mr4_quad_sram_gls_$(ASIC_SRAM_PLATFORM).vvp" \
		asic/mr4_sram/sim/sram_130nm_models.sv \
		asic/mr4_quad_sram/tb_mr4_quad_sram.sv \
		"$(ASIC_BLD)/orfs/results/$(ASIC_SRAM_PLATFORM)/mr4_quad_top_sram/base/6_final.v" \
		"$(ASIC_BLD)/orfs/results/$(ASIC_SRAM_PLATFORM)/mr4_tile_sram/base/6_final.v" \
		$$CELL_MODELS && \
	echo "==> Running hierarchical 4-tile post-route Gate-Level Simulation ($(VVP))..." && \
	$(VVP) "$(ASIC_TILE_SRAM_BLD)/tb_mr4_quad_sram_gls_$(ASIC_SRAM_PLATFORM).vvp"
	@$(DOT_CLEAN_CMD)

# ------------------------------------------------------------------------------
# 45 nm & 7 nm 2-Cycle Pipelined FakeRAM GHz Closure + 7 nm Quad (Track G.1)
# ------------------------------------------------------------------------------

$(ASIC_FAKERAM_BLD) $(ASIC_QUAD_ASAP7_BLD):
	mkdir -p $@

generate-asic-fakeram: setup | $(ASIC_FAKERAM_BLD)
	@echo "==> Assembling ASIC Boot ROM ($(ASIC_BOOT_PROGRAM)) -> $(ASIC_FAKERAM_BLD)/boot_rom.hex..."
	@$(MR4ASM) -I $(LIB_DIR) "$(ASIC_BOOT_PROGRAM)" --hex -o "$(ASIC_FAKERAM_BLD)/boot_rom.hex" -l "$(ASIC_FAKERAM_BLD)/boot_rom.lst"
	@echo "==> Generating 2-cycle FakeRAM ASIC RTL ($(ASIC_FAKERAM_SV), platform=$(FAKERAM_PLATFORM))..."
	@cd $(ROHD_DIR) && $(DART) run bin/generate_asic.dart \
		--boot-hex "$(CURDIR)/$(ASIC_FAKERAM_BLD)/boot_rom.hex" \
		--boot-rom-base "$(ASIC_BOOT_ROM_BASE)" \
		--boot-rom-words "$(ASIC_BOOT_ROM_WORDS)" \
		--out "$(CURDIR)/$(ASIC_FAKERAM_BLD)" \
		--mem-target sram1p \
		--sram-pdk "$(FAKERAM_PLATFORM)" \
		$(if $(filter 1,$(FAKERAM_INTERLEAVED)),--sram-interleaved,) \
		--mem-words "$(FAKERAM_MEM_WORDS)" \
		--mem-latency "$(FAKERAM_MEM_LATENCY)" \
		--clk-mhz "$(FAKERAM_CLOCK_MHZ)" \
		--uart-divisor "$(FAKERAM_UART_DIVISOR)" \
		$(if $(filter 1,$(ASIC_ENABLE_FPU)),--enable-fpu,) \
		$(if $(filter 1,$(ASIC_ENABLE_5STAGE)),--enable-5stage,) \
		$(if $(filter 5 7 8,$(ASIC_PIPELINE_DEPTH)),--pipeline-depth $(ASIC_PIPELINE_DEPTH),) \
		$(if $(filter-out 0,$(ASIC_BTB_ENTRIES)),--btb-entries "$(ASIC_BTB_ENTRIES)",) \
		$(if $(filter-out 1,$(ASIC_SRAM_DIV)),--sram-div "$(ASIC_SRAM_DIV)" --l0-words "$(ASIC_L0_WORDS)",)
	@$(DOT_CLEAN_CMD)

asic-fakeram-check: generate-asic-fakeram
	@echo "==> Running Yosys preflight on 2-cycle FakeRAM $(ASIC_FAKERAM_SV) ($(FAKERAM_PLATFORM))..."
	@$(YOSYS) -l "$(ASIC_FAKERAM_BLD)/fakeram_check.log" \
		-p "read_verilog -sv -DSYNTHESIS asic/mr4_fakeram/bb/fakeram_bb.sv $(ASIC_FAKERAM_SV); hierarchy -check -top $(ASIC_TOP); proc; opt; check -assert; stat" | tail -n 30
	@echo "==> [PASS] 2-cycle FakeRAM structural preflight clean ($(FAKERAM_PLATFORM))!"
	@$(DOT_CLEAN_CMD)

asic-fakeram-sim:
	@"$(MAKE)" generate-asic-fakeram \
		FAKERAM_PLATFORM="$(FAKERAM_PLATFORM)" \
		FAKERAM_UART_DIVISOR="$(ASIC_SRAM_SIM_DIV)"
	@echo "==> Compiling 4-state -DSYNTHESIS 2-cycle FakeRAM sim ($(FAKERAM_PLATFORM)) with $(IVERILOG)..."
	@$(IVERILOG) -g2012 -DSYNTHESIS -DUART_DIV_OVERRIDE=$(ASIC_SRAM_SIM_DIV) \
		-o "$(ASIC_FAKERAM_BLD)/tb_fakeram_$(FAKERAM_PLATFORM).vvp" \
		asic/mr4_fakeram/sim/fakeram_models.sv \
		asic/mr4_sram/sim/tb_mr4_sram.sv \
		"$(ASIC_FAKERAM_SV)"
	@echo "==> Running 4-state 2-cycle FakeRAM simulation ($(VVP))..."
	@$(VVP) "$(ASIC_FAKERAM_BLD)/tb_fakeram_$(FAKERAM_PLATFORM).vvp"
	@$(DOT_CLEAN_CMD)

asic-fakeram-flow: generate-asic-fakeram
	@mkdir -p "$(ASIC_BLD)/orfs/logs/$(FAKERAM_PLATFORM)/mr4_asic_fakeram/base" \
		"$(ASIC_BLD)/orfs/objects/$(FAKERAM_PLATFORM)/mr4_asic_fakeram/base" \
		"$(ASIC_BLD)/orfs/reports/$(FAKERAM_PLATFORM)/mr4_asic_fakeram/base" \
		"$(ASIC_BLD)/orfs/results/$(FAKERAM_PLATFORM)/mr4_asic_fakeram/base"
	@if [ "$(ORFS_USE_DOCKER)" = "1" ]; then \
		command -v docker >/dev/null 2>&1 || { echo "[FAIL] docker not found in PATH."; exit 1; }; \
		STALE=$$(docker ps -q --filter "ancestor=$(ORFS_DOCKER_IMAGE)" 2>/dev/null); \
		if [ -n "$$STALE" ]; then echo "[WARN] Stopping leftover ORFS container(s): $$STALE"; docker rm -f $$STALE >/dev/null; fi; \
		HOST_ROOT="$(CURDIR)"; \
		if command -v cygpath >/dev/null 2>&1; then HOST_ROOT="$$(cygpath -w "$(CURDIR)")"; fi; \
		DOCKER_USER_FLAG=""; \
		if [ "$$(uname -s)" = "Linux" ]; then DOCKER_USER_FLAG="-u $$(id -u):$$(id -g)"; fi; \
		echo "==> Running 2-cycle FakeRAM ORFS ($(FAKERAM_PLATFORM), sramDiv=$(ASIC_SRAM_DIV), target=$(ORFS_TARGET)) in Docker..."; \
		MSYS_NO_PATHCONV=1 docker run --rm $$DOCKER_USER_FLAG \
			-v "$$HOST_ROOT:/work/mr4" \
			"$(ORFS_DOCKER_IMAGE)" \
			bash -c 'cd /OpenROAD-flow-scripts && [ -f ./env.sh ] && source ./env.sh; exec make -C /OpenROAD-flow-scripts/flow DESIGN_CONFIG=/work/mr4/asic/mr4_fakeram/config.mk WORK_HOME=/work/mr4/build/asic/orfs PLATFORM="$(FAKERAM_PLATFORM)" SRAM_DIV="$(ASIC_SRAM_DIV)" $(ORFS_EXTRA_ARGS) $(ORFS_TARGET)'; \
	else \
		bash -c 'cd "$(ORFS_ROOT)" && [ -f ./env.sh ] && source ./env.sh; exec "$(MAKE)" -C "$(ORFS_ROOT)/flow" DESIGN_CONFIG="$(CURDIR)/asic/mr4_fakeram/config.mk" WORK_HOME="$(CURDIR)/$(ASIC_BLD)/orfs" PLATFORM="$(FAKERAM_PLATFORM)" SRAM_DIV="$(ASIC_SRAM_DIV)" $(ORFS_EXTRA_ARGS) $(ORFS_TARGET)'; \
	fi
	@echo "==> FakeRAM GDSII ready under: $(ASIC_BLD)/orfs/results/$(FAKERAM_PLATFORM)/mr4_asic_fakeram/base/"
	@$(DOT_CLEAN_CMD)

generate-asap7-quad: setup | $(ASIC_QUAD_ASAP7_BLD)
	@echo "==> Assembling unified Tile Boot ROM ($(ASIC_TILE_BOOT_PROGRAM)) -> $(ASIC_QUAD_ASAP7_BLD)/tile_boot.hex..."
	@$(MR4ASM) -I $(LIB_DIR) "$(ASIC_TILE_BOOT_PROGRAM)" --hex -o "$(ASIC_QUAD_ASAP7_BLD)/tile_boot.hex" -l "$(ASIC_QUAD_ASAP7_BLD)/tile_boot.lst"
	@echo "==> Generating 7nm ASAP7 FakeRAM7 mr4_tile.sv + 4-tile mr4_quad_top.sv..."
	@cd $(ROHD_DIR) && $(DART) run bin/generate_asic_tile.dart \
		--boot-hex "$(CURDIR)/$(ASIC_QUAD_ASAP7_BLD)/tile_boot.hex" \
		--boot-rom-base "$(ASIC_BOOT_ROM_BASE)" \
		--boot-rom-words "$(ASIC_BOOT_ROM_WORDS)" \
		--out "$(CURDIR)/$(ASIC_QUAD_ASAP7_BLD)" \
		--mem-target sram1p \
		--sram-pdk asap7 \
		--mem-words 2048 \
		--mem-latency 2 \
		--clk-mhz 2500 \
		--uart-divisor "$(FAKERAM_UART_DIVISOR)" \
		$(if $(filter 1,$(ASIC_ENABLE_FPU)),--enable-fpu,) \
		$(if $(filter 1,$(ASIC_ENABLE_5STAGE)),--enable-5stage,) \
		$(if $(filter 5 7 8,$(ASIC_PIPELINE_DEPTH)),--pipeline-depth $(ASIC_PIPELINE_DEPTH),) \
		$(if $(filter-out 0,$(ASIC_BTB_ENTRIES)),--btb-entries "$(ASIC_BTB_ENTRIES)",) \
		--num-tiles 4 \
		--noc-fifo-depth "$(ASIC_TILE_NOC_FIFO)" \
		--top-name "$(ASIC_QUAD_TOP)"
	@$(DOT_CLEAN_CMD)

asap7-quad-check: generate-asap7-quad
	@echo "==> Running Yosys preflight on 7nm ASAP7 FakeRAM7 mr4_tile & mr4_quad_top..."
	@$(YOSYS) -l "$(ASIC_QUAD_ASAP7_BLD)/tile_check.log" \
		-p "read_verilog -sv -DSYNTHESIS asic/mr4_fakeram/bb/fakeram_bb.sv $(ASIC_QUAD_ASAP7_BLD)/mr4_tile.sv; hierarchy -check -top mr4_tile; proc; opt; check -assert; stat" | tail -n 25
	@$(YOSYS) -l "$(ASIC_QUAD_ASAP7_BLD)/quad_check.log" \
		-p "read_verilog -sv -DSYNTHESIS $(ASIC_QUAD_ASAP7_BLD)/$(ASIC_QUAD_TOP).sv; hierarchy -check -top $(ASIC_QUAD_TOP); proc; opt; check -assert; stat" | tail -n 20
	@echo "==> [PASS] 7nm ASAP7 FakeRAM7 tile & quad preflight clean!"
	@$(DOT_CLEAN_CMD)

asap7-quad-sim:
	@"$(MAKE)" generate-asap7-quad FAKERAM_UART_DIVISOR="$(ASIC_SRAM_SIM_DIV)"
	@echo "==> Compiling 4-state -DSYNTHESIS 7nm 4-tile FakeRAM7 sim with $(IVERILOG)..."
	@$(IVERILOG) -g2012 -DSYNTHESIS -DUART_DIV_OVERRIDE=$(ASIC_SRAM_SIM_DIV) \
		-o "$(ASIC_QUAD_ASAP7_BLD)/tb_mr4_quad_asap7.vvp" \
		asic/mr4_fakeram/sim/fakeram_models.sv \
		asic/mr4_quad_sram/tb_mr4_quad_sram.sv \
		"$(ASIC_QUAD_ASAP7_BLD)/$(ASIC_QUAD_TOP)_sim.sv"
	@echo "==> Running 4-state 7nm 4-tile FakeRAM7 simulation ($(VVP))..."
	@$(VVP) "$(ASIC_QUAD_ASAP7_BLD)/tb_mr4_quad_asap7.vvp"
	@$(DOT_CLEAN_CMD)

asap7-tile-flow: generate-asap7-quad
	@mkdir -p "$(ASIC_BLD)/orfs"
	@if [ "$(ORFS_USE_DOCKER)" = "1" ]; then \
		command -v docker >/dev/null 2>&1 || { echo "[FAIL] docker not found in PATH."; exit 1; }; \
		STALE=$$(docker ps -q --filter "ancestor=$(ORFS_DOCKER_IMAGE)" 2>/dev/null); \
		if [ -n "$$STALE" ]; then echo "[WARN] Stopping leftover ORFS container(s): $$STALE"; docker rm -f $$STALE >/dev/null; fi; \
		HOST_ROOT="$(CURDIR)"; \
		if command -v cygpath >/dev/null 2>&1; then HOST_ROOT="$$(cygpath -w "$(CURDIR)")"; fi; \
		DOCKER_USER_FLAG=""; \
		if [ "$$(uname -s)" = "Linux" ]; then DOCKER_USER_FLAG="-u $$(id -u):$$(id -g)"; fi; \
		echo "==> Hardening 7nm ASAP7 FakeRAM7 mr4_tile macro in Docker..."; \
		MSYS_NO_PATHCONV=1 docker run --rm $$DOCKER_USER_FLAG \
			-v "$$HOST_ROOT:/work/mr4" \
			"$(ORFS_DOCKER_IMAGE)" \
			bash -c 'cd /OpenROAD-flow-scripts && [ -f ./env.sh ] && source ./env.sh; exec make -C /OpenROAD-flow-scripts/flow DESIGN_CONFIG=/work/mr4/asic/mr4_tile_asap7/config.mk WORK_HOME=/work/mr4/build/asic/orfs PLATFORM=asap7 $(ORFS_EXTRA_ARGS) finish generate_abstract'; \
	else \
		bash -c 'cd "$(ORFS_ROOT)" && [ -f ./env.sh ] && source ./env.sh; exec "$(MAKE)" -C "$(ORFS_ROOT)/flow" DESIGN_CONFIG="$(CURDIR)/asic/mr4_tile_asap7/config.mk" WORK_HOME="$(CURDIR)/$(ASIC_BLD)/orfs" PLATFORM=asap7 $(ORFS_EXTRA_ARGS) finish generate_abstract'; \
	fi
	@echo "==> Hardened 7nm mr4_tile abstracts ready under: $(ASIC_BLD)/orfs/results/asap7/mr4_tile_asap7/base/"
	@$(DOT_CLEAN_CMD)

asap7-quad-flow:
	@TILE_OUT="$(ASIC_BLD)/orfs/results/asap7/mr4_tile_asap7/base"; \
	if [ ! -f "$$TILE_OUT/mr4_tile.lef" ] || [ ! -f "$$TILE_OUT/6_final.gds" ]; then \
		echo "[FAIL] Hardened 7nm mr4_tile abstracts not found under $$TILE_OUT. Run 'make asap7-tile-flow' first."; exit 1; \
	fi
	@if [ ! -f "$(ASIC_QUAD_ASAP7_BLD)/$(ASIC_QUAD_TOP).sv" ]; then \
		"$(MAKE)" generate-asap7-quad; \
	fi
	@mkdir -p "$(ASIC_BLD)/orfs"
	@if [ "$(ORFS_USE_DOCKER)" = "1" ]; then \
		command -v docker >/dev/null 2>&1 || { echo "[FAIL] docker not found in PATH."; exit 1; }; \
		STALE=$$(docker ps -q --filter "ancestor=$(ORFS_DOCKER_IMAGE)" 2>/dev/null); \
		if [ -n "$$STALE" ]; then echo "[WARN] Stopping leftover ORFS container(s): $$STALE"; docker rm -f $$STALE >/dev/null; fi; \
		HOST_ROOT="$(CURDIR)"; \
		if command -v cygpath >/dev/null 2>&1; then HOST_ROOT="$$(cygpath -w "$(CURDIR)")"; fi; \
		DOCKER_USER_FLAG=""; \
		if [ "$$(uname -s)" = "Linux" ]; then DOCKER_USER_FLAG="-u $$(id -u):$$(id -g)"; fi; \
		echo "==> Assembling 4-tile 7nm ASAP7 mr4_quad_top in Docker..."; \
		MSYS_NO_PATHCONV=1 docker run --rm $$DOCKER_USER_FLAG \
			-v "$$HOST_ROOT:/work/mr4" \
			"$(ORFS_DOCKER_IMAGE)" \
			bash -c 'cd /OpenROAD-flow-scripts && [ -f ./env.sh ] && source ./env.sh; exec make -C /OpenROAD-flow-scripts/flow DESIGN_CONFIG=/work/mr4/asic/mr4_quad_asap7/config.mk WORK_HOME=/work/mr4/build/asic/orfs PLATFORM=asap7 $(ORFS_EXTRA_ARGS) $(ORFS_TARGET)'; \
	else \
		bash -c 'cd "$(ORFS_ROOT)" && [ -f ./env.sh ] && source ./env.sh; exec "$(MAKE)" -C "$(ORFS_ROOT)/flow" DESIGN_CONFIG="$(CURDIR)/asic/mr4_quad_asap7/config.mk" WORK_HOME="$(CURDIR)/$(ASIC_BLD)/orfs" PLATFORM=asap7 $(ORFS_EXTRA_ARGS) $(ORFS_TARGET)'; \
	fi
	@echo "==> 4-Tile 7nm ASAP7 GDSII ready under: $(ASIC_BLD)/orfs/results/asap7/mr4_quad_top_asap7/base/"
	@$(DOT_CLEAN_CMD)

# ------------------------------------------------------------------------------
# 2D Mesh / Torus NoC 4x4 (16-Tile) Hierarchical ASIC Cluster (Track F.2)
# ------------------------------------------------------------------------------

$(ASIC_MESH16_BLD):
	mkdir -p $@

generate-asic-mesh: setup | $(ASIC_MESH16_BLD)
	@echo "==> Assembling unified Tile Boot ROM ($(ASIC_TILE_BOOT_PROGRAM)) -> $(ASIC_MESH16_BLD)/tile_boot.hex..."
	@$(MR4ASM) -I $(LIB_DIR) "$(ASIC_TILE_BOOT_PROGRAM)" --hex -o "$(ASIC_MESH16_BLD)/tile_boot.hex" -l "$(ASIC_MESH16_BLD)/tile_boot.lst"
	@echo "==> Generating 7nm ASAP7 FakeRAM7 2D Mesh mr4_mesh_tile.sv + $(ASIC_MESH_COLS)x$(ASIC_MESH_ROWS) $(ASIC_MESH_TOP).sv..."
	@cd $(ROHD_DIR) && $(DART) run bin/generate_asic_mesh.dart \
		--boot-hex "$(CURDIR)/$(ASIC_MESH16_BLD)/tile_boot.hex" \
		--boot-rom-base "$(ASIC_BOOT_ROM_BASE)" \
		--boot-rom-words "$(ASIC_BOOT_ROM_WORDS)" \
		--out "$(CURDIR)/$(ASIC_MESH16_BLD)" \
		--mem-target sram1p \
		--sram-pdk asap7 \
		--mem-words 2048 \
		--mem-latency 2 \
		--clk-mhz 2500 \
		--uart-divisor "$(FAKERAM_UART_DIVISOR)" \
		--mesh-cols "$(ASIC_MESH_COLS)" \
		--mesh-rows "$(ASIC_MESH_ROWS)" \
		$(if $(filter 1,$(ASIC_MESH_TORUS)),--torus,) \
		$(if $(filter 1,$(ASIC_MESH_PIPELINE_ROUTER)),--pipeline-router,) \
		$(if $(filter 1,$(ASIC_ENABLE_FPU)),--enable-fpu,) \
		$(if $(filter 1,$(ASIC_ENABLE_5STAGE)),--enable-5stage,) \
		$(if $(filter 5 7 8,$(ASIC_PIPELINE_DEPTH)),--pipeline-depth $(ASIC_PIPELINE_DEPTH),) \
		$(if $(filter-out 0,$(ASIC_BTB_ENTRIES)),--btb-entries "$(ASIC_BTB_ENTRIES)",) \
		--noc-fifo-depth "$(ASIC_TILE_NOC_FIFO)" \
		--top-name "$(ASIC_MESH_TOP)"
	@$(DOT_CLEAN_CMD)

asic-mesh-check: generate-asic-mesh
	@echo "==> Checking $(ASIC_MESH16_BLD)/mr4_mesh_tile.sv for forbidden FPGA primitives..."
	@if grep -n -E "EHXPLLL|ODDRX1F|ram_style|syn_useioff|\\\$$readmemh" "$(ASIC_MESH16_BLD)/mr4_mesh_tile.sv"; then \
		echo "[FAIL] Forbidden FPGA primitive or \$$readmemh found!"; exit 1; \
	fi
	@echo "==> Running Yosys preflight on 7nm ASAP7 mr4_mesh_tile & $(ASIC_MESH_TOP)..."
	@$(YOSYS) -l "$(ASIC_MESH16_BLD)/tile_check.log" \
		-p "read_verilog -sv -DSYNTHESIS asic/mr4_fakeram/bb/fakeram_bb.sv $(ASIC_MESH16_BLD)/mr4_mesh_tile.sv; hierarchy -check -top mr4_mesh_tile; proc; opt; check -assert; stat" | tail -n 25
	@$(YOSYS) -l "$(ASIC_MESH16_BLD)/mesh16_check.log" \
		-p "read_verilog -sv -DSYNTHESIS $(ASIC_MESH16_BLD)/$(ASIC_MESH_TOP).sv; hierarchy -check -top $(ASIC_MESH_TOP); proc; opt; check -assert; stat" | tail -n 20
	@$(PYTHON) tools/check_orfs_config.py asic/mr4_mesh_tile_asap7/config.mk asic/mr4_mesh16_asap7/config.mk
	@echo "==> [PASS] 4x4 2D Mesh tile & hierarchical top preflight clean!"
	@$(DOT_CLEAN_CMD)

asic-mesh-sim:
	@"$(MAKE)" generate-asic-mesh FAKERAM_UART_DIVISOR="$(ASIC_SRAM_SIM_DIV)"
	@echo "==> Compiling 4-state -DSYNTHESIS 4x4 (16-tile) 2D Mesh sim with $(IVERILOG)..."
	@$(IVERILOG) -g2012 -DSYNTHESIS -DUART_DIV_OVERRIDE=$(ASIC_SRAM_SIM_DIV) \
		-o "$(ASIC_MESH16_BLD)/tb_mr4_mesh16.vvp" \
		asic/mr4_fakeram/sim/fakeram_models.sv \
		asic/mr4_mesh16_asap7/tb_mr4_mesh16.sv \
		"$(ASIC_MESH16_BLD)/$(ASIC_MESH_TOP)_sim.sv"
	@echo "==> Running 4-state 4x4 (16-tile) 2D Mesh simulation ($(VVP))..."
	@$(VVP) "$(ASIC_MESH16_BLD)/tb_mr4_mesh16.vvp"
	@$(DOT_CLEAN_CMD)

asic-mesh-verilator:
	@"$(MAKE)" generate-asic-mesh FAKERAM_UART_DIVISOR="$(ASIC_SRAM_SIM_DIV)"
	@echo "==> Compiling 4x4 (16-tile) 2D Mesh sim with $(VERILATOR) --binary --timing..."
	@$(VERILATOR) --binary --timing -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL -Wno-UNOPTFLAT -Wno-CASEINCOMPLETE \
		-DSYNTHESIS -DUART_DIV_OVERRIDE=$(ASIC_SRAM_SIM_DIV) \
		--top-module tb_mr4_mesh16 \
		--Mdir "$(ASIC_MESH16_BLD)/obj_dir" \
		-o Vtb_mr4_mesh16 \
		asic/mr4_fakeram/sim/fakeram_models.sv \
		asic/mr4_mesh16_asap7/tb_mr4_mesh16.sv \
		"$(ASIC_MESH16_BLD)/$(ASIC_MESH_TOP)_sim.sv"
	@echo "==> Running Verilator 4x4 (16-tile) 2D Mesh simulation..."
	@"$(ASIC_MESH16_BLD)/obj_dir/Vtb_mr4_mesh16"
	@$(DOT_CLEAN_CMD)

asap7-mesh-tile-flow: generate-asic-mesh
	@$(PYTHON) tools/check_orfs_config.py asic/mr4_mesh_tile_asap7/config.mk
	@mkdir -p "$(ASIC_BLD)/orfs/logs/asap7/mr4_mesh_tile_asap7/base" \
	          "$(ASIC_BLD)/orfs/objects/asap7/mr4_mesh_tile_asap7/base" \
	          "$(ASIC_BLD)/orfs/reports/asap7/mr4_mesh_tile_asap7/base" \
	          "$(ASIC_BLD)/orfs/results/asap7/mr4_mesh_tile_asap7/base"
	@if [ "$(ORFS_USE_DOCKER)" = "1" ]; then \
		command -v docker >/dev/null 2>&1 || { echo "[FAIL] docker not found in PATH."; exit 1; }; \
		STALE=$$(docker ps -q --filter "ancestor=$(ORFS_DOCKER_IMAGE)" 2>/dev/null); \
		if [ -n "$$STALE" ]; then echo "[WARN] Stopping leftover ORFS container(s): $$STALE"; docker rm -f $$STALE >/dev/null; fi; \
		HOST_ROOT="$(CURDIR)"; \
		if command -v cygpath >/dev/null 2>&1; then HOST_ROOT="$$(cygpath -w "$(CURDIR)")"; fi; \
		DOCKER_USER_FLAG=""; \
		if [ "$$(uname -s)" = "Linux" ]; then DOCKER_USER_FLAG="-u $$(id -u):$$(id -g)"; fi; \
		echo "==> Hardening 7nm ASAP7 2D Mesh mr4_mesh_tile macro in Docker..."; \
		MSYS_NO_PATHCONV=1 docker run --rm $$DOCKER_USER_FLAG \
			-v "$$HOST_ROOT:/work/mr4" \
			"$(ORFS_DOCKER_IMAGE)" \
			bash -c 'cd /OpenROAD-flow-scripts && [ -f ./env.sh ] && source ./env.sh; exec make -C /OpenROAD-flow-scripts/flow DESIGN_CONFIG=/work/mr4/asic/mr4_mesh_tile_asap7/config.mk WORK_HOME=/work/mr4/build/asic/orfs PLATFORM=asap7 $(ORFS_EXTRA_ARGS) finish generate_abstract'; \
	else \
		bash -c 'cd "$(ORFS_ROOT)" && [ -f ./env.sh ] && source ./env.sh; exec "$(MAKE)" -C "$(ORFS_ROOT)/flow" DESIGN_CONFIG="$(CURDIR)/asic/mr4_mesh_tile_asap7/config.mk" WORK_HOME="$(CURDIR)/$(ASIC_BLD)/orfs" PLATFORM=asap7 $(ORFS_EXTRA_ARGS) finish generate_abstract'; \
	fi
	@echo "==> Hardened 7nm mr4_mesh_tile abstracts ready under: $(ASIC_BLD)/orfs/results/asap7/mr4_mesh_tile_asap7/base/"
	@$(DOT_CLEAN_CMD)

asap7-mesh16-flow:
	@TILE_OUT="$(ASIC_BLD)/orfs/results/asap7/mr4_mesh_tile_asap7/base"; \
	if [ ! -f "$$TILE_OUT/mr4_mesh_tile.lef" ] || [ ! -f "$$TILE_OUT/6_final.gds" ]; then \
		echo "[FAIL] Hardened 7nm mr4_mesh_tile abstracts not found under $$TILE_OUT. Run 'make asap7-mesh-tile-flow' first."; exit 1; \
	fi
	@if [ ! -f "$(ASIC_MESH16_BLD)/$(ASIC_MESH_TOP).sv" ]; then \
		"$(MAKE)" generate-asic-mesh; \
	fi
	@$(PYTHON) tools/check_orfs_config.py asic/mr4_mesh16_asap7/config.mk
	@mkdir -p "$(ASIC_BLD)/orfs/logs/asap7/mr4_mesh16_top_asap7/base" \
	          "$(ASIC_BLD)/orfs/objects/asap7/mr4_mesh16_top_asap7/base" \
	          "$(ASIC_BLD)/orfs/reports/asap7/mr4_mesh16_top_asap7/base" \
	          "$(ASIC_BLD)/orfs/results/asap7/mr4_mesh16_top_asap7/base"
	@if [ "$(ORFS_USE_DOCKER)" = "1" ]; then \
		command -v docker >/dev/null 2>&1 || { echo "[FAIL] docker not found in PATH."; exit 1; }; \
		STALE=$$(docker ps -q --filter "ancestor=$(ORFS_DOCKER_IMAGE)" 2>/dev/null); \
		if [ -n "$$STALE" ]; then echo "[WARN] Stopping leftover ORFS container(s): $$STALE"; docker rm -f $$STALE >/dev/null; fi; \
		HOST_ROOT="$(CURDIR)"; \
		if command -v cygpath >/dev/null 2>&1; then HOST_ROOT="$$(cygpath -w "$(CURDIR)")"; fi; \
		DOCKER_USER_FLAG=""; \
		if [ "$$(uname -s)" = "Linux" ]; then DOCKER_USER_FLAG="-u $$(id -u):$$(id -g)"; fi; \
		echo "==> Assembling 4x4 (16-tile) 7nm ASAP7 $(ASIC_MESH_TOP) in Docker..."; \
		MSYS_NO_PATHCONV=1 docker run --rm $$DOCKER_USER_FLAG \
			-v "$$HOST_ROOT:/work/mr4" \
			"$(ORFS_DOCKER_IMAGE)" \
			bash -c 'cd /OpenROAD-flow-scripts && [ -f ./env.sh ] && source ./env.sh; exec make -C /OpenROAD-flow-scripts/flow DESIGN_CONFIG=/work/mr4/asic/mr4_mesh16_asap7/config.mk WORK_HOME=/work/mr4/build/asic/orfs PLATFORM=asap7 $(ORFS_EXTRA_ARGS) $(ORFS_TARGET)'; \
	else \
		bash -c 'cd "$(ORFS_ROOT)" && [ -f ./env.sh ] && source ./env.sh; exec "$(MAKE)" -C "$(ORFS_ROOT)/flow" DESIGN_CONFIG="$(CURDIR)/asic/mr4_mesh16_asap7/config.mk" WORK_HOME="$(CURDIR)/$(ASIC_BLD)/orfs" PLATFORM=asap7 $(ORFS_EXTRA_ARGS) $(ORFS_TARGET)'; \
	fi
	@echo "==> 4x4 (16-Tile) 7nm ASAP7 2D Mesh GDSII ready under: $(ASIC_BLD)/orfs/results/asap7/mr4_mesh16_top_asap7/base/"
	@$(DOT_CLEAN_CMD)

# ------------------------------------------------------------------------------
# 256-Core (16x16) 2-Level Hierarchical MR4 Node (Phase 4 Track M)
# ------------------------------------------------------------------------------

$(ASIC_NODE256_BLD):
	mkdir -p $@

generate-asic-node256: setup | $(ASIC_NODE256_BLD)
	@echo "==> Assembling unified 256-Core Boot ROM ($(ASIC_NODE256_BOOT)) -> $(ASIC_NODE256_BLD)/node256_boot.hex..."
	@$(MR4ASM) -I $(LIB_DIR) "$(ASIC_NODE256_BOOT)" --hex -o "$(ASIC_NODE256_BLD)/node256_boot.hex" -l "$(ASIC_NODE256_BLD)/node256_boot.lst"
	@echo "==> Generating 2-level 256-Core Node (mr4_mesh_tile_256 -> mr4_supertile_4x4 -> $(ASIC_NODE256_TOP))..."
	@cd $(ROHD_DIR) && $(DART) run bin/generate_asic_node256.dart \
		--boot-hex "$(CURDIR)/$(ASIC_NODE256_BLD)/node256_boot.hex" \
		--boot-rom-base "$(ASIC_BOOT_ROM_BASE)" \
		--boot-rom-words "$(ASIC_BOOT_ROM_WORDS)" \
		--out "$(CURDIR)/$(ASIC_NODE256_BLD)" \
		--mem-target sram1p \
		--sram-pdk asap7 \
		--mem-words 2048 \
		--mem-latency 2 \
		--clk-mhz 2500 \
		--uart-divisor "$(FAKERAM_UART_DIVISOR)" \
		$(if $(filter 1,$(ASIC_NODE256_TORUS)),--torus,) \
		--noc-fifo-depth "$(ASIC_TILE_NOC_FIFO)" \
		--top-name "$(ASIC_NODE256_TOP)"
	@$(DOT_CLEAN_CMD)

asic-node256-check: generate-asic-node256
	@echo "==> Checking $(ASIC_NODE256_BLD)/*.sv for forbidden FPGA primitives..."
	@if grep -n -E "EHXPLLL|ODDRX1F|ram_style|syn_useioff|\\\$$readmemh" \
		"$(ASIC_NODE256_BLD)/mr4_mesh_tile_256.sv" \
		"$(ASIC_NODE256_BLD)/mr4_supertile_4x4.sv" \
		"$(ASIC_NODE256_BLD)/$(ASIC_NODE256_TOP).sv"; then \
		echo "[FAIL] Forbidden FPGA primitive or \$$readmemh found!"; exit 1; \
	fi
	@echo "==> Running Yosys structural check on all 3 hierarchy levels..."
	@$(YOSYS) -l "$(ASIC_NODE256_BLD)/tile256_check.log" \
		-p "read_verilog -sv -DSYNTHESIS asic/mr4_fakeram/bb/fakeram_bb.sv $(ASIC_NODE256_BLD)/mr4_mesh_tile_256.sv; hierarchy -check -top mr4_mesh_tile_256; proc; opt; check -assert; stat" | tail -n 20
	@$(YOSYS) -l "$(ASIC_NODE256_BLD)/supertile_check.log" \
		-p "read_verilog -sv -DSYNTHESIS $(ASIC_NODE256_BLD)/mr4_supertile_4x4.sv; hierarchy -check -top mr4_supertile_4x4; proc; opt; check -assert; stat" | tail -n 15
	@$(YOSYS) -l "$(ASIC_NODE256_BLD)/node256_check.log" \
		-p "read_verilog -sv -DSYNTHESIS $(ASIC_NODE256_BLD)/$(ASIC_NODE256_TOP).sv; hierarchy -check -top $(ASIC_NODE256_TOP); proc; opt; check -assert; stat" | tail -n 15
	@$(PYTHON) tools/check_orfs_config.py \
		asic/mr4_node256_tile_asap7/config.mk \
		asic/mr4_supertile16_asap7/config.mk \
		asic/mr4_node256_asap7/config.mk
	@echo "==> [PASS] 256-Core 2-level hierarchy & ORFS preflight clean!"
	@$(DOT_CLEAN_CMD)

asic-node256-verilator:
	@"$(MAKE)" generate-asic-node256 FAKERAM_UART_DIVISOR="$(ASIC_SRAM_SIM_DIV)"
	@echo "==> Compiling 256-Core Full-Chip Verilator sim (256x dirty FakeRAM7 = 1 MB SRAM)..."
	@$(VERILATOR) --binary --timing -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL -Wno-UNOPTFLAT -Wno-CASEINCOMPLETE \
		-DSYNTHESIS -DMR4_HIER_SIM -DUART_DIV_OVERRIDE=$(ASIC_SRAM_SIM_DIV) \
		--top-module tb_mr4_node256 \
		--Mdir "$(ASIC_NODE256_BLD)/obj_node256" \
		-o Vtb_mr4_node256 \
		asic/mr4_fakeram/sim/fakeram_models.sv \
		asic/mr4_node256_asap7/tb_mr4_node256.sv \
		"$(ASIC_NODE256_BLD)/mr4_mesh_tile_256.sv" \
		"$(ASIC_NODE256_BLD)/mr4_supertile_4x4.sv" \
		"$(ASIC_NODE256_BLD)/$(ASIC_NODE256_TOP).sv"
	@echo "==> Running 256-Core Full-Chip Verilator simulation..."
	@"$(ASIC_NODE256_BLD)/obj_node256/Vtb_mr4_node256"
	@"$(MAKE)" asic-node256-bisection
	@$(DOT_CLEAN_CMD)

asic-node256-bisection:
	@echo "==> Compiling 16x16 Mesh vs Torus Bisection Bandwidth Benchmark..."
	@$(VERILATOR) --binary --timing -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL -Wno-UNOPTFLAT -Wno-CASEINCOMPLETE -Wno-MODDUP \
		--top-module tb_bisection256 \
		--Mdir "$(ASIC_NODE256_BLD)/obj_bisect256" \
		-o Vtb_bisection256 \
		asic/mr4_node256_asap7/tb_bisection256.sv \
		"$(ASIC_NODE256_BLD)/mr4_mesh_router_256.sv" \
		"$(ASIC_NODE256_BLD)/mr4_torus_router_256.sv"
	@echo "==> Running 16x16 Mesh vs Torus Bisection Bandwidth Benchmark..."
	@"$(ASIC_NODE256_BLD)/obj_bisect256/Vtb_bisection256"
	@$(DOT_CLEAN_CMD)

asap7-node256-tile-flow: generate-asic-node256
	@$(PYTHON) tools/check_orfs_config.py asic/mr4_node256_tile_asap7/config.mk
	@mkdir -p "$(ASIC_BLD)/orfs/logs/asap7/mr4_node256_tile_asap7/base" \
	          "$(ASIC_BLD)/orfs/objects/asap7/mr4_node256_tile_asap7/base" \
	          "$(ASIC_BLD)/orfs/reports/asap7/mr4_node256_tile_asap7/base" \
	          "$(ASIC_BLD)/orfs/results/asap7/mr4_node256_tile_asap7/base"
	@if [ "$(ORFS_USE_DOCKER)" = "1" ]; then \
		command -v docker >/dev/null 2>&1 || { echo "[FAIL] docker not found in PATH."; exit 1; }; \
		STALE=$$(docker ps -q --filter "ancestor=$(ORFS_DOCKER_IMAGE)" 2>/dev/null); \
		if [ -n "$$STALE" ]; then echo "[WARN] Stopping leftover ORFS container(s): $$STALE"; docker rm -f $$STALE >/dev/null; fi; \
		HOST_ROOT="$(CURDIR)"; \
		if command -v cygpath >/dev/null 2>&1; then HOST_ROOT="$$(cygpath -w "$(CURDIR)")"; fi; \
		DOCKER_USER_FLAG=""; \
		if [ "$$(uname -s)" = "Linux" ]; then DOCKER_USER_FLAG="-u $$(id -u):$$(id -g)"; fi; \
		echo "==> Hardening Level-0 7nm ASAP7 mr4_mesh_tile_256 in Docker..."; \
		MSYS_NO_PATHCONV=1 docker run --rm $$DOCKER_USER_FLAG \
			-v "$$HOST_ROOT:/work/mr4" \
			"$(ORFS_DOCKER_IMAGE)" \
			bash -c 'cd /OpenROAD-flow-scripts && [ -f ./env.sh ] && source ./env.sh; exec make -C /OpenROAD-flow-scripts/flow DESIGN_CONFIG=/work/mr4/asic/mr4_node256_tile_asap7/config.mk WORK_HOME=/work/mr4/build/asic/orfs PLATFORM=asap7 $(ORFS_EXTRA_ARGS) finish generate_abstract'; \
	else \
		bash -c 'cd "$(ORFS_ROOT)" && [ -f ./env.sh ] && source ./env.sh; exec "$(MAKE)" -C "$(ORFS_ROOT)/flow" DESIGN_CONFIG="$(CURDIR)/asic/mr4_node256_tile_asap7/config.mk" WORK_HOME="$(CURDIR)/$(ASIC_BLD)/orfs" PLATFORM=asap7 $(ORFS_EXTRA_ARGS) finish generate_abstract'; \
	fi
	@$(DOT_CLEAN_CMD)

asap7-supertile16-flow:
	@TILE_OUT="$(ASIC_BLD)/orfs/results/asap7/mr4_node256_tile_asap7/base"; \
	if [ ! -f "$$TILE_OUT/mr4_mesh_tile_256.lef" ] || [ ! -f "$$TILE_OUT/6_final.gds" ]; then \
		echo "[FAIL] Hardened mr4_mesh_tile_256 abstracts not found. Run 'make asap7-node256-tile-flow' first."; exit 1; \
	fi
	@$(PYTHON) tools/check_orfs_config.py asic/mr4_supertile16_asap7/config.mk
	@mkdir -p "$(ASIC_BLD)/orfs/logs/asap7/mr4_supertile16_asap7/base" \
	          "$(ASIC_BLD)/orfs/objects/asap7/mr4_supertile16_asap7/base" \
	          "$(ASIC_BLD)/orfs/reports/asap7/mr4_supertile16_asap7/base" \
	          "$(ASIC_BLD)/orfs/results/asap7/mr4_supertile16_asap7/base"
	@if [ "$(ORFS_USE_DOCKER)" = "1" ]; then \
		command -v docker >/dev/null 2>&1 || { echo "[FAIL] docker not found in PATH."; exit 1; }; \
		STALE=$$(docker ps -q --filter "ancestor=$(ORFS_DOCKER_IMAGE)" 2>/dev/null); \
		if [ -n "$$STALE" ]; then echo "[WARN] Stopping leftover ORFS container(s): $$STALE"; docker rm -f $$STALE >/dev/null; fi; \
		HOST_ROOT="$(CURDIR)"; \
		if command -v cygpath >/dev/null 2>&1; then HOST_ROOT="$$(cygpath -w "$(CURDIR)")"; fi; \
		DOCKER_USER_FLAG=""; \
		if [ "$$(uname -s)" = "Linux" ]; then DOCKER_USER_FLAG="-u $$(id -u):$$(id -g)"; fi; \
		echo "==> Hardening Level-1 7nm ASAP7 4x4 mr4_supertile_4x4 in Docker..."; \
		MSYS_NO_PATHCONV=1 docker run --rm $$DOCKER_USER_FLAG \
			-v "$$HOST_ROOT:/work/mr4" \
			"$(ORFS_DOCKER_IMAGE)" \
			bash -c 'cd /OpenROAD-flow-scripts && [ -f ./env.sh ] && source ./env.sh; exec make -C /OpenROAD-flow-scripts/flow DESIGN_CONFIG=/work/mr4/asic/mr4_supertile16_asap7/config.mk WORK_HOME=/work/mr4/build/asic/orfs PLATFORM=asap7 $(ORFS_EXTRA_ARGS) finish generate_abstract'; \
	else \
		bash -c 'cd "$(ORFS_ROOT)" && [ -f ./env.sh ] && source ./env.sh; exec "$(MAKE)" -C "$(ORFS_ROOT)/flow" DESIGN_CONFIG="$(CURDIR)/asic/mr4_supertile16_asap7/config.mk" WORK_HOME="$(CURDIR)/$(ASIC_BLD)/orfs" PLATFORM=asap7 $(ORFS_EXTRA_ARGS) finish generate_abstract'; \
	fi
	@$(DOT_CLEAN_CMD)

asap7-node256-flow:
	@ST_OUT="$(ASIC_BLD)/orfs/results/asap7/mr4_supertile16_asap7/base"; \
	if [ ! -f "$$ST_OUT/mr4_supertile_4x4.lef" ] || [ ! -f "$$ST_OUT/6_final.gds" ]; then \
		echo "[FAIL] Hardened mr4_supertile_4x4 abstracts not found. Run 'make asap7-supertile16-flow' first."; exit 1; \
	fi
	@$(PYTHON) tools/check_orfs_config.py asic/mr4_node256_asap7/config.mk
	@mkdir -p "$(ASIC_BLD)/orfs/logs/asap7/mr4_node256_asap7/base" \
	          "$(ASIC_BLD)/orfs/objects/asap7/mr4_node256_asap7/base" \
	          "$(ASIC_BLD)/orfs/reports/asap7/mr4_node256_asap7/base" \
	          "$(ASIC_BLD)/orfs/results/asap7/mr4_node256_asap7/base"
	@if [ "$(ORFS_USE_DOCKER)" = "1" ]; then \
		command -v docker >/dev/null 2>&1 || { echo "[FAIL] docker not found in PATH."; exit 1; }; \
		STALE=$$(docker ps -q --filter "ancestor=$(ORFS_DOCKER_IMAGE)" 2>/dev/null); \
		if [ -n "$$STALE" ]; then echo "[WARN] Stopping leftover ORFS container(s): $$STALE"; docker rm -f $$STALE >/dev/null; fi; \
		HOST_ROOT="$(CURDIR)"; \
		if command -v cygpath >/dev/null 2>&1; then HOST_ROOT="$$(cygpath -w "$(CURDIR)")"; fi; \
		DOCKER_USER_FLAG=""; \
		if [ "$$(uname -s)" = "Linux" ]; then DOCKER_USER_FLAG="-u $$(id -u):$$(id -g)"; fi; \
		echo "==> Assembling Level-2 7nm ASAP7 256-Core mr4_node256_top (9.15 mm^2) in Docker..."; \
		MSYS_NO_PATHCONV=1 docker run --rm $$DOCKER_USER_FLAG \
			-v "$$HOST_ROOT:/work/mr4" \
			"$(ORFS_DOCKER_IMAGE)" \
			bash -c 'cd /OpenROAD-flow-scripts && [ -f ./env.sh ] && source ./env.sh; exec make -C /OpenROAD-flow-scripts/flow DESIGN_CONFIG=/work/mr4/asic/mr4_node256_asap7/config.mk WORK_HOME=/work/mr4/build/asic/orfs PLATFORM=asap7 $(ORFS_EXTRA_ARGS) $(ORFS_TARGET)'; \
	else \
		bash -c 'cd "$(ORFS_ROOT)" && [ -f ./env.sh ] && source ./env.sh; exec "$(MAKE)" -C "$(ORFS_ROOT)/flow" DESIGN_CONFIG="$(CURDIR)/asic/mr4_node256_asap7/config.mk" WORK_HOME="$(CURDIR)/$(ASIC_BLD)/orfs" PLATFORM=asap7 $(ORFS_EXTRA_ARGS) $(ORFS_TARGET)'; \
	fi
	@$(DOT_CLEAN_CMD)

# Validate all ORFS config.mk / IO_CONSTRAINTS / MACRO_PLACEMENT_TCL files before Docker runs
orfs-preflight:
	@$(PYTHON) tools/check_orfs_config.py

# Summarize a completed ORFS run (e.g. make orfs-report ASIC_PLATFORM=asap7 ASIC_DESIGN=mr4_mesh16_top_asap7)
orfs-report:
	@$(PYTHON) tools/check_orfs_config.py --report "$(ASIC_PLATFORM)" "$(if $(ASIC_DESIGN),$(ASIC_DESIGN),mr4_mesh16_top_asap7)"

# Phase 4 Track N.1: Shuttle Tapeout Signoff Audit & Reproducible Release Packaging
TAPEOUT_TARGET ?= tt_um_mr4_sky130hd

.PHONY: tapeout-verify tapeout-package
tapeout-verify:
	@$(PYTHON) tools/check_orfs_config.py
	@$(PYTHON) tapeout/scripts/package_release.py --verify-only
	@$(PYTHON) tapeout/scripts/tt_bringup.py --selftest

tapeout-package:
	@$(PYTHON) tapeout/scripts/package_release.py --target "$(TAPEOUT_TARGET)"

# Phase 4 Track N.2: Automated Live-FPGA Soak Harness offline self-test (real Mr OS sim + mocks)
.PHONY: hw-soak-selftest
hw-soak-selftest:
	@$(PYTHON) tools/hw_soak.py --selftest

# Clean cached ORFS outputs so config.mk / PDN / routing-layer edits rebuild cleanly.
# Examples:
#   make asic-clean                                   # cleans nangate45 only
#   make asic-clean ASIC_DESIGN=mr4_tile              # cleans nangate45/mr4_tile only
#   make asic-clean ASIC_PLATFORM=asap7               # cleans asap7 only
#   make asic-clean ASIC_PLATFORM=all                 # cleans all ORFS platforms
asic-clean:
	@if [ "$(ASIC_PLATFORM)" = "all" ]; then \
		echo "==> Removing all cached ORFS outputs ($(ASIC_BLD)/orfs)..."; \
		rm -rf "$(ASIC_BLD)/orfs"; \
	elif [ -n "$(ASIC_DESIGN)" ]; then \
		echo "==> Removing cached ORFS outputs for $(ASIC_PLATFORM)/$(ASIC_DESIGN)..."; \
		rm -rf "$(ASIC_BLD)/orfs/results/$(ASIC_PLATFORM)/$(ASIC_DESIGN)" \
		       "$(ASIC_BLD)/orfs/objects/$(ASIC_PLATFORM)/$(ASIC_DESIGN)" \
		       "$(ASIC_BLD)/orfs/logs/$(ASIC_PLATFORM)/$(ASIC_DESIGN)" \
		       "$(ASIC_BLD)/orfs/reports/$(ASIC_PLATFORM)/$(ASIC_DESIGN)"; \
	else \
		echo "==> Removing cached ORFS outputs for platform $(ASIC_PLATFORM)..."; \
		rm -rf "$(ASIC_BLD)/orfs/results/$(ASIC_PLATFORM)" \
		       "$(ASIC_BLD)/orfs/objects/$(ASIC_PLATFORM)" \
		       "$(ASIC_BLD)/orfs/logs/$(ASIC_PLATFORM)" \
		       "$(ASIC_BLD)/orfs/reports/$(ASIC_PLATFORM)"; \
	fi
	@$(DOT_CLEAN_CMD)

# ------------------------------------------------------------------------------
# Maintenance
# ------------------------------------------------------------------------------

dot-clean:
	@$(DOT_CLEAN_CMD)

# Installs the git hooks in tools/git-hooks into this clone's hooks
# directory. A different hook already there is kept as <name>.bak.
GIT_HOOKS_DIR := tools/git-hooks
GIT_HOOKS     := pre-commit

install-hooks:
	# Not a hook, but a handy alias
	@git config --global alias.ac '!f() { msg="$1"; shift; git add "$@" && git commit -m "$msg"; }; f'
	
	# Now a hook that does a dot_clean before commit.
	@git rev-parse --git-dir > /dev/null 2>&1 || { echo "[FAIL] Not inside a git repository."; exit 1; }
	@hooks="$$(git rev-parse --git-path hooks)"; mkdir -p "$$hooks"; \
	for h in $(GIT_HOOKS); do \
		src="$(GIT_HOOKS_DIR)/$$h"; dst="$$hooks/$$h"; \
		if [ -f "$$dst" ] && ! cmp -s "$$src" "$$dst"; then \
			cp "$$dst" "$$dst.bak" && echo "==> Kept the existing $$h hook as $$dst.bak"; \
		fi; \
		cp "$$src" "$$dst" && chmod +x "$$dst" && echo "==> Installed the $$h hook ($$dst)"; \
	done

clean:
	@echo "==> Cleaning build artifacts and generated SV files..."
	@rm -rf $(BUILD_DIR)
	@rm -f $(ROHD_DIR)/ulx3s_top_rohd.sv $(ROHD_DIR)/ulx3s_top_rohd.json \
	       $(ROHD_DIR)/ulx3s_top_rohd_out.config $(ROHD_DIR)/ulx3s_top_rohd.bit \
	       $(ROHD_DIR)/system_image.hex
	@$(DOT_CLEAN_CMD)

# --- OS & FAT32 SD Image Targets ---
COMPILE    ?= bin/compile
ASSEMBLE   ?= bin/assemble
MKSDIMG    ?= tools/mksdimage.py
SIM        ?= tools/mr4sim.py

OS_SRC_DIR ?= mr4src/act4
OS_BUILD   ?= build/os
SD_SRC_DIR ?= build/sd_root
SD_DATA_DIR ?= sdcard
SD_DATA_FILES := $(shell $(PYTHON) -c "import os,pathlib,sys; print(' '.join(pathlib.Path(r,f).as_posix() for r,_,fs in os.walk(sys.argv[1]) for f in fs if not f.startswith('._')))" "$(SD_DATA_DIR)")
SD_IMG     ?= /tmp/mr4_sd.img
SD_SIZE_MB ?= 16
SD_SPC     ?= 1

#######
# We need to define certain variables for each OS related build targets, the following macros help 
# us do that in a more compact way.


# $(1) = subdirectory under $(OS_SRC_DIR) (e.g. os or apps)
# $(2) = target base name (e.g. os_main or ls)
# $(3) = output extension (e.g. bin or prg)
define define_app_vars
$(eval UP := $(shell echo $(2) | tr '[:lower:]' '[:upper:]'))
$(eval EXT_UP := $(shell echo $(3) | tr '[:lower:]' '[:upper:]'))
$(UP)_A4      := $(OS_SRC_DIR)/$(1)/$(2).a4
$(UP)_ASM     := $(OS_BUILD)/$(2).asm
$(UP)_$(EXT_UP) := $(OS_BUILD)/$(2).$(3)
$(UP)_LST     := $(OS_BUILD)/$(2).lst
endef

# $(1) = subdirectory under $(OS_SRC_DIR) (e.g. os or apps)
# $(2) = space-separated list of target names
# $(3) = output extension (e.g. bin or prg)
define bulk_define_vars
$(foreach name,$(2),$(eval $(call define_app_vars,$(1),$(name),$(3))))
endef
#
#######

# First we make the os variables.
OS_BIN_NAMES := os_main os_main_thin
$(eval $(call bulk_define_vars,os,$(OS_BIN_NAMES),bin))

# Then we make the OS App variables.
OS_APP_NAMES := ls ps cat xi fibers mul asm act4c act4c_sh ui_demo ui_mon ui_mand wc grep tail more diff find reboot mbuild roff man g2048 checkers rogue fetch
$(eval $(call bulk_define_vars,apps,$(OS_APP_NAMES),prg))

OS_APP_PRGS := $(foreach app,$(OS_APP_NAMES),$(OS_BUILD)/$(app).prg)

.PHONY: os-build sd-img thin-root sim-os sim-bootos sim-eth-thinsrv sim-eth-mock os-test test-os test-thinsrv test-eth test-shell2 test-softtools test-stdlib test-act4-v3 test-lfn test-bootos clean-os

THIN_ROOT_DIR   ?= $(BUILD_DIR)/thin_root
ETH_THINSRV_UDP ?= 127.0.0.1:9000

BOOTOS_DELAY    ?= 2
BOOTOS_ASM      := $(OS_BUILD)/bootos.asm
BOOTOS_BIN      := $(OS_BUILD)/bootos.bin
BOOTOS_LST      := $(OS_BUILD)/bootos.lst
BOOTOS_ETH_ASM  := $(OS_BUILD)/bootos_eth.asm
BOOTOS_ETH_BIN  := $(OS_BUILD)/bootos_eth.bin
BOOTOS_ETH_LST  := $(OS_BUILD)/bootos_eth.lst
BOOTOS_THIN_BIN := $(OS_BUILD)/bootos_thin.bin
BOOTOS_THIN_LST := $(OS_BUILD)/bootos_thin.lst

$(OS_BUILD):
	mkdir -p $(OS_BUILD)

$(OS_MAIN_ASM): $(OS_MAIN_A4) $(wildcard $(OS_SRC_DIR)/os/*.a4) | $(OS_BUILD)
	$(COMPILE) $(OS_MAIN_A4) -o $(OS_MAIN_ASM) -I $(OS_SRC_DIR)/os -I lib

$(OS_MAIN_BIN) $(OS_MAIN_LST): $(OS_MAIN_ASM)
	$(MR4ASM) -I $(LIB_DIR) "$<" -o "$(OS_MAIN_BIN)" -l "$(OS_MAIN_LST)"

$(OS_MAIN_THIN_ASM): $(OS_MAIN_THIN_A4) $(wildcard $(OS_SRC_DIR)/os/*.a4) | $(OS_BUILD)
	$(COMPILE) $(OS_MAIN_THIN_A4) -o $(OS_MAIN_THIN_ASM) -I $(OS_SRC_DIR)/os -I lib

$(OS_MAIN_THIN_BIN) $(OS_MAIN_THIN_LST): $(OS_MAIN_THIN_ASM)
	$(MR4ASM) -I $(LIB_DIR) "$<" -o "$(OS_MAIN_THIN_BIN)" -l "$(OS_MAIN_THIN_LST)"

$(BOOTOS_ASM): $(OS_SRC_DIR)/os/bootos.a4 $(OS_SRC_DIR)/os/bootos_sd.a4 $(OS_SRC_DIR)/os/bootos_sd_stub.a4 $(OS_SRC_DIR)/os/bootos_eth.a4 $(OS_SRC_DIR)/os/bootos_eth_stub.a4 $(OS_SRC_DIR)/os/os_sd.a4 | $(OS_BUILD)
	$(COMPILE) $(OS_SRC_DIR)/os/bootos.a4 -o $(BOOTOS_ASM) -I $(OS_SRC_DIR)/os -I lib \
		-D BOOT_SD=1 -D BOOT_ETH=0 -D BOOT_DELAY=$(BOOTOS_DELAY) -D BOOT_LOAD_LIMIT=0xE300 --reloc-to 0xE300

$(BOOTOS_BIN) $(BOOTOS_LST): $(BOOTOS_ASM)
	$(MR4ASM) -I $(LIB_DIR) "$<" -o "$(BOOTOS_BIN)" -l "$(BOOTOS_LST)"

$(BOOTOS_ETH_ASM): $(OS_SRC_DIR)/os/bootos.a4 $(OS_SRC_DIR)/os/bootos_sd.a4 $(OS_SRC_DIR)/os/bootos_sd_stub.a4 $(OS_SRC_DIR)/os/bootos_eth.a4 $(OS_SRC_DIR)/os/bootos_eth_stub.a4 | $(OS_BUILD)
	$(COMPILE) $(OS_SRC_DIR)/os/bootos.a4 -o $(BOOTOS_ETH_ASM) -I $(OS_SRC_DIR)/os -I lib \
		-D BOOT_SD=0 -D BOOT_ETH=1 -D BOOT_DELAY=$(BOOTOS_DELAY) -D BOOT_LOAD_LIMIT=0xD800 --reloc-to 0xD800

$(BOOTOS_ETH_BIN) $(BOOTOS_ETH_LST): $(BOOTOS_ETH_ASM)
	$(MR4ASM) -I $(LIB_DIR) "$<" -o "$(BOOTOS_ETH_BIN)" -l "$(BOOTOS_ETH_LST)"

$(BOOTOS_THIN_BIN) $(BOOTOS_THIN_LST): mr4src/asm/bootos_thin.asm | $(OS_BUILD)
	$(MR4ASM) -I $(LIB_DIR) "$<" -o "$(BOOTOS_THIN_BIN)" -l "$(BOOTOS_THIN_LST)"

$(OS_BUILD)/%.asm: $(OS_SRC_DIR)/apps/%.a4 $(OS_SRC_DIR)/apps/roff_inc.a4 lib/sys.a4 lib/ui.a4 lib/net.a4 lib/fiber.a4 lib/term.a4 | $(OS_BUILD)
	$(COMPILE) $< -o $@ -I $(OS_SRC_DIR)/os -I $(OS_SRC_DIR)/apps -I lib --org 0x0400 --nopreamble

$(OS_BUILD)/%.prg: $(OS_BUILD)/%.asm
	$(MR4ASM) -I $(LIB_DIR) --sparsebin "$<" -o "$@" -l "$(@:.prg=.lst)"

os-build: $(OS_MAIN_BIN) $(OS_MAIN_THIN_BIN) $(BOOTOS_BIN) $(BOOTOS_ETH_BIN) $(BOOTOS_THIN_BIN) $(OS_APP_PRGS) $(BUILD_DIR)/worker_stub.bin

$(SD_SRC_DIR): $(OS_MAIN_BIN) $(OS_APP_PRGS) $(SD_DATA_FILES) $(wildcard $(LIB_DIR)/*.a4) $(LIB_DIR)/M4R_LIB.asm $(LIB_DIR)/M4R_SYS.asm
	rm -rf $(SD_SRC_DIR)
	mkdir -p $(SD_SRC_DIR)/BIN $(SD_SRC_DIR)/LIB
	cp -R $(SD_DATA_DIR)/. $(SD_SRC_DIR)/
	cp $(OS_MAIN_BIN) $(SD_SRC_DIR)/MR.OS
	cp $(LIB_DIR)/*.a4 $(SD_SRC_DIR)/LIB/
	cp $(LIB_DIR)/M4R_LIB.asm $(SD_SRC_DIR)/LIB/M4R_LIB.asm
	cp $(LIB_DIR)/M4R_SYS.asm $(SD_SRC_DIR)/LIB/M4R_SYS.asm
	cp $(LS_PRG) $(SD_SRC_DIR)/BIN/LS.PRG
	cp $(PS_PRG) $(SD_SRC_DIR)/BIN/PS.PRG
	cp $(CAT_PRG) $(SD_SRC_DIR)/BIN/CAT.PRG
	cp $(XI_PRG) $(SD_SRC_DIR)/BIN/XI.PRG
	cp $(FIBERS_PRG) $(SD_SRC_DIR)/BIN/FIBERS.PRG
	cp $(MUL_PRG) $(SD_SRC_DIR)/BIN/MUL.PRG
	cp $(ASM_PRG) $(SD_SRC_DIR)/BIN/ASM.PRG
	cp $(ACT4C_PRG) $(SD_SRC_DIR)/BIN/ACT4C.PRG
	cp $(ACT4C_SH_PRG) $(SD_SRC_DIR)/BIN/ACT4CSH.PRG
	cp $(UI_DEMO_PRG) $(SD_SRC_DIR)/BIN/UI_DEMO.PRG
	cp $(UI_MON_PRG) $(SD_SRC_DIR)/BIN/UI_MON.PRG
	cp $(UI_MAND_PRG) $(SD_SRC_DIR)/BIN/UI_MAND.PRG
	cp $(WC_PRG) $(SD_SRC_DIR)/BIN/WC.PRG
	cp $(GREP_PRG) $(SD_SRC_DIR)/BIN/GREP.PRG
	cp $(TAIL_PRG) $(SD_SRC_DIR)/BIN/TAIL.PRG
	cp $(MORE_PRG) $(SD_SRC_DIR)/BIN/MORE.PRG
	cp $(DIFF_PRG) $(SD_SRC_DIR)/BIN/DIFF.PRG
	cp $(FIND_PRG) $(SD_SRC_DIR)/BIN/FIND.PRG
	cp $(REBOOT_PRG) $(SD_SRC_DIR)/BIN/REBOOT.PRG
	cp $(MBUILD_PRG) $(SD_SRC_DIR)/BIN/MBUILD.PRG
	cp $(ROFF_PRG) $(SD_SRC_DIR)/BIN/ROFF.PRG
	cp $(MAN_PRG) $(SD_SRC_DIR)/BIN/MAN.PRG
	cp $(G2048_PRG) $(SD_SRC_DIR)/BIN/G2048.PRG
	cp $(CHECKERS_PRG) $(SD_SRC_DIR)/BIN/CHECKERS.PRG
	cp $(ROGUE_PRG) $(SD_SRC_DIR)/BIN/ROGUE.PRG
	cp $(FETCH_PRG) $(SD_SRC_DIR)/BIN/FETCH.PRG

sd-img: $(SD_SRC_DIR)
	python3 $(MKSDIMG) $(SD_SRC_DIR) -o $(SD_IMG) --size-mb $(SD_SIZE_MB) --spc $(SD_SPC)

thin-root: os-build $(SD_SRC_DIR)
	rm -rf $(THIN_ROOT_DIR)
	cp -R $(SD_SRC_DIR) $(THIN_ROOT_DIR)
	cp $(OS_MAIN_THIN_BIN) $(THIN_ROOT_DIR)/MR.OS
	@echo "==> ThinServer root staged at $(THIN_ROOT_DIR) (MR.OS = os_main_thin.bin)"

sim-os: os-build sd-img
	python3 $(SIM) $(OS_MAIN_BIN) --sym $(OS_MAIN_LST) --sd-image $(SD_IMG) --worker $(BUILD_DIR)/worker_stub.bin --workers 3 --startaddr 0x0100

sim-bootos: os-build sd-img
	python3 $(SIM) $(BOOTOS_BIN) --sym $(BOOTOS_LST) --sd-image $(SD_IMG) --worker $(BUILD_DIR)/worker_stub.bin --workers 3 --startaddr 0x0100

sim-eth-thinsrv: os-build thin-root
	@echo "==> Booting 8-core BootOS-Thin over virtual RGMII Ethernet -> UDP $(ETH_THINSRV_UDP)"
	@echo "    (Ensure thinsrv is running with default_root_dir = \"$(CURDIR)/$(THIN_ROOT_DIR)\" and 127.0.0.1 allowed)"
	$(PYTHON) $(SIM) $(BOOTOS_THIN_BIN) --sym $(BOOTOS_THIN_LST) --enable-eth --eth-thinsrv-udp $(ETH_THINSRV_UDP) --worker $(BUILD_DIR)/worker_stub.bin --workers 7 --startaddr 0x0100

sim-eth-mock: os-build thin-root
	@echo "==> Booting 8-core BootOS-Thin over virtual RGMII Ethernet -> built-in MockThinServer ($(THIN_ROOT_DIR))"
	$(PYTHON) $(SIM) $(BOOTOS_THIN_BIN) --sym $(BOOTOS_THIN_LST) --enable-eth --eth-thinsrv-dir $(THIN_ROOT_DIR) --worker $(BUILD_DIR)/worker_stub.bin --workers 7 --startaddr 0x0100

os-test: test-os

test-act4c:
	$(PYTHON) $(TOOLS_DIR)/test_act4c.py

test-os: os-build sd-img test-act4c
	$(PYTHON) $(TOOLS_DIR)/test_os.py --sd-image $(SD_IMG)

test-thinsrv: os-build sd-img
	$(PYTHON) $(TOOLS_DIR)/test_thinsrv.py --sd-image $(SD_IMG)

test-eth: os-build sd-img
	$(PYTHON) $(TOOLS_DIR)/test_eth_thinsrv.py --sd-image $(SD_IMG)

test-lfn: os-build sd-img
	$(PYTHON) $(TOOLS_DIR)/test_lfn.py

test-bootos: os-build sd-img
	$(PYTHON) $(TOOLS_DIR)/test_bootos.py --sd-image $(SD_IMG)

test-shell2: os-build sd-img
	$(PYTHON) $(TOOLS_DIR)/test_shell2.py --sd-image $(SD_IMG)

test-softtools: os-build sd-img
	$(PYTHON) $(TOOLS_DIR)/test_softtools.py --sd-image $(SD_IMG)

test-stdlib: os-build sd-img
	$(PYTHON) $(TOOLS_DIR)/test_stdlib.py

test-act4-v3: os-build sd-img
	$(PYTHON) $(TOOLS_DIR)/test_act4_v3.py

clean-os:
	rm -rf $(OS_BUILD) $(SD_SRC_DIR) $(THIN_ROOT_DIR)
	
	
run-thinsrv:
	$(THINSRV) --config $(THIN_CONFIG)
