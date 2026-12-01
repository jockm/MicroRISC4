# MicroRISC4 Phase 3 Roadmap: 130 nm Real Silicon, Multi-GHz Exploration, CSP Mesh Scaling & MR4OS Polish

> **Status:** Active (supersedes Phase 2 [Roadmap_Phase2.md](Roadmap_Phase2.md), which is 100% complete across all 13 items in Tracks A–D).
> **Related Documents:** [Roadmap.md](Roadmap.md) (Phase 1) · [Roadmap_Phase2.md](Roadmap_Phase2.md) (Phase 2 Archive) · [RoadmapOS.md](RoadmapOS.md) (MR4OS) · [Road_to_OpenROAD.md](Road_to_OpenROAD.md) (ASIC Flow Guide) · [GettingStarted.md](../GettingStarted.md)

---

## 1. Phase 2 Verified Baseline (Starting Point)

All Phase 3 work builds on these hardware-verified ULX3S-85F FPGA and OpenROAD RTL-to-GDSII baselines while keeping `make apps`, `make test-rohd` (45/45), and `make os-test` (18/18) green:

### ULX3S-85F (Lattice ECP5-85F) Verified Baselines
| Configuration | `LUT4` | `TRELLIS_FF` | `DPR16X4` | `DP16KD` | `IOLOGIC` | **`nextpnr` $F_{\max}$** | Verification |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :--- |
| **1-Core 2K BRAM (4-stage)** | `1,464` | `546` | `4` | `2` | `0` | **`132.49 MHz`** | Timing ceiling |
| **1-Core + I/D Cache + SDRAM** | `2,268` | `1,198` | `20` | `4` | `17` | **`114.89 MHz`** | Live HW @ `96 MHz` (`0` err) |
| **4-Core MR4OS + SDRAM + SPI + 4× Math** | `14,617` | `5,318` | `82` | `77` | `17` | **`104.74 MHz`** | Live HW @ `72 MHz` (FAT32 `/BIN`, `/WORK`) |
| **16-Core (`16×2K` BRAM) + Lean Ring** | `21,230` | `10,210` | `128` | `32` | `0` | **`93.12 MHz`** | Verilator 64-round PASS (`0` err) |
| **32-Core (`32×2K` BRAM) + Lean Ring** | `41,668` | `20,561` | `256` | `64` | `0` | **`85.06 MHz`** | Live HW @ `60 MHz` (`42,816+` rounds, `0` err) |

### OpenROAD ASIC (RTL-to-GDSII) Verified Baselines
| Process Node | Configuration | Achieved $F_{\max}$ | Stdcell / Die Area | Power | Notes |
| :--- | :--- | :---: | :---: | :---: | :--- |
| **SkyWater 130 nm (`sky130hd`)** | `CpuCore` + Boot ROM + UART *(SRAM mocked)* | **`305.2 MHz`** | `0.0390 mm²` (`5,100` cells) | `18.8 mW` @ 303 MHz | `0` viols/errors; Tiny Tapeout-scale |
| **IHP 130 nm (`ihp-sg13g2`)** | `CpuCore` + Boot ROM + UART *(SRAM mocked)* | **`360.9 MHz`** | `0.0804 mm²` (`5,137` cells) | `22.0 mW` @ 333 MHz | `0` viols/errors; `+229 ps` slack |
| **Nangate45 (45 nm)** | `mr4_asic_top` (1024w flop RAM + Boot ROM + UART) | **`309.0 MHz`** | `0.139 mm²` / `0.349 mm²` | `18.0 mW` @ 100 MHz | `6_final.gds` (64 MB), LEC PASS |
| **Nangate45 (45 nm)** | Hierarchical 4-Tile `mr4_quad_top` (`4× mr4_tile`) | **`180.8 MHz`** tile / **`262.8 MHz`** ring | `3.09 mm²` die (`2` top FFs) | `19.5 mW`/tile | `6_final.gds` (83 MB), flat $F_{\max}$ |
| **Nangate45 (45 nm)** | `CpuCore` + Boot ROM + UART *(SRAM mocked)* | **`1.048 GHz`** | `0.00742 mm²` (`4,179` cells) | `8.82 mW` @ 1.0 GHz | `0` viols/errors (`+46 ps` slack) |
| **ASAP7 (7 nm `RVt`)** | `mr4_asic_top` (1024w flop RAM + Boot ROM + UART) | **`1.001 GHz`** | `0.00784 mm²` / `0.0235 mm²` | `15.7 mW` @ 500 MHz | `0` viols/errors (`6.0 µW` leakage) |
| **ASAP7 (7 nm `RVt`)** | `CpuCore` + Boot ROM + UART *(SRAM mocked)* | **`3.009 GHz`** | `0.000595 mm²` (`4,823` cells) | `7.34 mW` @ 3.0 GHz | `0` viols/errors (`+0.68 ps` slack) |

---

## 2. Phase 3 Execution Order & Detailed Checklist

> **Discipline:** Follow the exact execution order **E.1 → E.2.1 → CL5 → E.2.2–E.2.3 → G → F → H**. Record verified ROHD/Verilator tests, FPGA resource/`nextpnr` $F_{\max}$, and ORFS area/power/slack/error metrics on every item, and confirm before starting each new item. All existing `ulx3s-*` targets are preserved intact for ULX3S users while **Colorlight 5A-75 rev 8.0 (`cl5-*`)** becomes the primary live FPGA development board.

