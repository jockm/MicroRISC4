# Road to Phase 6: Refinement, New Math, ROHD Modernization & 256-Core Timing Closure

> **Scope:** Phase 6 refines the mature Phase 5 MicroRISC4 + Mr OS platform before Phase 7's power/sleep work and **Pano G2 port (deferred to Phase 7)**.
> **Execution strategy:** Fast local wins first (`6.1`–`6.3`), then new floating-point types (`6.4`), then the ~2.5 h Docker ASIC rerun (`6.5`).

---

## Baseline Entering Phase 6 (from Phase 5 Closeout)

- **Nangate 45 nm (`mr4_asic_fakeram`, 8-stage, `BTB=16`, `sramDiv=4`):** `1.956 GHz` (`0` DRC, `VDD` 1.18%, `VSS` 0.95%, `sram_clk` MET +0.65 ns) — single-Vt physical ceiling.
- **ASAP7 7 nm (`8`-stage, `BTB=16`, `sramDiv=3`, `mixed` Vt, `0` DRC at all levels):**
  - Level-0 `mr4_node256_tile_asap7` (1 core): **2,809.57 MHz** (internal FF→FF MET > 2,857 MHz, `sram_clk` MET +191.25 ps, VDD IR 0.78%, VSS IR 0.75%).
  - Level-1 `mr4_supertile16_asap7` (16 cores): **~2.0 GHz** internal tile→tile (`u_tile_0_2 -> u_tile_0_1`, `-138.16 ps` @ 360 ps; reported 1,141.93 MHz reflects ideal-vs-propagated SDC clock latency).
  - Level-2 `mr4_node256_asap7` (256 cores, 9.15 mm², 1 MB SRAM): **1,327.94 MHz** (`wns=-393.05 ps`, 93% util, avg IR VDD 1.0% / VSS 0.8%, worst-case hotspot VDD 27.80% / VSS 43.21%, 2h32m, peak 27.5 GB).
- **ROHD packages (current `hdl/mr4/pubspec.yaml`):** `rohd 0.6.11` (0.7.7 available), `rohd_hcl 0.2.1` (0.3.5 available), `rohd_vf 0.6.0` (0.7.0 available), `rohd_cosim 0.3.0` (0.4.0 available).

---

## Track 6.1 — ROHD Modernization (`ROHD`, `ROHD-HCL`, `ROHD-VF`)

**Goal:** Upgrade to current ROHD releases where beneficial, benchmark faster pure-ROHD memory simulation, and adopt vetted `rohd_hcl` / `rohd_vf` components where they beat hand-rolled code.

- **6.1a — Dependency Audit & Upgrade:**
  - Evaluate breaking changes and upgrade `rohd` (`0.6.11 → 0.7.x`), `rohd_hcl` (`0.2.1 → 0.3.x`), `rohd_vf` (`0.6.0 → 0.7.x`), and `rohd_cosim` (`0.3.0 → 0.4.x`) in `hdl/mr4/pubspec.yaml`.
  - Verify `make analyze`, `make test-rohd`, and identical SV generation (`make asic-fakeram-check`, `make asic-node256-check`).
- **6.1b — Memory Simulation & Tooling Evaluation:**
  - Benchmark pure-ROHD memory simulation speed vs Icarus/Verilator co-sim; check whether compiled `iverilog` fallbacks are still needed.
  - Check debugger / waveform viewer ergonomics for day-to-day RTL debugging.
- **6.1c — `rohd_hcl` & `rohd_vf` Adoption Audit:**
  - Survey custom FIFOs, arbiters, prefix adders, and reset synchronizers against `rohd_hcl` equivalents; document every component adopted or intentionally kept custom (e.g., ASIC `(* keep_hierarchy *)` or timing-critical one-hot logic).
  - Prototype at least one `rohd_vf`-based testbench (e.g., `Mr4MeshRouter` backpressure/scoreboarding) and decide where `rohd_vf` adds the most value.

**Exit Criteria:** Decision memo + green `make test-rohd` and `make asic-node256-check` on upgraded dependencies.

---

## Track 6.2 — Code Cleanup & Constant Hygiene

**Goal:** Eliminate magic numbers, consolidate OS constants into `mr4src/act4/lib/sys.a4`, and improve readability/modularity without changing hardware/OS behavior.

- **6.2a — OS Constant Consolidation:**
  - Audit `mr4src/act4/os/*.a4` and `mr4src/act4/apps/*.a4` for hardcoded syscall IDs, MMIO addresses, buffer sizes, and exit codes; move shared OS constants into `sys.a4`.
- **6.2b — HDL / Python / Build Hygiene:**
  - Audit targeted `hdl/mr4/lib/*.dart` and `tools/*.py` modules for magic numbers, dead locals, and missing function-level comments.
  - Clear low-hanging `make analyze` warnings (currently 41 pre-existing warnings/infos across `hdl/mr4/`).
  - Fix the pre-existing `test/fpu16_accelerator_test.dart` failure (`_f16_min` undefined symbol in `mr4asm`).

**Exit Criteria:** Zero new regressions across `make apps`, `make test-os`, `make test-act4c`, `make test-rohd`, and reduced `make analyze` warning count.

