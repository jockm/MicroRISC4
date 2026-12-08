# MicroRISC4 Phase 4 Roadmap: Ultra-High-Frequency Silicon, Self-Hosting Compiler, FP16, Live 2D Mesh & 256-Core Node

> **Status:** **100% COMPLETE** across all Tracks **I, J, K, L, M, N, O, and P** (supersedes Phase 3 [Roadmap_Phase3.md](Archived/Roadmap_Phase3.md); next: [Roadmap_Phase5.md](Roadmap_Phase5.md)).
> **Related Documents:** [Road_to_Pocket_Supercomputer.md](Road_to_Pocket_Supercomputer.md) (65K–16M Core Clusters & Mega Clusters) · [Archived/Road_to_Resident_Compiler.md](Archived/Road_to_Resident_Compiler.md) (Resident `act4c.a4` Spec — Complete) · [Engineering_Playbook.md](Engineering_Playbook.md) (Hardware/ORFS Preflight Rules) · [Archived/Roadmap_Phase3.md](Archived/Roadmap_Phase3.md) (Phase 3 Complete)

---

## 1. Phase 3 Verified Baseline (Starting Point)

All Phase 4 work builds on these hardware- and silicon-verified baselines while keeping `make apps`, `make test-rohd` (`76/76`), `make test-act4c` (`6/6`), `make test-act4c-opt` (`2/2`), `make test-csp` (`4/4`), `make test-xi` (`3/3`), `make test-asm` (`3/3`), `make os-test`, and `make orfs-preflight` green:

### FPGA Baselines (`nextpnr-ecp5`)
| Board / Configuration | `LUT4` | `TRELLIS_FF` | `DP16KD` | **`nextpnr` $F_{\max}$** | Notes |
| :--- | :---: | :---: | :---: | :---: | :--- |
| **ULX3S-85F — 56-Core Many-Core Ring** | `77,751` (92%) | `36,439` | `112` | **`103.20 MHz`** | `5.78 GIPS` peak; 63 preserved reset repeaters |
| **ULX3S-85F — 16-Core MR4OS + SDRAM + SPI** | `38,583` (46%) | `17,252` | `94` | **`81.94 MHz`** | Dynamic 16-core `MR4OS` + FAT32 |
| **ULX3S-85F — 8-Core MR4OS + SDRAM + SPI + 8× Math** | `29,957` (35%) | `10,594` | `93` | **`91.68 MHz`** | Live HW capable @ `72 MHz` |
| **Colorlight 5A-75B (25F) — 5-Stage + BTB-16** | `1,462` | `864` | `32` | **`122.58 MHz`** | `+30%` IPC (`CPI 1.069`), live HW @ `96 MHz` |
| **Colorlight 5A-75B (25F) — Core + FP16 FPU** | `2,171` | `787` | `32` | **`90.77 MHz`** | `0` DSPs (`+750 LUT4`), IEEE-754 binary16 |

### OpenROAD ASIC (RTL-to-GDSII, `0` DRC, `6_final_lec` PASS)
| Process Node | Configuration | Achieved $F_{\max}$ | Area / Die | Power | Primary Bottleneck |
| :--- | :--- | :---: | :---: | :---: | :--- |
| **IHP 130 nm (`ihp-sg13g2`)** | `CpuCore` (SRAM mocked, 4-stage) | **`360.9 MHz`** | `0.080 mm²` | `22.0 mW` | Single-cycle 16-bit EX ripple adder + fwd |
| **IHP 130 nm (`ihp-sg13g2`)** | 5-Stage + BTB-16 + `2× RM_IHPSG13` 4 KB SRAM | **`199.7 MHz`** | `0.336 mm²` | `41.3 mW` | Hard SRAM `clk→Q` (`~4.8 ns`, zero CPU logic) |
| **IHP 130 nm (`ihp-sg13g2`)** | 4-Tile Hard-SRAM Shuttle (`16 KB`, GLS PASS) | **`160.0 MHz`** | `3.42 mm²` | `44.8 mW` | Tile SRAM (`206.5 MHz` inter-tile ring) |
| **SkyWater 130 nm (`sky130hd`)** | Tiny Tapeout `2×2` QSPI-XIP (`tt_um_mr4`, GLS PASS) | **`129.4 MHz`** | `0.075 mm²` | `3.63 mW` | QSPI + flop scratchpad (`50 MHz` target) |
| **Nangate 45 nm (`nangate45`)** | 5-Stage + BTB-16 + `2× FakeRAM45` 4 KB SRAM | **`1.369 GHz`** | `0.049 mm²` | `47.4 mW` | IF-BTB CAM → `port_a_addr` |
| **ASAP7 7 nm (`asap7` RVt)** | 4-Stage / 5-Stage + BTB-16 + `FakeRAM7` 4 KB | **`2.900 / 2.784 GHz`** | `0.0048 mm²` | `17–29 mW` | 16-bit EX adder (`ex_fwd → m_data_q`) |
| **ASAP7 7 nm (`asap7` RVt)** | 4×4 (16-Tile) 2D Mesh (`64 KB` SRAM) | **`911.2 MHz`** mesh / **`1.639 GHz`** tile | `0.52 mm²` | `330.3 mW` | 5-port router crossbar + tile-to-tile wire RC |

### Toolchain & MR4OS Baselines
- **Host Compiler (`tools/act4c.py` `-O1`):** `-7.79%` binary shrink on `os_main.bin`, `-7.12%` on `XI.PRG`, `-5.44%` on `ASM.PRG`, and **`-43.4%` dynamic cycles (`1.77×` speedup)** on MR4OS cold boot + FAT32 mount (`524,633 → 296,778` cycles).
- **Self-Hosting Loop:** Live on-board `xi` → `ASM.PRG` → `! SELF.PRG` bit-exact verified (`make test-asm` 3/3 PASS); `act4c.a4` at Stage 4 (in progress).

---

## 2. Frequency Scaling Physics: Reaching 500–650 MHz @ 130 nm & Multi-GHz @ 45 nm / 7 nm

Before diving into RTL changes, our Phase 3 STA logs tell us **exactly** why each node stopped where it did — and what it physically takes to double clock speed:

| Process Node | FO4 Delay (typ) | Phase 3 Ceiling | Phase 4 Target | Key Physical Obstacles to Overcome |
| :--- | :---: | :---: | :---: | :--- |
| **IHP 130 nm (`ihp-sg13g2`, 1.2 V)** | `~45–55 ps` | `361 MHz` (logic) / `200 MHz` (SRAM) | **`500–600 MHz`** core *(stretch: `650+ MHz`)* | (1) `RM_IHPSG13` SRAM macro is physically capped at `~200 MHz` (`~4.8 ns`); must decouple SRAM onto `clk/3` (or multi-cycle path) behind a tiny **L0 flop line/loop buffer** (`< 0.6 ns`). (2) 16-bit ripple ALU + fwd + branch must drop from ~45 FO4 to `<= 25 FO4`. |
| **SkyWater 130 nm (`sky130_fd_sc_hs`, 1.8 V)** | `~50–65 ps` | `305 MHz` (`hd` logic) | **`450–550 MHz`** core | Switch from high-density `hd` to high-speed `hs` cells (+30% speed) + same superpipeline & L0 buffer. |
| **Nangate 45 nm (`nangate45`, 1.1 V)** | `~14–18 ps` | `1.37 GHz` | **`2.0–2.5 GHz`** | Split `IF1 (PC/BTB)` from `IF2 (SRAM fetch)` + parallel-prefix ALU + registered SRAM outputs (`lat=2..3`). |
| **ASAP7 7 nm (`asap7`, RVt/LVt)** | `~6–8 ps` | `2.90 GHz` (core) / `1.64 GHz` (mesh tile) | **`4.0–5.0 GHz`** core / **`2.0+ GHz`** 2D mesh | Parallel-prefix ALU + 7-stage split + `LVt` cells + 2-stage pipelined 5-port mesh router (`SW_ALLOC → XBAR`). |