### Track E.1: Tiny Tapeout MicroRISC4 (`Mr4TinyTop` — Real Packaged 130 nm Silicon)
*Goal: Produce a shuttle-ready, affordable (`~$500–$700`) 2×2 Tiny Tapeout MicroRISC4 ASIC on `sky130hd` / `ihp-sg13g2` that boots real programs via off-chip QSPI PSRAM/Flash and UART.*

- [x] **E.1.1 Compact QSPI PSRAM / Flash Memory Controller (`hdl/mr4/lib/qspi_mem_controller.dart`)**
  - Implemented ASIC-clean `QspiMemController` targeting the standard Tiny Tapeout QSPI PMOD pinout (`uio[0]=CS0 Flash`, `uio[1,2,4,5]=SD[0..3]`, `uio[3]=SCK`, `uio[6]=CS1 APS6404L PSRAM`, `uio[7]=CS2`), supporting 1-4-4 `0xEB` Fast Read Quad I/O (6 dummy cycles) and `0x38` Quad Input Write (0 dummy cycles) right out of reset, Mode-0 half-rate `SCK`, 1-cycle `tCPH` CS-high deselect guard, and a coherent 1-line (4-word / 64-bit) Instruction Prefetch Cache (1-cycle sequential IF hits, 4-word burst misses, immediate DC-write tag invalidation) bridging directly onto `CpuCore`'s native `ic_*`/`dc_*` external bus.
  - Verified **`691` generic cells** (`204` FFs + `487` gates, `0` FPGA primitives, `0` memories) in Yosys `check -assert; synth` and **47/47 `make test-rohd` PASS** (including `qspi_mem_controller_test.dart`: behavioral APS6404L PSRAM + W25Q Flash slave, direct Quad Write/Read, 4-word I-cache 1-cycle hits, coherent write invalidation, Flash CS0 routing, and end-to-end `CpuCore` executing real code and read/write data directly out of external QSPI PSRAM).
- [x] **E.1.2 `Mr4TinyTop` Wrapper (`tt_um_mr4`) & Compact Bootloader (`mr4src/asm/tiny_boot.asm`)**
  - Added compact `localRamWords` (`sramDepth`) support to `CpuConfig` / `CpuCore` / `DualPortRamWithBootRom` so `tt_um_mr4` allocates only a **16-word (256-FF)** local scratchpad (`0x0000..0x000F`: `SAVEALL`/`LOADALL`, `RSP`, `ASP`, boot temps) plus a **256-word** synthesizable `AsicBootRom` (`0x0100..0x01FF`), while routing all addresses `0x0200..0xFFFF` (127.5 KB) to external QSPI PSRAM/Flash with **zero mocked memories**.
  - Implemented `hdl/mr4/lib/mr4_tiny_top.dart` (`Mr4TinyTop`, `definitionName => 'tt_um_mr4'`) exposing the exact Tiny Tapeout pin interface (`ui_in[7:0]`, `uo_out[7:0]`, `uio_in[7:0]`, `uio_out[7:0]`, `uio_oe[7:0]`, `ena`, `clk`, `rst_n`), wiring standard QSPI PMOD on `uio[7:0]`, UART RX/TX on `ui_in[0]`/`uo_out[0]`, Flash XIP select on `ui_in[1]`, and live QSPI/UART/PC heartbeat LEDs on `uo_out[7:1]`.
  - Wrote `mr4src/asm/tiny_boot.asm` (`186` non-zero words in `0x0100..0x01F2`): initializes `RSP`/`ASP` in QSPI PSRAM, auto-boots from QSPI Flash/PSRAM when `[0x0400] == 0x4D34` (`"M4"`), prints `"MR4 TT\r\n"`, and implements a compact binary UART monitor/loader (`?` ping, `L` load words into QSPI PSRAM, `P` peek word, `G` execute).
  - Added `hdl/mr4/bin/generate_tiny.dart`, `asic/mr4_tiny/{config.mk,constraint.sdc}` (2×2 Tiny Tapeout tile constraints for `sky130hd` `330×220 µm` and `ihp-sg13g2`), and `Makefile` targets (`generate-tiny`, `tiny-check`, `tiny-flow`).
  - Verified **`5,792` generic cells** (`1,190` FFs + `4,602` gates, `0` memories, `0` FPGA primitives) in `make tiny-check` (Yosys `check -assert; synth -top tt_um_mr4`), Verilator `--lint-only` PASS, and **50/50 `make test-rohd` PASS** (including `mr4_tiny_top_test.dart`: end-to-end cold-boot banner, UART ping/load/peek/execute out of external QSPI PSRAM, and QSPI Flash CS0 XIP auto-boot).