---

## Track 6.3 — Resident `ASM.PRG` / `ACT4C.PRG` Multi-Pass Refactor Study

**Goal:** Determine with real numbers whether splitting single-binary `ASM.PRG` and/or `ACT4C.PRG` into chained sub-programs (`*_1.PRG`, `*_2.PRG`, …) via `spawn` or temp files is worth the runtime cost.

- **6.3a — Current Headroom Measurement:**
  - Measure binary sizes, BSS headroom below `ASP = 0xFAFF`, symbol-table caps, and compile/assemble time on representative programs (including self-hosting workloads).
- **6.3b — Prototype & Recommendation:**
  - Quantify max gain (extra symbols / larger source files / room for new language features) vs penalty (`spawn` overhead, SD/ThinServer temp-file I/O).
  - Output a clear **Go / No-Go** recommendation before touching production compiler/assembler binaries.

**Exit Criteria:** Recorded benchmark table and Go/No-Go decision (implement only if Go).

---

## Track 6.4 — New Floating-Point Types (`FP8x2` / `FP8` & `BF16`)

**Goal:** Implement **`FP8x2` / `FP8`** (packs cleanly into a 16-bit word, mirroring `FP4x4`) and **`BF16`** (optional HW/SW for AI/ML interop). Keep **Posits** and **LNS** as brief feasibility notes / deferred research.

- **6.4a — Format & Config Design:**
  - Define exact `FP8` encoding (e.g., OCP `E4M3` / `E5M2`), `BF16` semantics, MMIO register layout (matching `Fpu16Accelerator` / `Fp4x4Accelerator` conventions), and CPU capability bits.
  - Answer the open question: **should vector and matrix sizes be configurable** (e.g., `CpuConfig` parameter + ACT4 type syntax vs fixed 4×4/2-lane)?
- **6.4b — Hardware Accelerator(s) & ACT4 Support:**
  - Implement optional `FP8x2` and `BF16` accelerator/runtime support (`enableFp8` / `enableBf16`), assembler/compiler types, and `mr4sim.py` behavioral parity.
  - Keep default ASIC/FPGA builds unaffected unless explicitly enabled.
- **6.4c — Tests & Docs:**
  - Add exhaustive/edge-case tests (`make test-fp8`, `make test-bf16` or extended `test-fp16`/`test-rohd`) and update `Documentation/SPEC.md` and `Documentation/act4_language_compiler_reference_manual.md`.

**Exit Criteria:** `mr4sim.py` ↔ ROHD parity tests green for `FP8x2`/`FP8` and `BF16`; Posit/LNS feasibility note recorded.

---

## Track 6.5 — 256-Core ASAP7 7 nm Inter-Tile & Inter-Supertile Pipelining + PDN Closure

**Goal:** Close the full 256-core 7 nm node at **≥ 2.5 GHz**, **0 DRC**, and worst-case **VDD/VSS IR drop < 5%**.

- **6.5a — Registered Skid Buffers (Both Boundaries):**
  - Reuse the 1-deep registered skid-buffer pattern from `hdl/mr4/lib/mesh_router.dart` on **both**:
    1. Inter-tile NoC links inside `Mr4Supertile4x4` (`mr4_node256.dart`), and
    2. Inter-supertile NoC links (`valid`/`type`/`src`/`dst`/`payload`/`ready`) + boot-wave outputs inside `Mr4Node256` (`mr4_node256.dart`).
  - Gate behind an opt-in flag (`--pipeline-noc-hops` or similar) in `generate_asic_node256.dart` / `Makefile` so existing tests stay unchanged.
- **6.5b — SDC & PDN Closure:**
  - Update `asic/mr4_supertile16_asap7/constraint.sdc` I/O delay constraints to account for propagated macro clock latency instead of ideal `0 ps` pads.
  - Densify `M8`/`M9` straps and bump pitch in `asic/mr4_node256_asap7/pdn_asap7.tcl` to eliminate the `27.80% / 43.21%` worst-case IR hotspots.
- **6.5c — Verify & Full 3-Level ORFS Run:**
  - Verify zero dropped/duplicated flits under backpressure via `make asic-node256-check` and `make asic-node256-verilator`.
  - Run `asap7-node256-tile-flow`, `asap7-supertile16-flow`, and `asap7-node256-flow` (~2.5 h / ~27.5 GB RAM) on the Docker host with `ASAP7_VT_MODE=mixed`.

**Exit Criteria:** Level-2 `mr4_node256_asap7` ≥ **2.5 GHz**, **0 DRC**, worst-case VDD/VSS IR drop **< 5%**.

---

## Deferred to Phase 7
- **Pano G2 port** (Ethernet, max cores, etc.) — grouped with Phase 7 low-power & sleep work.
- **Posit / LNS floating-point implementations** (beyond brief feasibility notes in Track 6.4).

## Phase 6 Exit Verification
- Keep green: `make apps`, `make test-rohd`, `make test-act4c`, `make test-fp16`, `make test-mesh2d`, `make test-os`, `make tapeout-verify`, `make hw-soak-selftest`, `make orfs-preflight`, `make asic-node256-check`.