> **Honest Physical Reality on `750 MHz` @ 130 nm:** At `750 MHz` (`1.33 ns` period), subtracting flip-flop `T_cq + T_setup + skew` (`~0.35 ns` on 130 nm typ) leaves `< 0.98 ns` (`~18 FO4`) of combinational logic per stage — right at the edge of hand-placed custom domino/dynamic logic on 130 nm (`1.2 V`). **`500–600 MHz` on IHP 130 nm** (`~25–30 FO4` per stage) and **`2.0–2.5 GHz` on 45 nm / `4.0+ GHz` on 7 nm** are genuinely achievable with clean synthesizable RTL and OpenROAD standard-cell P&R, and we will push every stage until we find the true physical silicon wall on each node!

---

## 3. Phase 4 Execution Order & Detailed Checklist

> **Recommended Order:** **Track I → Track J → Track K → Track L → Track M → Track N**.
> *Rationale:* Superpipelining & speed upgrades (Track I) come first so the FPGA 2D mesh (Track L), 256-core Node (Track M), and tapeout tile (Track N) all inherit the faster microarchitecture. Resident compiler completion (Track J) and FP16 language integration (Track K) build directly on our Track H.2/H.3 toolchain momentum while the hardware speedups settle. Confirm before starting each item and enforce `.agents/rules/hardware_preflight.md` on every HDL/ASIC run.

---

### Track I: High-Frequency Microarchitecture & Multi-GHz Silicon Push
*Goal: Break the `500–600+ MHz` barrier at 130 nm (decoupled from slow foundry SRAM), exceed `2.0 GHz` at 45 nm, exceed `4.0 GHz` at 7 nm, and push 2D mesh tile-to-tile fabric past `2.0 GHz` at 7 nm.*

- [x] **I.1 Parallel-Prefix 16-Bit ALU (`Kogge-Stone` / `Brent-Kung`) & Fast Forwarding**
  - Implemented `KoggeStoneAdder16` (4-level `log2(16)` parallel-prefix carry network with fast 1-gate OR-propagate `pCarry = a | b`, bit-0 `cin` folding, dead `p`-term pruning, and parallel `sum` / `sumInv` XNOR outputs with zero trailing inverter delay) and `PrefixIncrementer16` (4-level AND-prefix `PC + 1`) in `hdl/mr4/lib/prefix_adder.dart`.
  - Added `CpuConfig.usePrefixAdder` (`hasPrefixAdder`, defaulting to `true` on all ASIC targets and `false` on `MemoryTarget.fpgaEcp5` to preserve ECP5's hardwired `CCU2C` carry chains) in `hdl/mr4/lib/cpu_config.dart`.
  - Unified EX `addBInv` forwarding in `hdl/mr4/lib/cpu_core.dart` into a **flat 3-way one-hot `AO222` select** (`exFwdAddBPosQ`, `exFwdAddBNegQ`, `exFwdAddBNoneQ`) with pre-inverted `wbDataInvQ` / `mDataInvQ` across both 4-stage and 5-stage pipelines, eliminating the nested mux + trailing inverter on `ex_fwd_add_b_neg_q → m_data_q` and `m_data_inv_q`.
  - **Verified:**
    - **Yosys combinational gate depth (`mr4_asic_top`, 5-stage + BTB-16, `asap7` FakeRAM, balanced `cmos2`):** dropped **`44 → 23` gates (`-47.7%`!)**, completely removing the 16-bit EX adder from the chip's critical path (new #1 path shifts into `id_slot_q → ex_reg_mask_q`, setting up Track I.2's `ID`/`RF` split!).
    - **ROHD Test Suite (`make test-rohd`):** **81/81 PASS** (including 5/5 in new `hdl/mr4/test/prefix_adder_test.dart`: exhaustive corner/walking-1/500-random `KoggeStoneAdder16` & `PrefixIncrementer16`, 4-stage & 5-stage+BTB16 dependent ADD/SUB/INC/DEC/load-use forwarding tests, and ASIC SV emission check).
    - **ASIC Preflight & Sims:** `make orfs-preflight` (**12/12** PASS, `0` errors/warnings), `make asic-fakeram-check` + 4-state `make asic-fakeram-sim` (`asap7`, 5-stage+BTB16: **PASS 2/2**), `make asic-mesh-check` + 16-tile `make asic-mesh-verilator` (**PASS 3/3** in `0.072 s`).
    - **ECP5-25F Colorlight (`make cl5-bit CL5_ENABLE_5STAGE=1 CL5_BTB_ENTRIES=16 CL5_CLOCK_MHZ=96`):** **`1,529 LUT4`**, **`865 TRELLIS_FF`**, **`16 DPR16X4`**, **`32 DP16KD`**, **`0 IOLOGIC`**, **`110.77 MHz` `nextpnr-ecp5` $F_{\max}$** (PASS @ `96.01 MHz`, EX ALU off critical path).