- [x] **E.1.3 Tiny Tapeout Tile Fit, ORFS Closure & Gate-Level Verification**
  - Shrank `tt_um_mr4` by **`-29.6%`** (`5,792 → 4,077` Yosys generic cells, `1,190 → 928` FFs, `0` memories, `0` FPGA primitives) via 8-word Port-B-only local scratchpad (`AsicSinglePortFlopRam`), single-port Port-A-only `AsicBootRom` (inline banner in `tiny_boot.asm`), 4-entry `iqRam` (`iqAddrWidth=2`), and 2-word coherent QSPI I-cache.
  - **SkyWater 130 nm (`sky130hd`, exact 2×2 Tiny Tapeout tile `331.66 × 225.76 µm` = `0.0749 mm²`, zero mocked memories):** closed end-to-end RTL-to-GDSII at **`129.42 MHz`** (`+12.27 ns` setup slack @ `50 MHz`, `+278 ps` hold slack), **`6,210` stdcells** (`49,644 µm²`, `71.2%` util), **`3.63 mW`** @ `50 MHz`, `0` violations/errors.
  - **IHP 130 nm (`ihp-sg13g2`, exact 3×2 Tiny Tapeout tile `629.28 × 313.74 µm` = `0.1974 mm²`, zero mocked memories):** closed end-to-end RTL-to-GDSII at **`145.97 MHz`** (`+13.15 ns` setup slack @ `50 MHz`, `+133 ps` hold slack), **`7,254` stdcells** (`112,244 µm²`, `71.0%` util), **`4.44 mW`** @ `50 MHz`, `0` violations/errors, `6_final_lec` PASS.
  - **Post-Route Gate-Level Simulation (`make tiny-gls` via `asic/mr4_tiny/tb_tt_um_mr4.sv` + `tools/lib2vlog.py`):** **PASS 5/5 on BOTH routed `sky130hd` (`6,210` cells) and `ihp-sg13g2` (`7,254` cells) `6_final.v` netlists** — cycle-for-cycle identical to RTL (`591,208` cycles, `345` QSPI tx @ `50 MHz / 115.7 kbaud`): cold-boot `"MR4 TT\r\n"`, ping `'?'→'!'`, 49-word UART upload into APS6404L QSPI PSRAM, peek `[0x0400]==0x05f8`, and direct execution out of QSPI PSRAM (`"GOK!"`, `[0x0500]=0xCAFE`, `[0x0501]=0xCAFF`).

---

### Track E.2: Full 130 nm Multi-Core Shuttle Chip with Real Hard SRAM Macros
*Goal: Replace the standalone flop RAM with genuine, silicon-proven 130 nm SRAM macros (`sky130` OpenRAM and `ihp-sg13g2` foundry 1P SRAM) and verify full post-route gate-level timing closure.*

- [x] **E.2.1 Single-Port (`1P`) SRAM Adapter & Interleaved Wrapper (`memory_factory.dart`)**
  - Added `MemoryTarget.asicSram1p`, `CpuConfig.sramInterleaved`, `DualPortMemory.portAStall`, and `AsicSinglePortSramAdapter` in `hdl/mr4/lib/memory_factory.dart` wrapping foundry 1-port (`1P`) SRAM macros (`AsicSramSpMacro`, ready for IHP `RM_IHPSG13_1P_1024x16_c2_bm_bist` / `4096x16`) into MicroRISC4's dual-port CPU interface with zero ISA changes:
    - **Single-bank 1P (`sramInterleaved: false`):** Port B priority arbitration asserting `port_a_stall = port_a_en & port_b_en`, holding `portAAddr`/`portAEn` cleanly in `CpuCore` for 1-cycle retry; gated `ramBEn` eliminates spurious stalls during MMIO/external accesses.
    - **2-bank even/odd interleaved (`sramInterleaved: true`):** splits memory across even/odd banks (`addr[0]`) for zero-stall parallel opposite-bank Port A + Port B access; collision-safe 2nd-stage pipeline registers (`aGrantQ1`/`bReadQ1`) support both `readLatency = 1` and `readLatency = 2`.
    - Integrated cleanly with `DualPortRamWithBootRom` (zero Port A stalls while executing from `AsicBootRom`) and `generate_asic.dart` (`--mem-target sram1p [--sram-interleaved]`).
  - Verified **54/54 `make test-rohd` PASS** (including 4 new tests in `hdl/mr4/test/sram_1p_adapter_test.dart`: single-bank latency 1/2 collision & hazard safety, 2-bank opposite-bank zero-stall & same-bank stall, full `CpuCore` memory-intensive loop across all 4 `(latency × interleaved)` modes proving strict stall reduction, and `AsicTop` + `DualPortRamWithBootRom` cold-boot) plus Yosys `check -assert` PASS on both 1-bank and 2-bank `sram1p` `mr4_asic_top.sv` (`0` FPGA primitives, `0` `$readmemh`).

---

### Track CL5: Colorlight 5A-75 rev 8.0 Primary FPGA Board Bring-Up (`cl5-*`)
*Goal: Bring up the Lattice ECP5-25F Colorlight 5A-75 rev 8.0 as the primary live FPGA development platform using `cl5-*` Makefile targets (preserving all existing `ulx3s-*` targets untouched). J19 USB-UART wiring: `DATA_LED-` = TX (`T6`), `KEY+` = RX (`R7`).*

- [x] **CL5.1 Minimal Programming & Blinky Sanity Test (`cl5-blinky`)**
  - Added Colorlight 5A-75B rev 8.0 (`LFE5U-25F-6BG256C`) constraints (`hdl/mr4/boards/cl5/{cl5_v8.lpf,cl5_blinky.lpf}`), minimal 25 MHz blinky (`cl5_blinky.sv`, `T6` = `DATA_LED-` @ `~1.49 Hz`), and `Makefile` targets (`cl5-detect`, `cl5-blinky`, `cl5-blinky-prog`, `CL5_CABLE=ft2232` for ESP-Prog).
  - Verified build (`2 LUT4`, `24 TRELLIS_FF`, `0 DPR16X4`, `0 DP16KD`, `0 IOLOGIC`, **`295.42 MHz`** `nextpnr-ecp5`) AND **live hardware pass** on Colorlight 5A-75B rev 8.0 (`idcode 0x41111043`, `LFE5U-25`, green LED blinking cleanly).
- [x] **CL5.2 Standalone J19 UART Hardware Verification (`cl5-uart-test`)**
  - Built `hdl/mr4/boards/cl5/cl5_uart_test.sv` (parameterized `BAUD`, periodic banner + live `R7` level/edge diagnostic + full-duplex RX→TX echo with `CR→CRLF`), bumped `T6` to `DRIVE=12` in `cl5_v8.lpf`, and added `make cl5-uart-test`, `make cl5-uart-prog`, and `make cl5-term`.
  - Verified in Icarus Verilog simulation (PASS) and ECP5-25F P&R (`223 LUT4`, `129 TRELLIS_FF`, `0 DPR16X4`, `0 DP16KD`, `0 IOLOGIC`, **`166.25 MHz`**) AND **live hardware pass** on Colorlight 5A-75B rev 8.0 over ESP-Prog J19 USB-UART (`DATA_LED-` TX = `T6`, `KEY+` RX = `R7`, both TX banner and RX echo confirmed working).
- [x] **CL5.3 Full Colorlight 5A-75 rev 8.0 MicroRISC4 Board Top & `cl5-*` Targets**
  - Implemented `Cl5Top` (`hdl/mr4/lib/cl5_top.dart`), `hdl/mr4/bin/generate_cl5.dart`, `hdl/mr4/test/cl5_top_test.dart`, and full `cl5-*` Makefile targets (`generate-cl5`, `cl5-bit`, `cl5-timing`, `cl5-prog`, `cl5-flash`, `cl5-term`), while preserving all `ulx3s-*` targets completely intact.
  - Verified **57/57 `make test-rohd` PASS** (including `Cl5Top` POR boot + interactive `monitor.asm` UART RX/TX and multi-core `nocCores=2` synthesis), ECP5-25F (`LFE5U-25F-6BG256C` speed 6, `48 MHz`, `115,200` baud, `32K` words = `64 KB` BRAM) build (**`1,421 LUT4`**, **`586 TRELLIS_FF`**, **`4 DPR16X4`**, **`32/56 DP16KD`**, **`0 IOLOGIC`**, **`1 EHXPLLL`**, **`121.37 MHz` `nextpnr-ecp5` $F_{\max}$**), AND **live hardware verification** of all `monitor.asm` commands on Colorlight 5A-75B rev 8.0!

---

### Track E.2 (Continued): Real 130 nm Hard SRAM Macros & Shuttle Cluster
- [x] **E.2.2 Real 130 nm Hard SRAM Macro Integration (`sky130hd` OpenRAM & `ihp-sg13g2` Foundry SRAM)**
  - Added `SramPdk` foundry macro bindings (`generic`, `ihpSg13g2`, `sky130Openram`) across `memory_factory.dart`, `cpu_config.dart`, `cpu_core.dart`, `asic_top.dart`, `mr4_tile.dart`, `generate_asic.dart`, and `generate_asic_tile.dart`, plus full ORFS configs, PDN scripts, blackbox stubs, 4-state behavioral SRAM models, and `Makefile` targets (`generate-asic-sram`, `asic-sram-check`, `asic-sram-sim`, `sky130-sram-fetch`, `asic-sram-flow`, `asic-sram-gls`) and `--exclude-regex` in `tools/lib2vlog.py`.
  - Verified **59/59 `make test-rohd` PASS**, Yosys `-DSYNTHESIS` structural preflight PASS, and 4-state Icarus Verilog simulation PASS on both PDKs (dirty `0xDEAD` SRAM + strict X-on-idle OpenRAM checks).
  - **IHP 130 nm (`ihp-sg13g2`, `2× RM_IHPSG13_1P_1024x16_c2_bm_bist` 2-bank interleaved = `4 KB` real foundry hard SRAM, zero mocked memories):** closed end-to-end RTL-to-GDSII at **`167.88 MHz`** (`period_min = 5.96 ns`, `+4.04 ns` setup slack @ `100 MHz`, `tns = 0.00`, `wns = 0.00`), **`255,068 µm²`** (`0.255 mm²`, `35%` util on `900×900 µm` die), **`7.16 mW`** @ `100 MHz` (`1.20 V`), `0.048 mV` avg IR drop, **`0` violations**, `4_rsz_lec` & `6_final_lec` PASS, **Post-Route GLS (`6_final.v` + 43 Liberty stdcells + 2× IHP 1P SRAM models) PASS** (`"MR4 ASIC v0.1 OK"` + `"MR4!"` echo).
  - **SkyWater 130 nm (`sky130hd`, `1× sky130_sram_2kbyte_1rw1r_32x512_8` OpenRAM `1RW+1R` true dual-port = `2 KB` hard SRAM, zero mocked memories):** closed end-to-end RTL-to-GDSII at **`173.14 MHz`** (`period_min = 5.78 ns`, `+4.45 ns` setup slack @ `66.7 MHz`, `+0.28 ns` hold slack, `tns = 0.00`, `wns = 0.00`), **`338,461 µm²`** (`0.338 mm²`, `41%` util on `1000×900 µm` die = `284.5k µm²` macro + `53.9k µm²` stdcells/taps), **`8.80 mW`** @ `66.7 MHz` (`1.80 V`), `0.119 mV` avg IR drop, **`0` violations**, `4_rsz_lec` & `6_final_lec` PASS, **Post-Route GLS (`6_final.v` + 111 Liberty stdcells + strict X-on-idle OpenRAM model) PASS** (`"MR4 ASIC v0.1 OK"` + `"MR4!"` echo).