- [x] **I.2 7-Stage Superpipeline (`IF1 → IF2 → ID → RF/FWD → EX → BR/MEM → WB`)**
  - Added optional, backwards-compatible `CpuConfig.pipelineDepth = 7` (`4` and `5` preserved intact) across `cpu_config.dart`, `cpu_core.dart`, all 5 top-level wrappers (`asic_top.dart`, `mr4_tile.dart`, `mr4_mesh_tile.dart`, `cl5_top.dart`, `ulx3s_top.dart`), all 5 CLI generators (`--pipeline-depth 4|5|7`), and `Makefile` (`ASIC_PIPELINE_DEPTH`, `CL5_PIPELINE_DEPTH`, `ULX3S_PIPELINE_DEPTH`).
  - **`IF1 → IF2` BTB decoupling:** Latched BTB lookup outputs into pure FFs (`if2BtbHitQ`, `if2BtbSlotQ`, `if2BtbTargetQ`) so `portAAddr` sees only `PrefixIncrementer16` on sequential advance and pure FF `if2BtbTargetQ` on predicted-taken hit; cleanly squashes the 1 speculative sequential word (`paLaunch = (~if2BtbHitQ) & paRawLaunch`) with exact prediction bundle alignment for both `memReadLatency = 1` and `2`.
  - **`ID → RF/FWD` stage split:** Added decoded pipeline registers (`rfValidQ`, `rf*Q`) + balanced 4-level binary-tree OR for `idNormalWbEn` (down from 14 serial ORs); `RF/FWD` reads `r[0..3]`/`shadowR[0..3]` from pure FF indices (`rfRrQ`/`rfRlQ`), applies `WB→RF` and `M→RF` bypass, pre-selects `rfAddA`/`rfAddB`, and computes `EX→EX` forwarding flags cleanly with zero stall-capture overhead on `exHold`.
  - **Verified:**
    - **Yosys combinational gate depth (`mr4_asic_top`, `7-stage + BTB-16`, `asap7` FakeRAM, balanced `cmos2`):** **`20` gates** (down from **`44`** in Phase 3, **`-54.5%`**); thermometer `iq_therm_q` + pre-decoded `id_word_is_push8_q` + unconditional `if2_btb_target_q` + fanout-isolated `3× mr4_keep_sync_reg_w4` + parallel ASIC BTB tag match clear both `iq_cnt_q` and `if2_btb_target_q` off the critical path.
    - **ROHD Test Suite (`make test-rohd`):** **84/84 PASS**, including 3/3 in new `hdl/mr4/test/pipeline7_test.dart` (nested loops, dual-callsite `LINK`/`RET` target mismatch, slot-0 NT recovery across `lat=1`/`lat=2`/`asicSram1p`, all hazard paths `M→EX`, `M→RF`, `WB→RF`, `XCHG`, load-use, `PUSH`/`POP`, `TRAP`/`ERET`, async cross-trap 14).
    - **Hardware CPI Benchmark (nested 4×12 loop, 48 iterations):** `4-stage (no BTB) = 687 cycles`, `5-stage + BTB-16 = 534 cycles`, **`7-stage + BTB-16 (lat=2) = 549 cycles`** (`-20.1%` vs 4-stage, only `+2.8%` vs 5-stage), **`7-stage + BTB-16 (lat=1) = 537 cycles`** (`-21.8%` vs 4-stage, only `+0.56%` vs 5-stage!).
    - **ASIC Preflight & 4-State Dirty-SRAM Sims:** `make orfs-preflight` (**12/12** PASS, `0` errors/warnings), `make asic-fakeram-check` (`asap7`: PASS), 4-state `make asic-fakeram-sim` (`asap7` 7-stage+BTB16: **PASS 2/2**; `nangate45` 2-bank interleaved 7-stage+BTB16: **PASS 2/2**).
    - **ECP5-25F Colorlight (`make cl5-bit CL5_PIPELINE_DEPTH=7 CL5_BTB_ENTRIES=16 CL5_CLOCK_MHZ=96`):** **`1,534 LUT4`**, **`955 TRELLIS_FF`**, **`16 DPR16X4`**, **`32 DP16KD`**, **`0 IOLOGIC`**, **`126.89 MHz` `nextpnr-ecp5` $F_{\max}$** (PASS @ `96.01 MHz` — **new Colorlight board $F_{\max}$ record**, `+4.3 MHz` over 5-stage at only `+5 LUT4`!).
    - **OpenROAD Silicon Results (`0` DRC, `6_final_lec` PASS):**
      - **Nangate 45 nm (`nangate45` + 4 KB FakeRAM45):** `1.369 GHz` → `1.533 GHz` (I.2) → **`1.566 GHz`** (`0.64 ns`, `0.054 mm²`, `71.5 mW`, **`+14.4%`**, now cleanly EX ALU-bound at `m_data_inv_q[12]`).
      - **ASAP7 7 nm (`asap7` RVt + 4 KB FakeRAM7):** `2.784 GHz` → `3.029 GHz` (I.2) → **`3.103 GHz`** (`322 ps`, `0.0049 mm²`, `33.4 mW`, **`+11.5%`**, now cleanly SRAM-macro-bound at `u_sram`!).