- [x] **E.2.3 4-Tile 130 nm Shuttle Cluster Assembly & Post-Route Gate-Level Timing Simulation (GLS)**
  - Created 2-level hierarchical ORFS configs & foundry-matched PDN scripts (`asic/mr4_tile_sram/{config.mk,constraint.sdc,pdn_ihp_sg13g2.tcl}`, `asic/mr4_quad_sram/{config.mk,constraint.sdc,pdn_ihp_sg13g2.tcl,tb_mr4_quad_sram.sv}`), multi-netlist `--netlist` support in `tools/lib2vlog.py`, and full `Makefile` targets (`generate-asic-tile-sram`, `asic-tile-sram-check`, `asic-quad-sram-sim`, `asic-tile-sram-flow`, `asic-quad-sram-flow`, `asic-quad-sram-gls`).
  - **Hardened 130 nm Tile Macro (`ihp-sg13g2` `mr4_tile_sram`, `CpuCore` + `2× RM_IHPSG13_1P_1024x16_c2_bm_bist` = `4 KB` interleaved SRAM + `AsicBootRom` + `NocRouterNi` + `RegisteredNocHop` + `Uart`, `800×800 µm` tile, `TopMetal1` exposed pins, `TopMetal2` clear):** closed at **`160.01 MHz`** (`period_min = 6.25 ns`, `+3.75 ns` setup slack @ `100 MHz`, `tns/wns = 0.00`), **`300,733 µm²`** (`54%` util), **`11.1 mW`** @ `100 MHz` (`1.20 V`), `0.101 mV` avg IR drop, **`0` violations**, `4_rsz_lec` & `6_final_lec` PASS.
  - **Hierarchical 4-Tile 130 nm Shuttle Chip (`ihp-sg13g2` `mr4_quad_top_sram`, `4× mr4_tile` = 4 cores + `8× RM_IHPSG13_1P_1024x16_c2_bm_bist` = `16 KB` real foundry SRAM, `1850×1850 µm` = `3.42 mm²` die, `TopMetal2→TopMetal1` PDN, assembled in `9 s`):** closed with **100% flat $F_{\max}$** — inter-tile ring **`206.53 MHz`** (`period_min = 4.84 ns`, `+5.16 ns` setup slack @ `100 MHz`, `tns/wns = 0.00`) vs. **`160.01 MHz`** internal tile ceiling, **`2.56 mm²`** (`82%` util), **`44.8 mW`** total chip power (`4×11.1 mW` tiles + `0.37 mW` top), `0.004 mV` avg top IR drop, **`0` violations**, `4_rsz_lec` & `6_final_lec` PASS.
  - **Hierarchical Post-Route Gate-Level Simulation (`make asic-quad-sram-gls`, routed `mr4_quad_top_sram/base/6_final.v` + routed `mr4_tile_sram/base/6_final.v` + `47` Liberty stdcells + `8×` IHP 1P SRAM models with dirty `0xDEAD` startup, `286,888` cycles @ `100 MHz`):** **PASS 3/3** — Tile 0 cold-boot `"MR4 TILE0 OK"`, 4-tile Hardware Trap 14 Lean Ring round-trip across Tiles 1..3 `"RING PASS"`, and Tile 0 interactive UART echo `"QUAD"`.

---

### Track G: Microarchitecture & Speed Exploration
*Goal: Push the architectural frequency/IPC frontier across 130 nm, 45 nm, and 7 nm while preserving MicroRISC4's minimalist 4-register ethos.*

- [x] **G.1 FakeRAM Macro Closure on 45 nm (`nangate45`) & 7 nm (`asap7`) with 2-Cycle Pipelined SRAM**
  - Added `SramPdk.fakeram45` (`fakeram45_1024x32`) and `SramPdk.fakeram7` (`fakeram7_2048x39`) 2-cycle pipelined (`memReadLatency = 2`) SRAM macro wrappers in `memory_factory.dart`, ORFS configs (`asic/mr4_fakeram/`, `asic/mr4_tile_asap7/`, `asic/mr4_quad_asap7/`), 4-state behavioral FakeRAM models, ROHD tests (`7/7 sram_1p_adapter_test.dart` PASS), Yosys `-DSYNTHESIS` preflight PASS, and 4-state Icarus Verilog simulation PASS across single-core 45 nm, single-core 7 nm, and 4-tile 7 nm (`"MR4 TILE0 OK"` + `"RING PASS"` + `"QUAD"`).
  - **Nangate 45 nm (`nangate45`, `2× fakeram45_1024x32` interleaved = `4 KB`, `memReadLatency = 2`):** closed RTL-to-GDSII at **`1.178 GHz`** (`period_min = 0.85 ns`, `+0.15 ns` setup slack @ `1.0 GHz`, `tns/wns = 0.00`), **`42,289 µm²`** (`0.0423 mm²`, `45%` util — `3.3×` smaller than 1024w flop-RAM for `2×` the memory!), **`26.6 mW`** @ `1.0 GHz` (`1.10 V`), `1.43 mV` avg IR drop, **`0` violations**, `6_final_lec` PASS.
  - **ASAP7 7 nm (`asap7`, `1× fakeram7_2048x39` = `4 KB`, `memReadLatency = 2`):** closed RTL-to-GDSII at **`2.900 GHz`** (`period_min = 344.88 ps`, `+5.12 ps` setup slack @ `2.86 GHz`, `tns/wns = 0.00`), **`4,196 µm²`** (`0.00420 mm²`, `29%` util), **`17.0 mW`** @ `2.86 GHz` (`0.77 V`), `0.163 mV` avg IR drop, **`0` violations**, `6_final_lec` PASS.
  - **ASAP7 7 nm Hardened Tile (`mr4_tile_asap7`, `1× fakeram7_2048x39` = `4 KB` + Lean Ring + UART, `90×215 µm`):** closed at **`2.539 GHz`** (`period_min = 393.85 ps`, `+6.15 ps` setup slack @ `2.50 GHz`, `tns/wns = 0.00`), **`4,558 µm²`** (`0.00456 mm²`, `27%` util), **`18.2 mW`** / tile, `0.165 mV` avg IR drop, **`0` violations**, `6_final_lec` PASS.
  - **ASAP7 7 nm 4-Tile Hierarchical Cluster (`mr4_quad_top_asap7`, `4× mr4_tile` = 4 cores + `16 KB` FakeRAM7, `260×520 µm` = `0.135 mm²` die, `M8→M7→M6` PDN):** closed with **`0` violations**, `4_rsz_lec` & `6_final_lec` PASS, **`77,756 µm²`** (`63%` util), **`74.0 mW`** total (`4×18.2 mW` + `1.17 mW` top), `0.061 mV` avg top IR drop, and **`1.374 GHz`** inter-tile ring (`727.70 ps`, `-327.7 ps` vs `400 ps` due to 7 nm wire RC across tall `215 µm` tiles without edge pin constraints — demonstrates authentic FinFET interconnect scaling).