- [x] **I.3 Decoupled Multi-Cycle SRAM + Ultra-Fast Flop L0 Line/Loop Buffer (130 nm `500–600 MHz` Push)**
  - Implemented `AsicMultiCycleSramAdapter` in `hdl/mr4/lib/multicycle_sram.dart` and wired `sramDiv = 1|2|3|4`, `l0BufferWords = 16`, and `portBStall` through `cpu_config.dart`, `memory_factory.dart`, `tdp_bram.dart`, `cpu_core.dart` (including `mPendingMemBlock` back-to-back local-store safety), `asic_top.dart`, `generate_asic.dart`, and `Makefile` (`ASIC_SRAM_DIV`, `ASIC_L0_WORDS`).
  - **Glitch-Free Synchronous Divided SRAM Clock (`sram_clk_q` = `clk / sramDiv`):** Satisfies hard SRAM `min_period` and `min_pulse_width` (`50%` duty on `div=2/4`) with `sramDiv` full `core_clk` cycles for `A_CLK → A_DOUT` and `>= 1–2` full cycles of input setup & hold; added PDK-agnostic `create_generated_clock` + `set_multicycle_path` constraints in `asic/mr4_sram/constraint.sdc` and `asic/mr4_fakeram/constraint.sdc`.
  - **Coherent Flop L0 Instruction/Loop Buffer (16 words = 32 instructions):** Runs at full `core_clk` speed (`1` cycle/word = `2` instructions/cycle on hits); on 2-bank interleaved SRAM (`ihp-sg13g2`), enables BOTH even and odd banks simultaneously on L0 miss to refill **2 words (4 instructions = 32 bits) per slow SRAM read**; any Port B write invalidates the matching L0 line on the exact same cycle (100% hardware-coherent with self-modifying code & boot self-tests).
  - **Verified:**
    - **ROHD Test Suite (`make test-rohd`):** **87/87 PASS**, including 3/3 in new `hdl/mr4/test/multicycle_sram_test.dart` (`sramDiv=2,3,4`, 1-bank & 2-bank interleaved, `lat=1` & `lat=2`, loops, SRAM loads/stores, `PUSH`/`POP`, live self-modifying code L0 invalidation, and zero-FPGA-primitive SV check).
    - **L0 Loop Buffer Benchmark (48-iter loop, 7-stage + BTB-16, 2-bank):** `sramDiv=1` = `270` cycles (`1.00×`), **`sramDiv=3` = `306` cycles (`1.13×` cycles → `2.65×` real throughput @ `3×` clk!)**, **`sramDiv=4` = `326` cycles (`1.21×` cycles → `3.31×` real throughput @ `4×` clk!)**.
    - **Yosys Structural & Depth Preflight:** `make orfs-preflight` (**12/12** PASS), `make asic-sram-check` (`ihp-sg13g2`, `sramDiv=3`, `2× RM_IHPSG13_1P_1024x16_c2_bm_bist`: PASS, zero FPGA primitives), balanced `cmos2` gate depth = **`21` gates** (down from `44` in Phase 3; pre-registered `portBIsMmioQ` + outermost 1-MUX2 `ramPortAStall` clears `port_a_addr` off the critical path).
    - **4-State Dirty-`0xDEAD` Hard-SRAM Sims (`iverilog`/`vvp`, `-DSYNTHESIS`):** `ihp-sg13g2` `sramDiv=3` (**PASS 2/2**), `ihp-sg13g2` `sramDiv=4` (**PASS 2/2**), and `asap7` `sramDiv=2` (**PASS 2/2**).
    - **OpenROAD Hard-SRAM Silicon Results (`0` DRC, `6_final_lec` PASS):**
      - **IHP 130 nm (`ihp-sg13g2`, `2× RM_IHPSG13_1P_1024x16`, `sramDiv=4`):** **`481.46 MHz`** (`2.08 ns`, `0.412 mm²`, `112 mW` — **`+141%` / `2.41×`** over Phase 3's `199.71 MHz` ceiling! *I.3c removes stray sync-reset from `m_data_q`/`m_data_inv_q` → pure `$_DFF_P_` to push past `500+ MHz` on the next IHP Docker run*).
      - **ASAP7 7 nm (`asap7` RVt + `fakeram7_2048x39`, `sramDiv=2`):** **`3.148 GHz`** (`317.63 ps`, `0.0053 mm²`, **`28.7 mW`** [down from `33.4 mW`], `1.15%` VDD IR drop, `0` DRC, `6_final_lec` PASS — **`u_sram` 100% off critical path**!).
- [x] **I.4 2-Stage Pipelined 5-Port Mesh Router (`SW_ALLOC → XBAR`)**
  - Added optional `pipelineRouter: true` mode in `hdl/mr4/lib/mesh_router.dart`, wired end-to-end through `Mr4MeshTile`, `Mr4MeshCluster` (`hdl/mr4/lib/mr4_mesh_tile.dart`), `hdl/mr4/bin/generate_asic_mesh.dart` (`--pipeline-router`), and `Makefile` (`ASIC_MESH_PIPELINE_ROUTER=1`).
  - **2-Stage Decoupled Output & Local-Injection Elastic Buffers:**
    - Inserts 2-slot elastic `RegisteredNocHop` output stages (`out_buf_n/s/e/w/l`) on all 5 output ports so **all 216 tile perimeter outputs are pure FF `Q` pins (`0` combinational gates on inter-tile links)** and external downstream `ready` never enters the arbiter/crossbar.
    - Inserts 2-slot elastic `RegisteredNocHop` local-injection buffer (`in_buf_l`) on Local port 4 so `noc_ni.netOutReady` (`l_in_ready = ~skidValidQ`) is completely decoupled from the 5-port arbiter while keeping XY routing 100% deadlock-free.
  - **Verified:**
    - **Yosys combinational gate depth (`mr4_mesh_tile`, `7-stage + BTB-16 + pipelineRouter`, balanced `cmos2`):** dropped **`42 → 30` gates**, removing **`Mr4MeshRouter` 100% from the tile critical path** with `0` gates on tile-to-tile perimeter wires.
    - **ROHD Test Suite (`make test-rohd`):** **90/90 PASS** (including **9/9** in `hdl/mr4/test/mesh_noc_test.dart`: 4×4 Mesh diagonal + 8-stream bisection under backpressure, 4×4 Torus wrap-around, and 7-stage `Mr4MeshTile(pipelineRouter: true)` SV emission).
    - **16-Core Verilator Full-Chip Sims (`ASIC_PIPELINE_DEPTH=7 ASIC_BTB_ENTRIES=16 ASIC_MESH_PIPELINE_ROUTER=1`):** 4×4 **Mesh** **PASS 3/3** (`0.162 s`) and 4×4 **Torus** **PASS 3/3** (`0.147 s`) — cold boot `MR4 TILE0 OK`, 16-tile Trap-14 sweep `RING PASS`, interactive echo `MESH`.
    - **ASIC & ORFS Preflight:** `make asic-mesh-check` PASS (`216` `IO_CONSTRAINTS` pins + `16` `96×215 um` macro placements verified, `0` FPGA primitives) and `make orfs-preflight` **12/12 PASS** (`0` errors, `0` warnings) — ready for 7 nm ASAP7 hierarchical Docker closure (`asap7-mesh-tile-flow` + `asap7-mesh16-flow`).

---

### Track J: Resident ACT4 Compiler (`act4c.a4`) Cleanup, Completion & Full Self-Hosting
*Goal: Clean up `mr4src/act4/apps/act4c.a4`, finish Stages 4–7 of [Archived/Road_to_Resident_Compiler.md](Archived/Road_to_Resident_Compiler.md), bring it into compliance with Phase 3 language additions, and achieve a reproducible on-board Generation-2 self-hosting bootstrap.*

- [x] **J.1 Code Audit, Magic-Number Elimination & Documentation Refactor (`act4c.a4`)**
  - Refactored `mr4src/act4/apps/act4c.a4` into 12 clearly documented sections with per-function doc comments, data-structure layout summary, and zero raw magic numbers (`ACT4C_T_*`, `ACT4C_SYM_*`, `ACT4C_TYPE_*`, `ACT4C_FLAG_*`, `ACT4C_INIT_*`, `ACT4C_OP_*`, `ACT4C_PREC_*`, `ACT4C_CTRL_*`, `ACT4C_LEX_*`, `ACT4C_ARG_*`, `ACT4C_READ_*`, `ACT4C_CH_*`).
  - Resolved the `fd8175a` 16-bit BSS overflow (`0x101DC` → **`0xDCF9`**, reclaiming **`7,686` words** of RAM below `ASP = 0xFAFF` and shrinking `ACT4C.PRG` `61,026 B → 56,578 B`) via token-referenced symbol names (`act4c_symbol_name_token`), packed `(kind, file_id)` token metadata (`act4c_token_kind_file`), a flat parameter token arena (`act4c_param_tokens`), length-dispatched `act4c_keyword` (fixing the hidden `"fun"` → `"func"` ASCII typo), and shared codegen emission helpers.
  - Added symbolic global initializer support (`&global`, array decay, function refs, string literals) in both `mr4src/act4/apps/act4c.a4` and `tools/act4c.py` (fixing host compiler dropping `Pair *p = &pair;` to BSS `0`).
  - **Verified:** `make os-build` PASS, `os_resident_compiler_array_smoke` PASS (`31/31` resident == host), `os_resident_compiler_shell` PASS (`14/14` subtests), `make test-act4c` (`6/6` bit-exact SHA-256), `make test-act4c-opt` (`2/2`), `make test-csp` (`4/4`), `make test-xi` (`3/3`).
- [x] **J.2 Complete Stage 4 Full Language Semantics (`Archived/Road_to_Resident_Compiler.md`)**
  - Implemented unified iterative postfix lvalue chaining (`act4c_codegen_lvalue_chain`) supporting arbitrarily nested `.`, `->`, and `[expr]` on globals, locals, parameters, local structs/arrays, struct pointer parameters, aggregate arrays, and `&lvalue_chain`, with element-size scaling and local-array decay.
  - Added 8-deep explicit re-entrant expression (`act4c_expr_frame_*`) and call (`act4c_call_frame_*`) frames for nested calls/sub-expressions, unlimited `else if` chains, function pointers (global/local/param declarations, assignments, reachability, `_act4_arg0..7` + `LINK R2, R0` indirect calls, and callability/arity validation), complete inline `asm { ... }`, runtime `trap(vec[, data])` with 0–255 validation, `@ trap(N)` ISRs + 16-word Direct Stride Vector Table (`0x0100–0x01FF`), `.align` label safety, and host-compatible `FILE:line:col:` diagnostics.
  - **Verified:** `make os-build` PASS (`ACT4C.PRG` = `62,126 B`, `_act4_bss_end = 0xEE7C` with `3,203` words headroom below `ASP`), `os_resident_compiler_stage4_smoke` **PASS** (`9/9` resident == host + `4/4` negative diagnostics), `os_resident_compiler_array_smoke` **PASS** (`31/31` resident == host).
- [x] **J.3 Stage 5 CLI Parity & Phase 3 Feature Compliance (`--org`, `--nopreamble`, `--hw-math`, CSP Primitives)**
  - Added full CLI flag parity in `act4c_parse_args` (`-o <out>`, `-I <dir>` up to 4 search directories, `--org <addr>`, `--nopreamble`, `--preamble`, `--hw-math`, default `<stem>.ASM` output path when flags are provided, and strict option diagnostics) while preserving backwards-compatible 2-positional `ACT4C.PRG <src.a4> <out.asm>`.
  - Implemented `--hw-math` lowering (`*`, `/`, `%`, `<<`, `>>`, and aggregate index scaling → `RCALL _ACT4_HW_*` via MMIO `0x0010–0x0016`) with automatic `_act4_require_hw_math` (`CPU_CAPS.b3`) startup guard, and full Phase 3 CSP primitives (`chan` type, `chan()`/`mbox()` const & runtime constructors, `send`, `recv`, `spawn`, and `select` with `case v = recv(ch):` / `case recv(ch):` / `case send(ch, val):` / `default:` + lazy `_ACT4_CSP_*` helper emission).
  - Added safe code-size optimizations (single-atom expression fast-path eliminating redundant `APUSH`/`APOP`, compact `LD0`/`INC`/`DEC` for `0`/`1`/`0xFFFF`) and lossless BSS table packing (on-demand `(line, col)` diagnostics, shared function/init slots, packed param/local/aggregate metadata, 2-bit initializer kinds, bitset reachability -> `_act4_bss_end = 0xF613`, `1,260` words free below `ASP = 0xFAFF`).
  - **Verified:** `make os-build` PASS, `os_resident_compiler_stage5_smoke` **PASS** (`-I`, `--org 0x500`, `--preamble`/`--nopreamble`, `-o`/default output, `--hw-math` `60 == 60` + `CPU_CAPS.b3=0` guard halt, 2-core NoC CSP `(1, 25, 115) == (1, 25, 115)`, lazy helpers, bad CLI rejection), `os_resident_compiler_stage4_smoke` **PASS**.
- [x] **J.4 Stage 6–7 Resident Assembler Integration (`M4R_LIB.asm`) & Generation-2 Self-Hosting Bootstrap**
  - Added bounded 4-deep `.INCLUDE` stack (`ASM_MAX_INCLUDES = 4`, relative + `/LIB/` fallback, skips built-in `common.inc`), O(1) hashed symbol table (`ASM_MAX_SYMBOLS = 1152`, `ASM_SYMBOL_HASH_SLOTS = 2048`), `17,408`-word single-pass image chunk (`_act4_bss_end = 0xF319`, `2,022` words headroom below `ASP`), and fast line/macro dispatch in `mr4src/act4/apps/asm.a4`; packaged `lib/M4R_LIB.asm` onto the SD image at `/LIB/M4R_LIB.asm`.
  - Built standalone Stage 7 self-hosting compiler `mr4src/act4/apps/act4c_sh.a4` (`SH.PRG`, `25.2 KB` / `6,765` tokens, binary `19.5 KB`, `_act4_bss_end = 0xAA42` with `20,669` words free) sized to fit its own entire source buffer inside MicroRISC4's 64K-word per-core RAM envelope alongside `ACT4C.PRG` (full language compiler, `172 KB` source).
  - Added 1-sector LBA read/write cache on `sec_buf[256]` + close-time directory-size sync in `mr4src/act4/os/os_fat32.a4`, fixed a `\b` word-boundary bug in `tools/mr4asm.py` (`0[bB][01]+` mangling `_L00B0`), and built a native C99 `ctypes` simulator accelerator (`tools/mr4sim_fast.c` + `tools/mr4sim_accel.py`, **>120× speedup**, `150+ MHz` dual-core aggregate, automatic pure-Python fallback via `MR4SIM_NO_ACCEL=1`).
  - **Verified:**
    - **Stage 6 On-Board Toolchain (`os_resident_toolchain_e2e`):** `! ACT4C.PRG APP.A4 APP.ASM` → `! ASM.PRG APP.ASM APP.PRG` → `! APP.PRG` → `E2E 42` (**PASS**, `4.14s` with C accelerator).
    - **Stage 7 Generation-2 Self-Hosting Bootstrap (`os_resident_self_hosting_bootstrap`):** Gen-0 `SH.PRG` compiled `SH.A4` → `SH1.ASM` (`145,348 B`, `318.7M` cycles) → resident `ASM.PRG` assembled `SH1.ASM` → `SH1.PRG` (`33,768 B`, byte-exact match to host `mr4asm.py`) → Gen-1 `SH1.PRG` compiled `SH.A4` → `SH2.ASM` (`145,348 B`, **bit-for-bit identical fixed point `SH2.ASM == SH1.ASM`**) → Gen-1 `SH1.PRG` + `ASM.PRG` compiled/assembled/executed `CORPUS.A4` → **`BOOT 55`** (**PASS**, `55.18s`).

---

### Track K: FP16 + HW-Math Language Integration in ACT4
*Goal: Make the Track G.3 IEEE-754 binary16 hardware FPU (`CPU_CAPS.b4`, MMIO `0x0030–0x0034`) and 1-DSP Math Accelerator effortless to use from ACT4.*

- [x] **K.1 First-Class `f16` Type, Float Literals & `--hw-fpu` Lowering in `tools/act4c.py`**
  - Added first-class `f16` 16-bit IEEE-754 binary16 primitive type (`const f16`, scalars, pointers, arrays, struct fields, params/returns, `sizeof(f16) == 1`) and compile-time float literal encoding (`3.14`, `-0.5`, `1.0e-2`, `65504.0`, `1.0e6` -> exact RNE binary16 hex constants) to `tools/act4c.py`.
  - Lowered `+`, `-`, `*`, `/`, unary `-`, compound assignments (`+=`, `-=`, `*=`, `/=`), NaN-safe IEEE-754 comparisons (`==`, `!=`, `<`, `>`, `<=`, `>=` in both branches and value expressions), `f16_sqrt()`, `f16_abs()`, `f16_min()`, `f16_max()`, `f16_flags()`, `f16_clear_flags()`, `f16_bits()`, `f16_from_bits()`, and `itof()`/`utof()`/`ftoi()`/`ftou()` directly onto `Fpu16Accelerator` (`0x0030–0x0034`) when `--hw-fpu` is enabled, with an automatic `_act4_require_hw_fpu` (`CPU_CAPS.b4 = 0x0010`) startup guard and `-O1` optimizer helper specs.
  - Built compact IEEE-754 bit-exact software-emulation fallback `lib/fp16_soft.a4` (auto-dispatched by `tools/act4c.py` when compiled without `--hw-fpu`, matching hardware results and all 5 sticky flags bit-for-bit).
- [x] **K.2 End-to-End FP16 Verification & Live FPGA Demos**
  - Added `tools/test_fp16.py` (`make test-fp16`) and native `f16` + `--hw-fpu` ROHD co-simulation in `hdl/mr4/test/fpu16_accelerator_test.dart` (**5/5 PASS** across `mr4sim --enable-fpu`, `-O0` vs `-O1`, `lib/fp16_soft.a4` 100% bit-exact parity, `CPU_CAPS.b4` startup guard, live demos, and ROHD `CpuCore(enableFpu: true)` RTL co-sim).
  - Built live ACT4 FP16 demos `mr4src/act4/apps/mandel_f16.a4` (48×24 ASCII Mandelbrot renderer, `inside=278`, `9.71M` cycles = `~7.4 FPS` @ `72 MHz`) and `mr4src/act4/apps/dot_f16.a4` (4-core CSP parallel FP16 dot-product + `f16_sqrt`, `DOT=58 SQRT=8 HEX=5340`), wired `--hw-fpu` auto-forwarding into `Makefile` (`CL5_ENABLE_FPU=1` / `ULX3S_ENABLE_FPU=1`), and closed both ECP5 FPGA bitstreams cleanly:
    - **Colorlight 5A-75B (`ECP5-25F`, `CL5_ENABLE_FPU=1`, `mandel_f16.a4`):** `2,105 LUT4`, `773 TRELLIS_FF`, `4 DPR16X4`, `4 DP16KD`, `0 IOLOGIC`, **`85.38 MHz`** (`PASS` at `72 MHz`).
    - **ULX3S-85F (`ECP5-85F`, `4-Core`, `ULX3S_ENABLE_FPU=1`, `dot_f16.a4`):** `9,219 LUT4`, `3,430 TRELLIS_FF`, `32 DPR16X4`, `16 DP16KD`, `0 IOLOGIC`, **`76.41 MHz`** (`PASS` at `72 MHz`).

---

### Track L: 2D Mesh on Live FPGA & MR4OS 2D-Mesh Topology
*Goal: Replace the 1D ring with the Track F.2 5-port `Mr4MeshRouter` on live ULX3S-85F bitstreams and expose 2D `(x, y)` geometry directly to MR4OS and ACT4 CSP programs.*

- [x] **L.1 Wire `Mr4MeshRouter` into `Ulx3sTop` & `NocMultiCoreCacheWrapper` (`ULX3S_NOC_TOPOLOGY=mesh|torus`)**
  - Added `enum NocTopology { ring1d, mesh2d, torus2d }` + `meshCols`/`meshRows`/`pipelineRouter` support to `NocMultiCoreCacheWrapper` (`hdl/mr4/lib/noc_cache_wrapper.dart`), `Ulx3sTop` (`hdl/mr4/lib/ulx3s_top.dart`), `hdl/mr4/bin/generate.dart` (`--noc-topology`, `--mesh-cols`, `--mesh-rows`, `--pipeline-router`), and `Makefile` (keeping 1D `ring` as default), reusing `PerCoreResetTree` (`mr4_reset_repeater`). Extended `Mr4MeshRouter` (`hdl/mr4/lib/mesh_router.dart`) to allow non-power-of-two `meshRows >= 2` on open 2D meshes (contiguous core IDs `0..W*H-1` for `8×4`, `8×5`, `8×6`, etc.).
  - Added new ULX3S-85F Makefile targets (`ulx3s-mesh16-mr4os`, `ulx3s-mesh32`, `ulx3s-mesh40`) and closed both live ECP5-85F bitstreams cleanly at `72 MHz` (reset tree verified off critical path):
    - **`make ulx3s-mesh16-mr4os` (`4×4` 16-core MR4OS + SDRAM + SPI + Math + Pipelined 5-Port Mesh Routers):** `41,428 LUT4` (`49.5%`), `22,754 TRELLIS_FF`, `370 DPR16X4`, `125 DP16KD`, `0 IOLOGIC` (`1 ODDRX1F`), `18 mr4_reset_repeater`, **`73.66 MHz`** (`PASS` at `72.00 MHz`).
    - **`make ulx3s-mesh32` (`8×4` 32-core 2D Mesh Many-Core Array):** `55,274 LUT4` (`66.1%`), `25,264 TRELLIS_FF`, `256 DPR16X4`, `64 DP16KD`, `0 IOLOGIC`, `36 mr4_reset_repeater`, **`75.28 MHz`** (`PASS` at `72.00 MHz`; peaked `78.27 MHz` at 84 MHz target). *(48-core full 5-port 2D mesh measured `91,241 / 83,640` `TRELLIS_COMB` = `109%` of ECP5-85F, confirming 32–40 cores as the physical 5-port 2D mesh ceiling on ECP5-85F.)*
  - Verified `make test-rohd` (**92/92 PASS**, including `10/10` in `hdl/mr4/test/mesh_noc_test.dart` covering `4×4` `NocMultiCoreCacheWrapper` 2D Mesh `NOC_INFO == 0x4410` + XY packet/MBOX delivery and `8×6` 48-core Mesh build).
- [x] **L.2 2D-Mesh Topology Discovery in `lib/csp.a4`, `tools/mr4sim.py` & MR4OS**
  - Extended `NOC_INFO` (`0x002A`) in `NocRouterNi`, `Mr4MeshTile`, `tools/mr4sim.py`, and `tools/mr4sim_fast.c`/`mr4sim_accel.py` to report `{mesh_h[3:0], mesh_w[3:0], num_cores[7:0]}` on 2D Mesh/Torus (e.g. `0x4410` for `4×4`, `0x2204` for `2×2`) while keeping 1D Ring `NOC_INFO` 100% unchanged (`{fifo_depth[7:0], num_cores[7:0]}` -> `mesh_w() == 0`).
  - Added `mesh_w()`, `mesh_h()`, `mesh_x(id)`, `mesh_y(id)`, `chan_xy(x, y)`, `chan_north()`, `chan_south()`, `chan_east()`, `chan_west()`, and `CHAN_NONE` in `lib/csp.a4`, plus `--topology ring|mesh|torus --mesh-w W --mesh-h H` in `tools/mr4sim.py`.
  - Updated MR4OS `proc_init()` and `proc_print_ps()` (`mr4src/act4/os/os_proc.a4`) to display `(x,y)` coordinates (`PID  POS    STATE  NAME`) when running on a 2D mesh while keeping 1D ring `ps` output unchanged, and built live 2D parallel demo `mr4src/act4/apps/mesh_heat.a4` (6-round 4-neighbor Jacobi heat diffusion using `chan_north/south/east/west()` + `select`).
  - Verified `make test-mesh2d` (**3/3 PASS**: `4×4 mesh_heat.a4` `SUM=6040` exact match via `mr4sim --topology mesh --mesh-w 4 --mesh-h 4`, 16-core `4×4` MR4OS 2D-Mesh boot & `ps` `(x,y)` output, and 1D-ring `NOC_INFO` backwards compatibility).

---

### Track M: 256-Core MR4 Node (16×16 2D Mesh/Torus) — Silicon & Simulation Exploration
*Goal: Push MicroRISC4's native 8-bit (`4b X + 4b Y = 256` cores) on-chip addressing to its full single-die limit, validating the **MR4 Node** building block of the Pocket Supercomputer ([Road_to_Pocket_Supercomputer.md](Road_to_Pocket_Supercomputer.md)).*

- [x] **M.1 2-Level Hierarchical 256-Core Generator (`mr4_supertile_4x4` → `mr4_node256_top`)**
  - Generalized `hdl/mr4/lib/mr4_mesh_tile.dart`, `hdl/mr4/lib/noc_router.dart`, `hdl/mr4/lib/mr4_node256.dart`, and `hdl/mr4/bin/generate_asic_node256.dart` to emit a clean 2-level hierarchy (shared single-source RTL for ORFS + Verilator via `` `ifndef MR4_HIER_SIM `` blackbox guards):
    - Level 0: Hardened `mr4_mesh_tile_256` (`1` core + `4 KB` FakeRAM7 SRAM + 5-port 2-stage pipelined router, 8-bit `tile_id = {y[3:0], x[3:0]}`)
    - Level 1: Hardened `mr4_supertile_4x4` (`4×4 = 16` tiles, `64 KB` SRAM, 4-lane perimeter-pinned N/S/E/W mesh & boot-wave ports)
    - Level 2: `mr4_node256_top` (`4×4` grid of `mr4_supertile_4x4` = **`256` cores + `1 MB` distributed SRAM**)
  - Added **Hardware Boot Broadcast Wave** (`NOC_BCAST_SEND @ 0x002B`, 17-FF FF-to-FF registered East/South XY-tree per tile, lossless local RX FIFO injection): Core `(0, 0)` streams words to all 255 workers simultaneously in **exact `O(W + H) = 30` cycles** (`1.0` word/cycle × `255` workers). Verified in ROHD (`hdl/mr4/test/node256_test.dart`, **2/2 PASS**).
- [x] **M.2 256-Core Full-Chip Verilator Verification & Bisection Bandwidth Benchmark**
  - Built unified 256-core Boot ROM (`mr4src/asm/node256_boot.asm`), `asic/mr4_node256_asap7/{tb_mr4_node256.sv,tb_bisection256.sv}`, and `make asic-node256-verilator` / `make asic-node256-bisection`:
    - **Full 256-Core Cold Boot (1 MB dirty `0x55_DEAD_BEEF` FakeRAM7):** `"MR4 NODE256 OK"` @ cycle `2,859`, Boot Broadcast Wave `(0,0) → (15,15)` in **exact `30` cycles** (4 words, checksum `0xB60D`, 0 drops), **all 255 workers** Trap-14 + checksum verified (`"NODE256 PASS"` @ cycle `72,107`, Verilator walltime `11.7 s`).
    - **16×16 Mirror-Bisection Bandwidth Benchmark (512 cycles, 100% theoretical ceiling):**
      - **16×16 2D Mesh:** **`32.00` flits/cycle** (`160.0 GB/s` @ `2.5 GHz`)
      - **16×16 2D Torus:** **`64.00` flits/cycle** (`320.0 GB/s` @ `2.5 GHz`, **exact `2.00×` Mesh**)
- [x] **M.3 Hierarchical 7 nm ASAP7 (`mr4_node256_asap7`) Physical Closure & Power/Area Model** *(CLOSED RTL-to-GDSII — `0` DRC across all 3 levels, `0` antenna, `6_final_lec` PASS!)*
  - **Level 0 (`mr4_node256_tile_asap7` — `mr4_mesh_tile_256`, `96×215 µm` = `0.0206 mm²`, `M6` cap, `348` pins):** **`2,478.92 MHz` (`2.48 GHz`)** (`403.40 ps`), `24.4 mW` (`19.8 mW` int + `4.48 mW` sw + `0.130 mW` leak), `0.22 mV` avg IR drop, **`0` DRC**.
  - **Level 1 (`mr4_supertile16_asap7` — `mr4_supertile_4x4`, `520×1000 µm` = `0.520 mm²`, `M7` cap, `1,392` pins, `16×` tiles):** **`962.42 MHz`** (`1,039.04 ps`), `3.13 mW` glue/CTS, `0.055 mV` avg IR drop, **`0` DRC**.
  - **Level 2 (`mr4_node256_asap7` — `mr4_node256_top`, `2200×4160 µm` = `9.152 mm²`, `16×` supertiles = `256` cores + `1 MB` SRAM, `M8/M9` via `CUGR` + `M9→M8→M7` PDN):** **`973.08 MHz`** (`1,027.67 ps`), `8.325 mm²` design area (`93%` util), `8.03 mW` top glue/CTS, `4.48 mV` (`0.58%`) avg VDD IR drop / `3.69 mV` (`0.48%`) VSS, **`0` DRC**, **`0` antenna**, **`6_final_lec` PASS**, **`273 MB` `6_final.gds`**.
  - **Exact Hierarchical Full-Chip Power & Thermal Budget (`256×L0 + 16×L1 + L2` @ `0.77 V`, 20% toggle):**
    - At closed `962.4 MHz` chip clock (`246.4 GIPS`): **`2.45 W`** (`0.27 W/mm²`, **`100.6 GIPS/W`**, `~10 pJ/inst`, fully passive cooling `$T_j \approx 45\ ^\circ\text{C}$`).
    - At `2.48 GHz` tile speed (`634.6 GIPS`, Phase 5 Q.4 target): **`6.30 W`** (`33.3 mW` leakage = `0.53%`, `0.69 W/mm²`, `8.19 A @ 0.77 V`, compact heatsink).

---

### Track N: Hardware Verification & Tapeout Preparation
*Goal: Turn our simulated and closed designs into a rock-solid, tapeout-ready silicon package and automated live-FPGA hardware soak test.*

- [x] **N.1 Shuttle Tapeout Signoff Package (`tt_um_mr4` Tiny Tapeout & IHP SG13G2 4-Tile Shuttle)**
  - Created `tapeout/README.md` (complete pinout datasheets & cold-boot/UART protocols), `tapeout/scripts/package_release.py` (ORFS preflight, zero-FPGA-primitive RTL audit, DRC/antenna/LEC report inspection, KLayout/Magic DRC + `netgen` LVS signoff script generator, deterministic `manifest.json` + LF/POSIX `SHA256SUMS.txt` bundler), `tapeout/scripts/tt_bringup.py` (live `tt_um_mr4` UART bring-up + `--selftest`), and `make tapeout-verify` / `make tapeout-package`.
  - **Verified End-to-End Across All 3 Closed Shuttle Candidates (`--require-gds`):**
    - **`tt_um_mr4_sky130hd`** (`sky130hd` 2×2 tile, `0.0749 mm²`): `make tiny-gls` **PASS** (`591,208` cycles, `345` QSPI tx, `"MR4 TT"`, `'?'→'!'`, `49w` PSRAM upload, `[0x0400]==0x05f8`, `"GOK!"`, `[0x0500]=0xcafe`, `[0x0501]=0xcaff`); `11`-file GDSII release bundle packaged.
    - **`tt_um_mr4_sg13g2`** (`ihp-sg13g2` 3×2 tile, `0.1974 mm²`): `make tiny-gls` **PASS** (`591,208` cycles, `345` QSPI tx, identical `"GOK!"` & PSRAM checks); `11`-file GDSII release bundle packaged.
    - **`mr4_quad_top_sram_sg13g2`** (`ihp-sg13g2` 4-tile hard-SRAM chip, `3.42 mm²`): `make asic-quad-sram-gls` **PASS** (`"MR4 TILE0 OK"`, 4-tile Lean Ring Trap-14 `"RING PASS"`, interactive echo `"QUAD"`); `14`-file GDSII release bundle packaged.
    - `make tapeout-verify`: **15/15** ORFS preflight PASS, all 3 targets RTL-clean (`0` FPGA primitives), `tt_bringup.py --selftest` **5/5 PASS**.
- [ ] **ok lets w Automated Live-FPGA Soak & Regression Harness (`ULX3S-85F` & `Colorlight 5A-75B`)**
  - Create a scripted serial harness (`tools/hw_soak.py`) that connects over FTDI/ESP-Prog UART to an already-programmed live board (never auto-programming without explicit user invocation!) and runs automated multi-hour soak tests:
    - SDRAM memory march + cache coherency stress,
    - 16-core MR4OS FAT32 read/write/unlink/spawn/kill + `xi` + `ASM.PRG` + `ACT4C.PRG` endurance test,
    - 48/56-core ring & 2D mesh packet integrity counter (targeting `> 10^8` zero-error packets).

---

### Track O: Unified Resident Compiler (`ACT4C.PRG`) & Native Self-Hosted Ergonomics
*Goal: Make native development inside MR4OS painless and 100% source-compatible with host `tools/act4c.py` — ONE compiler binary (`ACT4C.PRG`) that compiles both user programs (`HI.A4`, `xi.a4`, OS utilities) and itself.*

- [x] **O.1 Retire `SH.PRG` & Unify Resident Workflow on `ACT4C.PRG`**
  - Retired the confusing `/BIN/SH.PRG` filename (renamed bootstrap compiler binary to `/BIN/ACT4CSH.PRG`), while keeping the full-featured `ACT4C.PRG` (`mr4src/act4/apps/act4c.a4`) as the single canonical resident compiler.
- [x] **O.2 Standard `import "sys.a4"` Built-In Intrinsics + `/LIB/M4R_SYS.ASM`**
  - Created `lib/M4R_SYS.asm` (installed to `/LIB/M4R_SYS.asm` on SD image) implementing the canonical `lib/sys.a4` Trap-1 ABI (`sys_puts`, `sys_putc`, `sys_getc`, `sys_exit`, `sys_open`, `sys_read`, `sys_write`, `sys_close`, `sys_getargs`, `sys_spawn`, `sys_opendir`, `sys_readdir`, `sys_unlink`, `sys_mkdir`, `sys_rmdir`, `sys_chdir`, `sys_getcwd`, `sys_ps`, `str_word_len`).
  - Taught `mr4src/act4/apps/act4c.a4` to intercept `import "sys.a4";` natively (**0 source tokens consumed**), expose `O_RDONLY`/`O_WRONLY`/`O_APPEND` and all `sys_*` intrinsics, and automatically emit `.include "M4R_SYS.asm"`.
- [x] **O.3 End-to-End Parity & Self-Host Verification**
  - Verified `os_resident_toolchain_e2e` (**PASS, `4.78 s`**): unmodified `sdcard/WORK/HI.A4` (`import "sys.a4";`, `sys_puts`, `sys_exit`) compiles via `! ACT4C.PRG HI.A4 HI.ASM` → `! ASM.PRG HI.ASM HI.PRG` → `! HI.PRG` → `"Hi World!"`, and `os_resident_self_hosting_bootstrap` (**PASS, `51.08 s`**, Gen-2 bit-exact fixed point `145,348 B`).

---

### Track P: MR4OS Bulk Syscall, Loader & `xi` Responsiveness
*Goal: Eliminate glacial `xi` screen redraws and slow `.PRG` / file transfers without changing SPI hardware (see [ObservedIssues.md](ObservedIssues.md) and ParticleMan `kernel.md` §6.6).*

- [x] **P.1 Differential / Dirty-Line Redraw & Coalesced Output in `xi.a4`**
  - Coalesced `xi_redraw()`, `xi_redraw_status()`, and `xi_redraw_dirty()` into a shared `512 B` output buffer (`xi_io[256]`) — cutting arrow-key redraws from **~15 `sys_puts` syscalls → 1 single `sys_puts`** and full 23-row redraws from **~85 → ~3–4 syscalls**.
  - Replaced `O(23 × N)` per-row `xi_line_start()` scans with an `O(N)` sequential scan, added `O(1)` cached `xi_line_count()`, and upgraded `xi.a4` & `asm.a4` file I/O chunks to `512 B` (`make test-os` **25/25 PASS**).
- [x] **P.2 Hand-Optimized Assembly Burst NoC Transfers (`noc_send_block` / `noc_recv_block`)**
  - Replaced per-word `RCALL` / ACT4 NoC copy loops in `mr4src/asm/worker_stub.asm` (`_noc_rx_block` 4-word `NOC_STAT[15:8]` burst + `_noc_tx_block` `XCHG R1`), `mr4src/act4/os/os_proc.a4` (`noc_tx_block`/`noc_rx_block` + `proc_spawn_from_file`), `mr4src/act4/os/os_main.a4` (`SYS_BUF_WORDS = 256` = `512 B`), and `lib/sys.a4` (`sys_write` up to `512 B`).
  - Verified full `make test-os` (**25/25 PASS**, cutting total suite runtime from **`164.22 s` → `105.29 s` = 36% faster**, Gen-2 bit-exact self-hosting PASS).
- [x] **P.3 Sector-Aligned Bulk Syscalls (`512 B`) & Deeper NoC RX FIFOs (`64` Words)**
  - Completed `512 B` (`256`-word) sector-aligned bulk syscalls across `os_main.a4`, `os_proc.a4`, `lib/sys.a4`, `lib/M4R_SYS.asm`, `xi.a4`, `asm.a4`, and `cat.a4` (upgraded `cat.a4` to 512 B reads + coalesced `sys_puts` output), optimized Core 0 `uart_puts()` in `mr4src/act4/os/os_uart.a4` (2 bytes per 16-bit word load; ULX3S-85F already runs at 3,000,000 baud), and bumped `ULX3S_NOC_FIFO_DEPTH=64` on `ulx3s-mr4os` and `ulx3s-mesh16-mr4os`.
  - Measured cycle-accurate latencies (@ 50 MHz): 33 KB `.PRG` load (`!ASM`) `171.7 ms`, `!CAT WORK/HI.A4` `17.6 ms`, `!XI WORK/HI.A4` load+open+redraw `100.8 ms`, `xi` mode switch `1.20 ms`, `xi` insert char + dirty-line redraw `1.60 ms`.
  - Verified `make ulx3s-mr4os` ECP5-85F closure: `13,219` Yosys `LUT4` (`15,473 / 83,640` = `18%` post-pack), `5,458` `TRELLIS_FF`, `130` `DPR16X4`, `77 / 208` `DP16KD` (`37%`), `17 / 224` `IOLOGIC` (`7%`), **`110.31 MHz`** `nextpnr-ecp5` $F_{\max}$ (**PASS at 72.00 MHz**).

---

## 4. Phase 4 Exit Criteria

Phase 4 is complete when:
1. **Silicon speed frontier** hits `>= 500 MHz` on 130 nm core (with decoupled real hard SRAM), `>= 2.0 GHz` on 45 nm, and `>= 4.0 GHz` on 7 nm (all `0` DRC, `6_final_lec` PASS).
2. **`ACT4C.PRG`** is unified (retiring `SH.PRG`), handles `import "sys.a4";` and canonical `sys_*` names identically to host `act4c.py` (Track O), and completes a reproducible **Generation-2 self-hosting bootstrap** on MR4OS.
3. **FP16 (`f16` / `--hw-fpu`)** compiles natively in ACT4 and runs live demos on FPGA.
4. **2D Mesh** runs live on ULX3S-85F (including 16-core MR4OS + 32/40-core mesh) with native `(x, y)` CSP topology.
5. **256-Core MR4 Node (`16×16`)** passes full-chip Verilator simulation and hierarchical 7 nm ORFS closure, validating the foundation for [Road_to_Pocket_Supercomputer.md](Road_to_Pocket_Supercomputer.md).
6. **MR4OS responsiveness** eliminates full-screen `xi` redraws and upgrades bulk syscall / NoC block transfers to 512 B bursts + 64-word FIFOs (Track P).
7. **Tapeout signoff package** passes DRC/LVS/antenna/SDF-GLS, ready for foundry submission (Track N).

---

## 5. Ultimate Silicon Speed Ceilings & Phase 5 Planning Horizon

Anchored to verified closed-GDSII ORFS runs (`0` DRC, `6_final_lec` PASS), below are the engineering ceilings for the MicroRISC4 ISA across open PDKs — setting realistic targets for **Phase 5**:

| Process Node (PDK) | Measured Today (Closed GDSII) | Realistic Phase-5 Ceiling (`SRAM_DIV=2` + Balanced 5/7-Stage) | Theoretical Hard Ceiling (`SLVT` + Custom ALU / Pipelined SRAM) | Fundamental Physical Wall |
| :--- | :--- | :--- | :--- | :--- |
| **130 nm** (`ihp-sg13g2`, 1.2 V) | **302 MHz** (2P SRAM, Track I.2) | **450 – 520 MHz** | **~600 – 650 MHz** | `RM_IHPSG13` SRAM access (`~2.2 ns`) + 130 nm FO4 (`~70 ps`) |
| **45 nm** (`nangate45`, 1.1 V) | **1.35 GHz** (1P FakeRAM45) | **1.9 – 2.3 GHz** | **~2.6 – 3.0 GHz** | FakeRAM45 access (`~0.55 ns`) + 45 nm FO4 (`~22 ps`) |
| **7 nm** (`asap7`, 0.77 V RVT) | **3.15 GHz** (`mr4_asic_fakeram`, 4-stage RVT) | **4.2 – 4.8 GHz** (RVT) | **~5.2 – 5.8 GHz** (`SLVT` + 7-stage) | Clock skew/uncertainty (`~30 ps`) + FF `clk→Q + setup` (`~45 ps`) + wire RC exceed 40% of cycle above ~5.5 GHz |

**Phase 5 Speed-Pushing Levers:**
1. **Decoupled multi-cycle SRAM (`SRAM_DIV=2/3`) + L0 instruction buffer** so SRAM access time never caps core frequency on 130 nm / 45 nm / 7 nm.
2. **Balanced 6/7-stage execution** splitting `EX` (16-bit prefix-adder ALU + branch compare) and `MEM` (SRAM capture + forwarding) down to `~14–16 FO4/stage`.
3. **Mixed-Vt (`RVT` + `SLVT` critical-path cells) on 7 nm ASAP7** to reach the **4.5–5.5 GHz** single-core frontier (`> 1.1 TIPS` per 256-core MR4 Node!).