- [x] **G.2 5-Stage Pipeline Split (EX/ALU vs. Branch/PC-Select) & Compact Branch Predictor**
  - Implemented optional, backwards-compatible **`CpuConfig.enable5Stage`** (`IF → ID/RF → EX → BR/MEM → WB`) and **`CpuConfig.btbEntries`** (`0 | 16 | 32` compact IF-BTB with 2-bit saturating counters) in `hdl/mr4/lib/cpu_core.dart` & `cpu_config.dart`, wired across all top wrappers (`AsicTop`, `Cl5Top`, `Ulx3sTop`, `Mr4Tile`), CLI generators (`--enable-5stage`, `--btb-entries`), `Makefile`, and `tools/mr4sim.py --profile`, plus 5 dedicated verification & CPI benchmark tests in `hdl/mr4/test/pipeline5_btb_test.dart` (**65/65 `make test-rohd` PASS**; 4-state `-DSYNTHESIS` Icarus Verilog + Yosys preflight PASS across `ihp-sg13g2`, `nangate45`, and `asap7`).
  - **CPI & IPC Benchmarks (ROHD RTL + `mr4sim.py --profile`):**
    - Nested 4×12 loop (exact ROHD RTL cycles, `memReadLatency = 2`): 4-stage baseline **`431 cyc` (CPI `1.858`)** → 5-stage no-BTB `479 cyc` (`2.065`) → **5-stage + BTB-16 `282 cyc` (CPI `1.216`, `-34.6%` cycles; `274 cyc` / CPI `1.181` at lat=1)**.
    - Real firmware (`200k` dynamic slots in `mr4sim.py --profile`): `a3_verify.bin` CPI **`1.385` → `1.168`** (lat=2, **`98.9%` BTB-16 acc**) / **`1.088`** (lat=1); compiled ACT4 `monitor.a4` CPI **`1.389` → `1.069`** (lat=2, **`95.6%` BTB-16 acc**, **`+30.0%` IPC**) / **`1.045`** (lat=1).
  - **ECP5-25F Colorlight (`LFE5U-25F-6BG256C` speed 6, `make cl5-bit`):**
    - 5-stage no-BTB: `1,318 LUT4` (`-103`), `682 TRELLIS_FF`, `4 DPR16X4`, `32/56 DP16KD`, `0 IOLOGIC`, **`116.56 MHz`** (raw BRAM clk-to-q).
    - **5-stage + BTB-16 (`96 MHz`):** **`1,462 LUT4`** (`+41` vs 4-stage `1,421`), **`864 TRELLIS_FF`**, **`16 DPR16X4`**, **`32/56 DP16KD`**, **`0 IOLOGIC`**, **`122.58 MHz` `nextpnr-ecp5` $F_{\max}$** (PASS @ `96.01 MHz`, higher $F_{\max}$ than 4-stage `121.37 MHz` AND `+30%` IPC!).
  - **ORFS RTL-to-GDSII 3-Node Silicon Benchmark (`5-stage + BTB-16`, `0` violations & `6_final_lec` PASS on all three):**
    - **IHP 130 nm Hard SRAM (`ihp-sg13g2`, `2× RM_IHPSG13_1P_1024x16_c2_bm_bist` = `4 KB`):** **`173.88 MHz`** at `lat=1` (`5.75 ns`, `+0.25 ns` @ `166.7 MHz`, `328k µm²`, `23.2 mW`, `0` violations) and **`199.71 MHz`** at `lat=2` (`5.01 ns`, `336k µm²`, `41.3 mW`) — critical path is `u_sram → b_pipe_q[6]` (zero CPU logic; physically capped by IHP's real `~200 MHz` 130 nm foundry SRAM macro read time).
    - **Nangate 45 nm FakeRAM (`nangate45`, `2× fakeram45_1024x32` = `4 KB`, lat=2):** **`1.337 GHz`** clean (`0.75 ns`, `tns/wns = 0.00`, `49,266 µm²`, `47.4 mW`, `0` violations) and **`1.369 GHz`** ceiling (`0.73 ns` pushed @ `0.65 ns`, **`+16.2%` $F_{\max}$** vs 4-stage `1.178 GHz` → **`1.51×` net throughput**, `~1.28 GIPS`; critical path shifts out of EX into IF-BTB `→ port_a_addr[3]`).
    - **ASAP7 7 nm FakeRAM (`asap7`, `1× fakeram7_2048x39` = `4 KB`, lat=2):** **`2.784 GHz`** (`359.20 ps`, `4,822 µm²`, `28.5 mW`, `0.334 mV` avg IR drop, **`0` violations**; critical path is the single-cycle 16-bit EX adder `ex_fwd_add_b_neg_q → m_data_q[12]`, `-4.0%` clock vs 4-stage `2.900 GHz` while `+30%` IPC delivers **`+25%` net throughput**, `~2.60 GIPS`).
- [x] **G.3 Optional Compact Floating-Point / Fixed-Point Accelerator (`CPU_CAPS.b4`)**
  - Implemented optional, **OFF-by-default** (`CpuConfig.enableFpu = false`) IEEE-754-2008 binary16 (`fp16`) hardware coprocessor `Fpu16Accelerator` (`hdl/mr4/lib/fpu16_accelerator.dart`) at MMIO `0x0030`–`0x0034` (`FPU_A`, `FPU_B`, `FPU_CMD_STAT`, `FPU_RES`, `FPU_FLAGS`, gated by `CPU_CAPS.b4 = 0x0010`), using zero DSPs (iterative shift-add `FMUL`, restoring `FDIV`, digit-by-digit `FSQRT`, 2-cycle pipelined `FADD`/`FSUB` & `FTOI`/`FTOU`, shared normalize + Round-to-Nearest-Even engine, full subnormals/Inf/qNaN/sNaN/signed-zero, and all 5 sticky flags `NV/DZ/OF/UF/NX`) across all 14 opcodes (`FADD`, `FSUB`, `FMUL`, `FDIV`, `FSQRT`, `ITOF`, `UTOF`, `FTOI`, `FTOU`, `FCMP`, `FABS`, `FNEG`, `FMIN`, `FMAX`).
  - Wired `--enable-fpu` into `tools/mr4sim.py` (exact bit-for-bit binary16 + sticky flags model), all 4 generator CLIs, `CpuCore`, `Mr4Tile`, and `Makefile` (`ULX3S_ENABLE_FPU`, `CL5_ENABLE_FPU`, `ASIC_ENABLE_FPU`, all default `0`), plus added the ACT4 helper library `lib/fp16.a4` and comprehensive unit + ACT4 co-simulation tests in `hdl/mr4/test/fpu16_accelerator_test.dart`.
  - Verified **67/67 `make test-rohd` PASS** (including bit-exact ACT4 `lib/fp16.a4` execution matching `CpuCore(enableFpu: true)` vs. `mr4sim.py --enable-fpu`), Yosys `-DSYNTHESIS` preflight + 4-state Icarus Verilog simulation PASS (`asap7` FakeRAM + `ASIC_ENABLE_FPU=1`), and Colorlight ECP5-25F (`make cl5-bit CL5_ENABLE_FPU=1`): **`2,171 LUT4`**, **`787 TRELLIS_FF`**, **`4 DPR16X4`**, **`32/56 DP16KD`**, **`0 MULT18X18D`**, **`0 IOLOGIC`**, **`1 EHXPLLL`**, **`90.77 MHz` `nextpnr-ecp5` $F_{\max}$** (`91.08 MHz` peak; PASS @ `48 MHz`, `+750 LUT4` / `0 DSPs` when enabled, `0` overhead when off).

---

### Track F: CSP Multi-Core Architecture & Scaling
*Goal: Scale MicroRISC4's Transputer/CSP multi-core architecture to higher core counts, 2D mesh bisection bandwidth, and first-class language primitives.*

- [x] **F.1 Pipelined Per-Core Reset Tree → 48–56 Live ULX3S Cores & 8–16 Core Live MR4OS**
  - Created `ResetRepeater` (`mr4_reset_repeater` with `(* keep_hierarchy = "true" *)` and `(* keep = "true", syn_preserve = 1, dont_touch = "true" *)` so Yosys `flatten`/`opt_merge` never collapses per-core repeaters back into a global net) and `PerCoreResetTree.build(...)` (1-level for `<=8` cores, 2-level fanout `<=8`/branch for `>8` cores) in `hdl/mr4/lib/reset_repeater.dart`, wired into `Ulx3sTop`, `Cl5Top`, and `NocMultiCoreCacheWrapper` (`perCoreReset`), with lockstep reset & SV verification tests in `hdl/mr4/test/reset_tree_test.dart` (**70/70 `make test-rohd` PASS**).
  - Scaled `MR4OS` dynamically up to **16 cores** (`1` OS + `15` workers, `MAX_CORES = 16`, runtime `num_cores = noc_info & 0x00FF` clamped `2..16`, multi-digit PID formatting across `os_proc.a4`, `os_main.a4`, `os_shell.a4`, `ps.a4`, and `tools/mr4sim.py --workers 1..15`, verified booting & running `ps` across all 16 cores in `mr4sim`), and added `make ulx3s-mr4os-8core`, `make ulx3s-mr4os-16core`, `make ulx3s-manycore-48`, and `make ulx3s-manycore-56` (all existing `ulx3s-*` targets preserved intact).
  - **Verified ULX3S-85F (`LFE5U-85F-6BG381C`) Place & Route Results (`nextpnr-ecp5`):**
    - **`ulx3s-manycore-48` (48 live cores, `72 MHz`):** **`68,642/83,640 LUT4 (82%)`**, **`31,246 TRELLIS_FF (37%)`**, **`384 DPR16X4`**, **`96/208 DP16KD (46%)`**, `0 MULT18X18D`, `0 IOLOGIC`, `54` preserved `mr4_reset_repeater` modules (`6` group + `48` leaf), **`103.55 MHz` $F_{\max}$** (PASS @ `72.00 MHz` — **+18.49 MHz** faster than the old 32-core `85.06 MHz` ceiling!).
    - **`ulx3s-manycore-56` (56 live cores, `60 MHz`):** **`77,751/83,640 LUT4 (92%)`**, **`36,439 TRELLIS_FF (43%)`**, **`448 DPR16X4`**, **`112/208 DP16KD (53%)`**, `0 MULT18X18D`, `0 IOLOGIC`, `63` preserved `mr4_reset_repeater` modules (`7` group + `56` leaf), **`103.20 MHz` $F_{\max}$** (PASS @ `60.00 MHz` — **5.78 GIPS** peak on a single ECP5-85F!).
    - **`ulx3s-mr4os-8core` (8-core live MR4OS + SDRAM + SPI + Math, `72 MHz`):** **`29,957/83,640 LUT4 (35%)`**, **`10,594 TRELLIS_FF (12%)`**, **`178 DPR16X4`**, **`93/208 DP16KD (44%)`**, **`8/156 MULT18X18D (5%)`**, **`17/224 IOLOGIC (7%)`**, `8` preserved repeaters, **`91.68 MHz` $F_{\max}$** (PASS @ `72.00 MHz`).
    - **`ulx3s-mr4os-16core` (16-core live MR4OS + SDRAM + SPI + Math, `60 MHz`):** **`38,583/83,640 LUT4 (46%)`**, **`17,252 TRELLIS_FF (20%)`**, **`384 DPR16X4`**, **`94/208 DP16KD (45%)`**, **`1/156 MULT18X18D (0%)`**, **`17/224 IOLOGIC (7%)`**, `18` preserved repeaters (`2` group + `16` leaf), **`81.94 MHz` $F_{\max}$** (PASS @ `60.00 MHz`).
- [ ] **F.2 2D Mesh / Torus NoC (`Mr4MeshTile`)**
  - Extend `Mr4Tile` with a lean 2D XY-routed registered router (`N/S/E/W` + Local elastic hops, zero combinational loops) so 16–64 core ASIC clusters scale in bisection bandwidth and hop latency ($O(\sqrt{N})$ vs. $O(N)$) while preserving flat $F_{\max}$.
  - Verify a 4×4 (16-tile) mesh in ROHD/Verilator and hierarchical ORFS assembly.
- [ ] **F.3 First-Class CSP Primitives in ACT4 (`chan`, `send`, `recv`, `select`, `spawn`)**
  - Add native CSP channel syntax and runtime lowering in `tools/act4c.py` mapping directly onto the Hardware Lean Ring / Mesh (`0x0020`–`0x002A`) and Hardware Trap 14 doorbells, with multi-core CSP demo apps and regression tests in `make os-test`.

---

### Track H: MR4OS & Toolchain Polish
*Goal: Make MicroRISC4 a joy to program and use interactively directly on the ULX3S-85F.*

- [ ] **H.1 Fix `xi` Editor Bug & Refine MR4OS `/BIN` + `/WORK` Experience**
  - Reproduce and fix the `xi` bug encountered during live ULX3S-85F bring-up, add a regression test to `tools/test_os.py`, and polish shell ergonomics (e.g., default boot into `/WORK`, `/BIN/AUTOEXEC.DO` startup script support).
  **NOTE:** `xi` bug has been fixed, along with auto run file named `/BIN/BOOT.DO`, user boots into `/WORK`, and shell prompt shows currect directory. This should all be reviewed and tests updated as needed.
  - [ ] **H.2 ACT4 Optimizing Backend (Register Caching & Peephole Pass)**
  - Add a peephole optimizer and basic-block register-value tracker in `tools/act4c.py` to eliminate redundant loads/pushes, shrink `.PRG` binaries further, and improve real-world IPC across MR4OS and userland apps (verified bit-exact across 18/18 `make os-test` + ROHD co-sim).
- [ ] **H.3 On-Board Self-Hosting Dev Workflow**
  - Build a compact on-board assembler (`ASM.PRG`) or MuL-assisted build script so small MicroRISC4 assembly programs can be edited in `xi`, assembled into `.PRG` files in `/WORK`, and executed directly on worker cores *on the live ULX3S-85F with no host PC required*. **NOTE:** There is now `asm.a4` in `mr4src/apps/`.  It needs to be reviewed and make sure there are adequate tests for it.
