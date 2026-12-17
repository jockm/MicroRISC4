# MicroRISC4 Phase 5 Roadmap: Physical Speed Wall, FP4x4 / Vectors / Matrices, ThinServer Mr OS, Shell 2.0, Software Tools & ACT4 Stdlib

> **Status:** Active — **Tracks Q.1–Q.3, R (R.1–R.4), S.1–S.4 & S.6, T (T.1–T.3), U (U.1–U.3), V (V.1–V.4), W.2 & W.3 COMPLETE!** (**`648.17 MHz`** IHP 130 nm / **`316.47 MHz`** Sky130 HS / **`1.923 GHz`** 45 nm / **`3.78 / 4.55 / 5.29 GHz`** 7 nm Multi-Vt; `Fp4x4` + `VectorEngine` + `lib/mat.a4` + 16c Cannon GEMM; `ThinServer` VFS/time/console/UI/network proxy + Colorlight 8-core SDRAM; Shell 2.0; Software Tools + `MBUILD` + `ROFF`/`MAN` + 3 games; ACT4 DCE + `std_*.a4` + `for`/`switch`/`enum`/`type Alias`/`const` ROM tables + `import[COND]`/`-D`; 31-char VFAT + ThinServer LFNs & "Mr OS" naming). Remaining: **Phase 5b** (**W.1 + S.5** BootOS/`MR.OS` + Colorlight 8c SDRAM boot, **W.4** docs/`--help`/tutorial) + **Q.3a-revisit** (45 nm `>= 2.1 GHz`) + **Q.4** (256-core Node ORFS).
> **Related Documents:** [Archived/Roadmap_Phase4.md](Archived/Roadmap_Phase4.md) · [Road_to_Pocket_Supercomputer.md](Road_to_Pocket_Supercomputer.md) · [Engineering_Playbook.md](Engineering_Playbook.md) · [ThinServer](https://github.com/jockm/ThinServer) · [tapeout/README.md](../tapeout/README.md)

---

## 1. Phase 4 Verified Baseline & Key Engineering Lessons

Phase 5 begins from a silicon-, FPGA-, and self-hosting-verified Phase 4 foundation. Every Phase 5 change keeps `make apps`, `make test-rohd` (`92/92`), `make test-act4c` (`6/6`), `make test-fp16` (`5/5`), `make test-mesh2d` (`3/3`), `make test-os` (`25/25`), `make tapeout-verify`, `make hw-soak-selftest`, and `make orfs-preflight` (`15/15`) green.

### Verified Silicon Baselines (OpenROAD RTL-to-GDSII, `0` DRC, `6_final_lec` PASS)
| Process Node (PDK) | Phase 4 Best Closed Silicon | Phase 5 Realistic Ceiling | Theoretical Hard Ceiling (`SLVT` / Custom Pipeline) | Primary Physical Bottleneck |
| :--- | :---: | :---: | :---: | :--- |
| **IHP 130 nm** (`ihp-sg13g2`, 1.2 V) | **`481.46 MHz`** (`2× RM_IHPSG13` SRAM, `sramDiv=4`, `0.412 mm²`, `112 mW`) | **`550 – 620 MHz`** | **`~650 MHz`** | `EX` datapath FF sync-reset overhead + `130 nm` FO4 (`~45–55 ps`) |
| **Nangate 45 nm** (`nangate45`, 1.1 V) | **`1.566 GHz`** (`FakeRAM45`, 7-stage + BTB-16, `0.054 mm²`, `71.5 mW`) | **`2.1 – 2.5 GHz`** | **`~2.6 – 3.0 GHz`** | Single-cycle `EX` ALU (`m_data_inv_q`) + `FakeRAM45` (`~0.55 ns`) |
| **ASAP7 7 nm** (`asap7`, 0.77 V) | **`3.148 GHz`** (`FakeRAM7`, `sramDiv=2` RVT, `0.0053 mm²`, `28.7 mW`) | **`4.4 – 4.8 GHz`** (RVT) | **`5.2 – 5.8 GHz`** (`SLVT` + balanced 7/8-stage) | Clock skew/uncertainty (`~30 ps`) + FF `T_cq + T_setup` (`~45 ps`) + wire RC |
| **ASAP7 7 nm 256-Core Node** (`9.15 mm²`) | **CLOSED GDSII (`273 MB`, `0` DRC, `LEC` PASS):** `2.48 GHz` tile / `962 MHz` chip (`246 GIPS`, `2.45 W` = `100.6 GIPS/W`; `6.30 W` @ `2.48 GHz`) | **`2.5 – 3.5 GHz`** fabric (`> 640–900 GIPS`) | **`~4.5+ GHz`** (`SLVT` tiles + pipelined boundary, `> 1.1 TIPS`) | Inter-supertile boundary hops & upper-metal (`M8/M9`) clock/signal RC |

### Verified FPGA & Mr OS Baselines
- **Colorlight 5A-75B (`ECP5-25F`):** `7-stage + BTB-16` at **`126.89 MHz`** (`1,534 LUT4`); IEEE-754 `f16` FPU (`mandel_f16.a4`) at **`85.38 MHz`** (`2,105 LUT4`, `0` DSPs).
- **ULX3S-85F (`ECP5-85F`):**
  - 4-core `ulx3s-mr4os` (`64`-word NoC FIFOs, `512 B` bulk syscalls, 3 Mbaud UART): **`110.31 MHz`** (`18% LUT4`, `37% DP16KD`).
  - `4×4` 16-core 2D Mesh Mr OS: **`73.66 MHz`** (`49.5% LUT4`); `8×4` 32-core 2D Mesh: **`75.28 MHz`** (`66.1% LUT4`).
- **Mr OS & Resident Toolchain:** Unified `ACT4C.PRG` (`import "sys.a4"` + `/LIB/M4R_SYS.ASM`), `ACT4CSH.PRG --compile` Gen-2 bit-exact self-hosting (`149,532 B`), `xi` keystroke redraw **`1.2–1.6 ms`** @ 50 MHz, 33 KB `.PRG` load **`171.7 ms`** @ 50 MHz, `145×` C99 interactive simulator, `tapeout/` signoff kit, and `tools/hw_soak.py`.

### Hard-Won Phase 4 Engineering Lessons Carried Forward
1. **Decoupled SRAM (`sramDiv >= 2`) + Flop L0 Buffer works across all nodes:** It turned 130 nm from `199.7 → 481.5 MHz` (`2.41×`) and eliminated `u_sram` from the 7 nm critical path while actually *reducing* 7 nm power (`33.4 → 28.7 mW`).
2. **Datapath FFs must avoid unnecessary synchronous resets:** Removing stray sync resets lets Yosys emit minimal `$_DFF_P_` cells with lower `T_setup` and smaller area.
3. **Hierarchical ORFS on large 7 nm dies (`> 600M` sites):** Top-level dies must explicitly unlock upper routing layers (`M8/M9`) via `FASTROUTE_TCL` + `PRE_GLOBAL_ROUTE_TCL`, skip redundant `check_placement` (`SKIP_ANTENNA_REPAIR=1` on PDKs without antenna diodes), and size PDN trunks cleanly to keep peak memory under workstation RAM limits.
4. **64K-word worker RAM rewards disciplined memory budgets:** Selective dead-code elimination, `const` data placement, and sector-aligned `512 B` I/O buffers are essential as Mr OS apps and libraries grow.

---

## 2. Phase 5 Execution Order & Detailed Tracks

> **Recommended Order:** **Track Q → Track R → Track S → Track T → Track U → Track V → Track W (Phase 5b)** *(or interleave hardware Tracks Q/R with OS/toolchain Tracks S/T/U/V/W in small, independently verifiable bites).*

---

### Track Q: Pushing the Physical Silicon Speed Wall
*Goal: Stop settling for the bottom of our frequency bands — systematically close every microarchitectural & physical gap to reach the upper edge of the Section 5 ceilings across 130 nm, 45 nm, and 7 nm (all `0` DRC, `6_final_lec` PASS).*

- [x] **Q.1 Datapath FF Cleanup, Balanced `EX1` / `EX2` Superpipeline & Pipelined L0 Fetch (`70b9edb`..`0917a6f`)**
  - [x] **Q.1a Zero-IPC-Loss Datapath FF Sync-Reset Pruning & Boot ROM Page Decode (`70b9edb`):** Pruned `435` unnecessary sync-reset datapath FFs (`1,067 → 632`, reset-free FFs `120 → 543`), added parallel `pSumInv` in `KoggeStoneAdder16`, and replaced 12-gate Boot ROM comparators with 3-bit page decode (`asap7` `mr4_asic_fakeram`: **`3,152.31 MHz`**, power cut **`28.7 → 25.2 mW` `-12.2%`**, `0` DRC, `6_final_lec` PASS).
  - [x] **Q.1b Optional 8-Stage Balanced `EX1` / `EX2` Superpipeline (`0ea2f35`):** Split 16-bit Kogge-Stone into `KoggeStoneHalf1` (`EX1`) + `KoggeStoneHalf2` (`EX2`) under `ASIC_PIPELINE_DEPTH=8`, added late-select `ramPortAStall` + single-comparator `l0Tag`, verified `pipeline8_test.dart` (2/2 PASS) + 4-state dirty-SRAM sims (2/2 PASS) + closed ORFS (`ihp-sg13g2`: `457.5 MHz`, `asap7`: `3.094 GHz`, `0` DRC, `6_final_lec` PASS) — **100% cleared the `EX` adder off the critical path on BOTH 130 nm and 7 nm**, exposing the combinational `port_a_addr → L0 tag → ramPortAStall/aGrant` loop as the sole remaining wall.
  - [x] **Q.1c Pipelined L0 Tag-Hit Replay & Unconditional `a_rdata_q1` (`bfc173f`):** Registered `l0_busy_q` / `a_miss_replay_q` / `a_miss_addr_q` (pure-FF `port_a_stall`) and removed `If(aGrant)` from `a_rdata_q1`. Verified 5/5 ROHD + 4-state dirty-SRAM sims + closed ORFS (`0` DRC, `6_final_lec` PASS):
    - **IHP 130 nm hard SRAM (`8-stage, sramDiv=4`):** **`524.99 MHz`** (`1.90 ns`, `129 mW`, `0.424 mm²` — **shattered 500 MHz barrier on real 130 nm hard SRAM!**)
    - **ASAP7 7 nm RVT (`8-stage, sramDiv=2`):** **`3,387.23 MHz` (`3.387 GHz`)** (`295.23 ps`, `33.3 mW`, `0.0054 mm²`, **`+239 MHz`**!)
    - Both chips now have `EX1`/`EX2`, `BTB`, and `L0` 100% off the critical path — the #1 path on BOTH nodes shifted into the 512-word combinational `AsicBootRom`!
  - [x] **Q.1d 2-Stage Banked Pipelined `AsicBootRom` Port A (`ff91ec8`):** Split `AsicBootRom` Port A across 8× 64-word sub-banks (Stage 1) → 8:1 mux (Stage 2) with unconditional `port_a_rdata` capture (`ihp-sg13g2` `lat=2`: **`549.88 MHz`** `1.82 ns`, `asap7`: `3.377 GHz`, `0` DRC, `6_final_lec` PASS — **100% cleared `AsicBootRom` Port A off both critical paths!**).
  - [x] **Q.1e Move 8-Stage Branch Resolution from `EX1` → `EX2` (`bea4ece`):** Moved `effLZero`, `exActualTaken`, `exTargetMismatch`, and `exRedirectTarget` from `EX1` into `EX2` (from pure FFs `ex2_eff_l_q`/`ex2_eff_r_q`, **0 extra cycles**, `-2` FFs). Closed ORFS (`0` DRC, `6_final_lec` PASS):
    - **IHP 130 nm hard SRAM (`8-stage, sramDiv=4, lat=2`):** **`557.57 MHz`** (`1.79 ns`, `138 mW`, `0.431 mm²` — **crossed the 550 MHz target on real 130 nm hard SRAM!**; #1 path shifted to unbanked `AsicBootRom` Port B `b_raw[0]`).
    - **ASAP7 7 nm RVT (`8-stage, sramDiv=2, lat=2`):** **`3,610.71 MHz` (`3.61 GHz`)** (`276.95 ps`, `38.4 mW`, `0.00545 mm²`, **`+233 MHz`!**; #1 path shifted to `m_is_store_q → iq_therm_q[7]`).
  - [x] **Q.1f Banked `AsicBootRom` Port B + 4-Gate `exHold → iq_therm_q` Collapse (`bcb09c6`):** Banked `AsicBootRom` Port B across 8× 64-word sub-banks, pre-registered `ex2_is_mem_op_q`/`m_is_mem_op_q`, pre-folded `exValidQ` into `exRegMaskQ`/`exNeedsMemIdleQ`, and pre-selected `iqThermQ`/`iqRdPtrQ` directly on late `exHold`. Closed ORFS (`0` DRC, `6_final_lec` PASS):
    - **IHP 130 nm hard SRAM (`8-stage, sramDiv=4, lat=2`):** **`602.32 MHz`** (`1.66 ns`, `145 mW`, `0.432 mm²` — **SMASHED THE 600 MHz BARRIER ON REAL 130 nm HARD SRAM! `+121 MHz` over Phase 4!**; #1 path shifted to `port_a_addr → a_miss_addr_q`).
    - **ASAP7 7 nm RVT (`8-stage, sramDiv=2, lat=2`):** Cleared `m_is_store_q → iq_therm_q` 100% off the critical path; #1 path shifted to `port_a_addr → a_rdata_q1` (`302 ps` under overconstrained `200 ps` target).
  - [x] **Q.1g 2-Stage 4-Bank Pipelined L0 Data RAM + Pure-FF `a_miss_addr_q` Enable (`d38949c`):** Split L0 data read across 4× 4-word sub-banks (Stage 1) → 4:1 mux (Stage 2) for `lat=2` and gated `a_miss_addr_q` by pure FF `~l0BusyQ`. Closed ORFS (`0` DRC, `6_final_lec` PASS):
    - **IHP 130 nm hard SRAM (`8-stage, sramDiv=4, lat=2`):** **`604.72 MHz`** (`1.65 ns`, `152 mW`, `0.439 mm²` — new 130 nm record!).
    - **ASAP7 7 nm RVT (`8-stage, sramDiv=2, lat=2`):** `3.346 GHz` (`35.8 mW`, `0.00542 mm²`) — isolated **`port_a_addr → l0_busy_q`** as the **exact same sole #1 critical path on BOTH 130 nm AND 7 nm!**
  - [x] **Q.1h 2-Stage Banked Pipelined L0 Tag Check (`1e27510`):** Split L0 tag/valid lookup across 4 (or 2) sub-banks in Stage 1 → tag compare + `aNewMiss` in Stage 2 (pure FFs → `l0_busy_q` & `a_miss_replay_q`, **0 extra cycles on L0 hit**). Closed ORFS (`0` DRC, `6_final_lec` PASS):
    - **ASAP7 7 nm RVT (`8-stage, sramDiv=2, lat=2`):** **`3,780.47 MHz` (`3.78 GHz`!)** (`264.52 ps`, **`+434 MHz`!**, `TNS -13,009`, `35.7 mW`, `0.00542 mm²`) — **100% cleared `port_a_addr` / `AsicBootRom` / `L0` off BOTH nodes!**
    - **IHP 130 nm hard SRAM (`8-stage, sramDiv=4, lat=2`):** `587.43 MHz` (`1.70 ns`, `154 mW`, `0.439 mm²`; `Q.1g` peak **`604.72 MHz`**; #1 path shifted to `ex2_dest_mask_q[2] → ex_fwd_r_q`).
  - [x] **Q.1i Move 8-Stage `exFastData` (Shift/Rot/Bitwise/Push8) from `EX1` → `EX2` (`0917a6f`):** Moved `exFastData` into `EX2` from pure FFs (`0` extra cycles). Closed ORFS (`ihp-sg13g2`: `591.75 MHz`, `asap7` RVT: `3.674 GHz`, `0` DRC, `6_final_lec` PASS) — **100% cleared EVERY datapath (`EX1`, `EX2`, `BTB`, `BootROM`, `L0`) on both nodes**, leaving only the fundamental 8-stage `ex2_dest_mask_q → exHold` stall floor (`~605 MHz` @ 130 nm, `~3.78 GHz` @ 7 nm RVT).
- [x] **Q.2 130 nm Hard-SRAM Speed Frontier (`550 – 620+ MHz`)**
  - [x] **Q.2a IHP 130 nm (`ihp-sg13g2`, `2× RM_IHPSG13_1P_1024x16`, `sramDiv=4`):** Closed at **`648.17 MHz`** (`1.54 ns`, `WNS -0.09 ns`, `TNS -4.12`, `154 mW`, `0.020 mW` leak, `0.434 mm²`, `0` DRC, `6_final_lec` PASS — **`+166.7 MHz` / `+34.6%`** over Phase 4's `481.46 MHz` and **`3.25×`** over raw `199.7 MHz` SRAM, hitting our `~650 MHz` theoretical hard ceiling via `b031dac` one-hot `EX2` fast-ALU!).
  - [x] **Q.2b SkyWater 130 nm High-Speed (`sky130hs`, 1.8 V, OpenRAM `1RW+1R`):** Closed at **`316.47 MHz`** (`3.16 ns`, `WNS 0.00`, `TNS 0.00`, `+1.03 ns` positive slack, `57.0 mW`, `0.418 mm²`, `0` DRC, `6_final_lec` PASS — CPU logic outruns the OpenRAM macro!).
- [x] **Q.3 45 nm (`1.92 GHz`) & 7 nm Multi-Vt (`3.78 / 4.55 / 5.29 GHz`) Push (`0` DRC, `6_final_lec` PASS)**
  - [x] **Q.3a Nangate 45 nm (`nangate45`, `2× fakeram45_1024x32`, `sramDiv=2` + 8-stage):** Closed at **`1,922.77 MHz`** (`1.923 GHz`, **`+357 MHz` / `+22.8%`** vs Phase 4's `1.566 GHz`, `78.2 mW`, `0.0596 mm²`, `0` DRC, `6_final_lec` PASS).
    - [ ] **Q.3a-revisit (Before Phase 5 Closes):** Re-run `nangate45` with `b031dac` (`exLoadHazQ` + one-hot `EX2` + `TNS_END_PERCENT=100`, plus `sramDiv=3` / placement tuning if needed) to clear our **`2.1–2.5 GHz`** realistic 45 nm target!
  - [x] **Q.3c Pre-Computed 1-Bit `exLoadHazQ` RAW Hazard + `TNS_END_PERCENT=100` (`b7c27cd`, `799f62b`):** Moved the 3-way mask OR + 4-bit AND-OR compare one cycle earlier into `RF`/`EX1` (collapsing `exHold` to 3 gates from pure FFs, **0 extra cycles**, clearing `exHold` 100% off the critical path on ALL 3 nodes!) and fixed `sram_clk` SDC permanently (`*sram_clk_q*/{Q,QN}` with zero `dont_touch`). Closed ORFS (`0` DRC, `6_final_lec` PASS):
    - **IHP 130 nm hard SRAM:** **`619.03 MHz`** (`1.62 ns`, `153 mW` — **+137.6 MHz over Phase 4!**)
    - **ASAP7 7 nm Full `SLVT` (`sramDiv=2`):** **`5,143.91 MHz` (`5.144 GHz`)** (`194.40 ps`, `59.5 mW`, `0.269 mW` leak, `0.00539 mm²`).
  - [x] **Q.3b ASAP7 7 nm `sramDiv=3` Multi-Vt Power/Leakage/Speed Curve (`0` DRC, `6_final_lec` PASS):**
    - **`RVT` (`sramDiv=2`):** **`3,780.47 MHz` (`3.780 GHz`)**, `264.52 ps`, `35.7 mW` total (`0.130 mW` leak = `0.36%`), `5,417 µm²`.
    - **`Mixed-Vt` (`RVT+LVT+SLVT`, `sramDiv=3`):** **`4,552.12 MHz` (`4.552 GHz`)**, `219.68 ps`, `49.4 mW` total (`0.209 mW` leak = `0.42%`), `5,464 µm²` (`+20.4%` Fmax; critical path moved out to top port `debug_pc[7]`).
    - **`Full SLVT` (`sramDiv=3`):** **`5,288.36 MHz` (`5.288 GHz`!!)**, `189.09 ps`, `62.7 mW` total (`0.278 mW` leak = `0.44%`), `5,442 µm²` (**`+68.0%`** vs Phase 4's `3.148 GHz` — right inside our `5.2–5.8 GHz` theoretical hard ceiling!).
- [ ] **Q.4 Multi-GHz 2D Mesh & 256-Core Node Timing Closure**
  - Apply Q.1–Q.3 improvements (`8-stage`, `sramDiv=3`, multi-Vt, `TNS_END_PERCENT=100`) + pipelined inter-supertile boundary hops and balanced top-level CTS to close 7 nm `mr4_supertile_4x4` and `mr4_node256_top` at **`>= 2.5 – 3.5 GHz`** (targeting **`> 1.0 TIPS`** aggregate on a single 256-core MR4 Node!).
  - **Overnight Docker ORFS Run Commands** *(run from repo root; preflight + all 3 hierarchical levels sequentially + final metric reports — note: current `generate_asic_node256.dart` still uses Phase 4's 4-stage `sram1p` tile until Q.4 RTL/config updates are landed)*:
    ```bash
    # Optional on Windows if Docker Desktop is stopped:
    # docker desktop start

    # 1. Generate RTL, run Yosys structural check, and validate ORFS configs
    make asic-node256-check

    # 2. Run all 3 hierarchical ASAP7 7 nm ORFS stages sequentially (Level-0 tile -> Level-1 4x4 supertile -> Level-2 256-core node)
    make asap7-node256-tile-flow \
      && make asap7-supertile16-flow \
      && make asap7-node256-flow

    # 3. Summarize timing, power, area, and DRC for all 3 levels
    make orfs-report ASIC_PLATFORM=asap7 ASIC_DESIGN=mr4_node256_tile_asap7
    make orfs-report ASIC_PLATFORM=asap7 ASIC_DESIGN=mr4_supertile16_asap7
    make orfs-report ASIC_PLATFORM=asap7 ASIC_DESIGN=mr4_node256_asap7
    ```

    Results:

    ```
    ########## IR report #################
    Net              : VDD
    Corner           : default
    Total power      : 7.91e-03 W
    Supply voltage   : 7.70e-01 V
    Worstcase voltage: 6.84e-01 V
    Average voltage  : 7.66e-01 V
    Average IR drop  : 4.31e-03 V
    Worstcase IR drop: 8.59e-02 V
    Percentage drop  : 11.16 %
    ######################################
    [INFO PSM-0040] All shapes on net VSS are connected.
    ########## IR report #################
    Net              : VSS
    Corner           : default
    Total power      : 7.91e-03 W
    Supply voltage   : 0.00e+00 V
    Worstcase voltage: 2.22e-01 V
    Average voltage  : 3.56e-03 V
    Average IR drop  : 3.56e-03 V
    Worstcase IR drop: 2.22e-01 V
    Percentage drop  : 28.77 %
    ######################################
    Cell type report:                         Count         Area
      Macro                                      16   8320000.00
      Fill cell                             1764163    522955.99
      Tap cell                               167660      4888.97
      Tie cell                                 2863       125.23
      Clock buffer                              259        82.04
      Timing Repair Buffer                       86         9.07
      Inverter                                    2         0.26
      Sequential cell                             2         0.58
      Total                                 1935051   8848062.14
    Report metrics stage 6, finish...

    ==========================================================================
    finish report_design_area
    --------------------------------------------------------------------------
    Design area 8325106 um^2 93% utilization.
    Elapsed time: 17:46.74[h:]min:sec. CPU time: user 889.49 sys 122.01 (94%). Peak memory: 28058924KB.
    Log                    Ext     Elapsed      CPU     CPU/ Peak Mem sha1sum
                                        s        s  Elapsed       MB [0:10)
    6_report                             3        3     0.91       64 N/A
    [MR4_NODE256_ASAP7] ST_LEF=/work/mr4/build/asic/orfs/results/asap7/mr4_supertile16_asap7/base/mr4_supertile_4x4.lef ST_LIB=/work/mr4/build/asic/orfs/results/asap7/mr4_supertile16_asap7/base/mr4_supertile_4x4_typ.lib
    /opt/orfs-python/bin/python3 /OpenROAD-flow-scripts/flow/scripts/run_command.py --log /work/mr4/build/asic/orfs/logs/asap7/mr4_node256_asap7/base/6_1_merge.log --tee -- \
            /opt/orfs-python/bin/python3 /OpenROAD-flow-scripts/flow/util/def2stream.py \
            --design-name=mr4_node256_top \
            --in-def=/work/mr4/build/asic/orfs/results/asap7/mr4_node256_asap7/base/6_final.def \
            --in-files="/OpenROAD-flow-scripts/flow/platforms/asap7/gds/asap7sc7p5t_28_R_220121a.gds /work/mr4/build/asic/orfs/results/asap7/mr4_supertile16_asap7/base/6_final.gds " \
            --seal-file="" \
            --out-file=/work/mr4/build/asic/orfs/results/asap7/mr4_node256_asap7/base/6_1_merged.gds \
            --tech-file=/work/mr4/build/asic/orfs/objects/asap7/mr4_node256_asap7/base/klayout.lyt \
            --layer-map=
    Warning: DEF UNITS does not match reader DBU (DEF UNITS is 1000 and corresponds to a DBU of 0.001, but reader DBU is set to 0.00025) (line=5, cell=, file=6_final.def)
    [INFO] Reporting cells prior to loading DEF ...
            /OpenROAD-flow-scripts/flow/platforms/asap7/gds/asap7sc7p5t_28_R_220121a.gds
            /work/mr4/build/asic/orfs/results/asap7/mr4_supertile16_asap7/base/6_final.gds
    [INFO] GDS_ALLOW_EMPTY=fakeram.*
    [WARNING] LEF Cell 'fakeram7_2048x39' ignored. Matches GDS_ALLOW_EMPTY.
    [INFO] No orphan cells in the final layout
    Elapsed time: 0:23.97[h:]min:sec. CPU time: user 14.34 sys 2.82 (71%). Peak memory: 2036984KB.
    cp /work/mr4/build/asic/orfs/results/asap7/mr4_node256_asap7/base/6_1_merged.gds /work/mr4/build/asic/orfs/results/asap7/mr4_node256_asap7/base/6_final.gds
    [MR4_NODE256_ASAP7] ST_LEF=/work/mr4/build/asic/orfs/results/asap7/mr4_supertile16_asap7/base/mr4_supertile_4x4.lef ST_LIB=/work/mr4/build/asic/orfs/results/asap7/mr4_supertile16_asap7/base/mr4_supertile_4x4_typ.lib
    /work/mr4/build/asic/orfs/logs/asap7/mr4_node256_asap7/base
    Log                    Ext     Elapsed      CPU     CPU/ Peak Mem sha1sum
                                        s        s  Elapsed       MB [0:10)
    1_1_yosys_canonicalize .rtlil        0        1     0.91       84 de7d30ef91
    1_2_yosys              .v            1        2     0.93      154 38a17b8954
    1_2_yosys              .sdc                                       b1a2a87352
    1_synth                .odb          0        1     0.71      178 9f21a36615
    1_synth                .sdc                                       8514fd140b
    2_1_floorplan          .odb          1        2     1.22      219 098fa4619c
    2_1_floorplan          .sdc                                       8514fd140b
    2_2_floorplan_macro    .odb          8        9     1.06     2523 55c23da98d
    2_2_floorplan_macro    .sdc                                       8514fd140b
    2_3_floorplan_tapcell  .odb          1        1     0.72      280 e73ecf43ae
    2_3_floorplan_tapcell  .sdc                                       8514fd140b
    2_4_floorplan_pdn      .odb        773      244     0.31    27448 e30821fb3b
    2_4_floorplan_pdn      .sdc                                       8514fd140b
    3_1_place_gp_skip_io   .odb         19       24     1.22     2889 99b5d81016
    3_1_place_gp_skip_io   .sdc                                       8514fd140b
    3_2_place_iop          .odb          3        2     0.69      354 ae6f8bb87f
    3_2_place_iop          .sdc                                       8514fd140b
    3_3_place_gp           .odb        122      134     1.09    21029 4d5284967e
    3_3_place_gp           .sdc                                       8514fd140b
    3_4_place_resized      .odb          5        7     1.15      485 8a89ad3f21
    3_4_place_resized      .sdc                                       8514fd140b
    3_5_place_dp           .odb       2229      543     0.24    27460 bd47ff1edf
    3_5_place_dp           .sdc                                       8514fd140b
    4_1_cts                .odb          3        3     0.98       69 4d865a9119
    4_1_cts                .sdc                                       c68a514075
    4_rsz_lec                            3        3     0.98       69 N/A
    5_1_grt                .odb       1655     1655     1.00    10741 12df27dcee
    5_1_grt                .sdc                                       c68a514075
    5_2_route              .odb       1555    16211    10.42    26959 0e98b2b5ff
    5_2_route              .sdc                                       c68a514075
    5_3_fillcell           .odb       1992      426     0.21    27452 9b13001cff
    5_3_fillcell           .sdc                                       c68a514075
    6_1_fill               .odb         41       10     0.24     3111 9b13001cff
    6_1_fill               .sdc                                       c68a514075
    6_1_merge                           23       17     0.72     1989 N/A
    6_final_lec            .v            3        3     0.91       64 42fdc72060
    6_report                             3        3     0.91       64 N/A
    write_binary_libs                    0        0     0.64       84 N/A
    Total                             8434    19294     2.28    27460
    make: Leaving directory '/OpenROAD-flow-scripts/flow'

    jock@JOCK-ZEN MINGW64 /d/Projects/MicroRISC4 (main)
    $

    jock@JOCK-ZEN MINGW64 /d/Projects/MicroRISC4 (main)
    $ make orfs-report ASIC_PLATFORM=asap7 ASIC_DESIGN=mr4_node256_tile_asap7
    make orfs-report ASIC_PLATFORM=asap7 ASIC_DESIGN=mr4_supertile16_asap7
    make orfs-report ASIC_PLATFORM=asap7 ASIC_DESIGN=mr4_node256_asap7
    === ORFS Report: asap7/mr4_node256_tile_asap7 ===
      Worstcase voltage: 7.64e-01 V
      Average IR drop  : 2.38e-04 V
      Worstcase voltage: 6.34e-03 V
      Average IR drop  : 2.37e-04 V
      Total                                 72838   17748.07
      Design area 5303 um^2 29% utilization.
      finish report_tns
      tns max 0.00
      finish report_wns
      wns max 0.00
      worst slack max 0.42
      core_clk period_min = 399.58 fmax = 2502.60
      Total                  2.06e-02   4.60e-03   1.30e-04   2.53e-02 100.0%
      [INFO DRT-0199]   Number of violations = 0.
    === ORFS Report: asap7/mr4_supertile16_asap7 ===
      Worstcase voltage: 7.54e-01 V
      Average IR drop  : 5.62e-05 V
      Worstcase voltage: 1.79e-02 V
      Average IR drop  : 5.33e-05 V
      Total                                 520881   475090.55
      Design area 331606 um^2 67% utilization.
      finish report_tns
      tns max -288594.81
      finish report_wns
      wns max -499.03
      worst slack max -499.03
      core_clk period_min = 999.03 fmax = 1000.97
      Total                  1.64e-03   1.61e-03   2.02e-07   3.25e-03 100.0%
      [INFO DRT-0199]   Number of violations = 0.
    === ORFS Report: asap7/mr4_node256_asap7 ===
      Worstcase voltage: 6.84e-01 V
      Average IR drop  : 4.31e-03 V
      Worstcase voltage: 2.22e-01 V
      Average IR drop  : 3.56e-03 V
      Total                                 1935051   8848062.14
      Design area 8325106 um^2 93% utilization.
      finish report_tns
      tns max -417532.59
      finish report_wns
      wns max -801.67
      worst slack max -801.67
      core_clk period_min = 1301.67 fmax = 768.24
      Total                  5.04e-03   2.88e-03   9.51e-08   7.91e-03 100.0%
      [INFO DRT-0199]   Number of violations = 0.

    jock@JOCK-ZEN MINGW64 /d/Projects/MicroRISC4 (main)
    $ 
    ```

---

### Track R: `FP4x4` Micro-Floating-Point, Vectors & Matrix Support
*Goal: Extend MicroRISC4's arithmetic beyond IEEE-754 `f16` with ultra-compact 4-bit floating point packed 4-per-word (`fp4x4`, with scalar `fp4` as a 1-lane special case) — unlocking 4× SIMD compute density per 16-bit word, optional vector extensions, and native `4×4` / tiled matrix operations (a tiny tensor-core tile per core, scaling across 2D meshes).*

- [x] **R.1 `fp4` / `fp4x4` Format Specification & Hardware Accelerator (`CPU_CAPS.b11 = 0x0800`)**
  - [x] **R.1a OCP MXFP4 (E2M1) Hardware Accelerator & Exhaustive ROHD Verification (`a39794b`):**
    - Locked standard **OCP MXFP4 E2M1** (`{s[3], e[2:1], m[0]}`, finite saturating `0, ±0.5, ±1, ±1.5, ±2, ±3, ±4, ±6`, exact RNE, no NaN/Inf; scalar `fp4` = lane 0 in `[3:0]` with `[15:4] = 0`).
    - Implemented `Fp4x4Accelerator` (`hdl/mr4/lib/fp4x4_accelerator.dart`, MMIO `0x0038–0x003C`, `CPU_CAPS.b11 = 0x0800` since `b5` is already `capSpi`, wired into `CpuCore`, `AsicTop`, `Cl5Top`, `Ulx3sTop`, `Mr4Tile`, `Mr4MeshTile`, and `--enable-fp4` generators):
      - 1-cycle 4-lane packed `fp4x4` `ADD`, `SUB`, `MUL`, `MIN`, `MAX`, `ABS`, `NEG`, `F16_TO_FP4`, `FP4_TO_F16`, `PACK_F16`, `EXTRACT`,
      - 1-cycle **lossless 4-lane fused dot-product `DOT(A, B) -> f16`** (exact in quarter-integers `[-576, +576]`, zero rounding error!),
      - 2-cycle pipelined **IEEE-754 RNE `DOT_ACC` (`FP4_ACC += DOT(A, B)`)** supporting 1-op/cycle back-to-back throughput and operand preload overlap.
    - Verified `fp4x4_accelerator_test.dart` (exhaustive 256-pair `16×16` 4-lane verification + exact RNE boundary sweep + `DOT`/`DOT_ACC` specials + 4-stage & 8-stage `CpuCore` live MMIO execution) and Yosys ECP5 synthesis (**`1,112 LUT4`**, `80 TRELLIS_FF`, **`0` DSPs**, `0` latches/warnings).
  - [x] **R.1b Bit-Exact Software Library, Simulators & Co-Sim (`make test-fp4`):**
    - Added `lib/fp4.a4` (HW MMIO helper library) and self-contained bit-exact `lib/fp4_soft.a4` (zero BSS, zero external deps).
    - Added `--enable-fp4` (`CPU_CAPS.b11`, MMIO `0x0038–0x003C`) to both `tools/mr4sim.py` and native C99 `tools/mr4sim_fast.c` (`tools/mr4sim_accel.py`).
    - Added `tools/test_fp4.py` + `make test-fp4` verifying 441-word exhaustive bit-exact parity across **Oracle == Python sim == C99 sim == `lib/fp4_soft.a4` == ROHD RTL** (`71,933` cyc HW vs `1,450,000` cyc SW = **`20.2×` HW speedup**).
- [x] **R.2 First-Class `fp4` & `fp4x4` Language Support in ACT4**
  - [x] **R.2a Native `fp4` & `fp4x4` Types, Literals, Intrinsics & `--hw-fp4` in `tools/act4c.py` + `ACT4C.PRG` Type Support (`fcb4e59`):**
    - Added first-class `fp4` and `fp4x4` primitive 16-bit types (`sizeof == 1`, pointers, arrays, structs, `const`, global array initializers) to `tools/act4c.py` (plus `f16`/`fp4`/`fp4x4` type keywords in resident `mr4src/act4/apps/act4c.a4`).
    - Added compile-time folded & runtime `fp4(x)` / `fp4x4(a, b, c, d)` / `fp4x4(splat)` constructors, `+ - *` & unary `-` & `+= -= *=` operators, and built-in intrinsics (`fp4x4_dot`, `fp4x4_dot_acc`, `fp4x4_min/max/abs/neg`, `fp4x4_lane/extract`, `fp4x4_pack`, `fp4x4_splat`, `f16_to_fp4`, `fp4_to_f16` 1- or 2-arg, `fp4*_bits`/`from_bits`).
    - Added `--hw-fp4` flag with `_act4_require_hw_fp4` (`CPU_CAPS.b11`) startup guard and automatic `lib/fp4_soft.a4` fallback when `--hw-fp4` is not set.
    - Verified `make test-fp4` (`6/6` PASS — 20/20 language torture bit-exact across HW `-O1` `2,646` cyc vs `-O0` `3,330` cyc vs SW `47,681` cyc = **`18.0×` HW speedup**, plus guard & missing-backend checks), `make test-act4c` (`6/6`), `make test-act4c-opt` (`2/2`), and `make apps`.
  - [x] **R.2b Multi-Core Quantized 4-Bit Tiny MLP Showcase Demo (`mr4src/act4/apps/mlp_fp4.a4`):**
    - Built a 4-sample mini-batch **`16 → 16 → 4` 2-layer quantized MLP** (`1,280` MACs, ReLU, argmax, `80` words of `fp4x4` weights vs `320` words in `f16` = **`4.0×` weight compression!**) running seamlessly on 1 core, 4-core Ring, and 16-core `4×4` 2D Mesh via atomic self-identifying CSP packets (and zero-HW software fallback).
    - Verified `make test-fp4` (`7/7` PASS): `CLASSES=[0, 1, 2, 3]` bit-exact across `1c`, `4c`, `16c`, and `lib/fp4_soft.a4`: **`102,042` cyc (1c `fp4x4`)** vs **`381,654` cyc (1c `f16`)** = **`3.74×` single-core speedup** (`14.8×` vs SW), scaling to **`77,900` cyc (4c)** and **`72,368` cyc (16c `4×4` Mesh)** = **`5.3×` faster than 1c `f16`** (`20.9×` vs SW).
- [x] **R.3 Optional Vector Extensions for `f16` & `fp4x4` *(Chosen: Option B+C — SRAM-Streaming Vector Engine DMA + ACT4 API)***
  - [x] **R.3a Hardware `VectorEngine` SRAM-Streaming DMA (`CPU_CAPS.b12 = 0x1000`, MMIO `0x0040–0x0047`, `c1cca16`):**
    - Implemented `VectorEngine` (`hdl/mr4/lib/vector_engine.dart`, off by default, wired into `CpuCore`, `AsicTop`, `Cl5Top`, `Ulx3sTop`, `Mr4Tile`, `Mr4MeshTile`, and `--enable-vec` generators) sharing verified E2M1/`f16` primitives from `Fp4x4Accelerator` plus an exact IEEE-754 RNE `f16` multiplier.
    - All **16 streaming opcodes (`0x0..0xF`)**: `fp4x4` `ADD/SUB/MUL/MIN/MAX/SCALE/DOT/RELU` + `f16` `ADD/SUB/MUL/SCALE/DOT/RELU` + `F16_QUANT_FP4` + `FP4_DEQUANT_F16`, with arbitrary A/B/DST strides (`VEC_STRIDE`, `VEC_DST_STRIDE`, `0` = broadcast) feeding directly into Track R.4 Matrix/GEMM.
    - Pure-FF collision-free Port B DMA arbitration (`dmaGrant` yields to CPU SRAM accesses while streaming at full speed during MMIO polls) verified in `vector_engine_test.dart` (`2/2` PASS: all 16 ops + strides + `f16` RNE specials + 25% adversarial random backpressure + live 4-stage & 8-stage `CpuCore` concurrent SRAM execution) and Yosys ECP5 synthesis (**`2,541 LUT4`**, `268 TRELLIS_FF`, `1 MULT18X18D`, `0` warnings/latches).
  - [x] **R.3b Simulators, ACT4 Vector Library & Co-Sim Benchmark (`make test-vec`):**
    - Added `--enable-vec` (`CAP_VEC = 0x1000`, MMIO `0x0040–0x0047`) to both `tools/mr4sim.py` and native C99 `tools/mr4sim_fast.c` (`tools/mr4sim_accel.py`).
    - Added `lib/vec.a4` (lean HW `VectorEngine` API + stride controls) and `lib/vec_soft.a4` (bit-exact software mirror for all 16 ops + arbitrary strides).
    - Verified `make test-vec` (`4/4` PASS): 57/57 words bit-exact across **Python == C99 == `lib/vec_soft.a4` == ROHD RTL**, and 256-MAC dot benchmark: **`~417` HW cyc** (`VectorEngine` DMA) vs **`14,849` cyc** (`Fp4x4` CPU loop = **`35.6×` faster!**) vs **`332,245` cyc** (pure SW = **`797×` faster!**).
- [x] **R.4 Matrix Support (`f16` & `fp4x4` Micro-Tensor-Core Tiles + Multi-Core 2D-Mesh GEMM)**
  - Implemented `lib/mat.a4` (hardware `VectorEngine` DMA-accelerated with hoisted MMIO loops) and `lib/mat_soft.a4` (bit-exact software mirror):
    - `4×4` packed `fp4x4` micro-tensor-core tiles (**4 words per `4×4` tile!**): `mat4_fp4_transpose`, `mat4_fp4_mul_f16`, `mat4_fp4_mul_acc_f16`, `mat4_fp4_mul_fp4`.
    - General matrices: `mat_fp4_gemv`, `mat_fp4_gemm`, `mat_f16_to_fp4x4`, `mat_fp4x4_to_f16`, `mat_f16_add`, `mat_f16_scale`, zero-copy hardware-strided `mat_f16_transpose`, `mat_f16_gemv`, and zero-transpose hardware-strided `mat_f16_gemm`.
  - Built live **16-Core `4×4` 2D-Mesh Distributed Cannon GEMM** (`mr4src/act4/apps/gemm_fp4.a4`, `16×16 × 16×16 = 4,096` MACs, 4-word `fp4x4` tiles shifting West & North across the mesh with hardware MBOX token-ring barrier).
  - Verified `make test-mat` (`3/3` PASS): `60/60` matrix library words bit-exact (`Python == C99 == lib/mat_soft.a4`; `fp4x4` GEMM == strided `f16` GEMM; `25,055` cyc vs `542,000` cyc SW = `21.6×` speedup), **ALL `256/256` `f16` matrix outputs of 16-core Cannon GEMM bit-exact** (`Oracle == 1c == 16c Mesh`), projecting **`2.40 GOPS` (`fp4x4`) / `0.60 GFLOP/s` (`f16`)** on 16-core ULX3S-85F @ 75 MHz and **`1.54 TOPS` (`fp4x4`) / `384 GFLOP/s` (`f16`)** on a 256-core 7 nm MR4 Node @ 3.0 GHz!

---

### Track S: Mr OS `ThinServer` Integration (Colorlight 5A-75B Network Workstation)
*Goal: Turn I/O-constrained boards like the Colorlight 5A-75B (which lack spare pins for an SD card) into full Mr OS workstations over a single UART via [ThinServer](https://github.com/jockm/ThinServer) — adding remote filesystem, wall-clock time, remote console switching, and a networked UI server.*

- [x] **S.1 `ThinServer` Protocol Transport & Remote Filesystem Mount (`os_thinserver.a4`)**
  - Audited live `ThinServer` v1 protocol implementation (`src/proto/constants.rs`, `codec.rs`, `core/router.rs`, `fs/sandbox.rs`, `main.rs`) and matched native 12-byte LE headers, 16-bit word-aligned payloads, strict relative sandbox paths, and fixed 40-byte `FILE_LIST_RESP` entries byte-for-byte.
  - Defined single-UART non-ASCII framing (`0xFE 0xCA <len> <raw ThinServer UDP packet> <chk16>`) coexisting cleanly with plain 7-bit ASCII local console traffic; built shared Python codec + sandboxed `MockThinServer` (`tools/thinsrv_proto.py`) and live hardware UART↔UDP host bridge (`tools/thinsrv_bridge.py`).
  - Implemented `mr4src/act4/os/os_thinserver.a4`, `os_fs_types.a4`, `os_syscall.a4`, dual-backend `os_vfs.a4` (SD FAT32 at `/` + ThinServer at `/NET`, FDs `0..7` local / `8..15` remote, cross-backend `cp`), and lean SD-less `os_vfs_thin.a4` + `os_main_thin.a4` (`0x6E4D` = `28,237` words, fits inside Colorlight 5A-75B `32K` Core 0 BRAM; `make cl5-mr4os`), plus shell `thinsrv [connect|ping|status]`.
  - Verified **`make test-thinsrv` (`3/3` PASS)**: framing/sandbox invariants, 4-core Colorlight `os_main_thin.bin` (auto-connect, all remote VFS ops, streaming & spawning compiled `LS.PRG`/`CAT.PRG`/`PS.PRG` over single UART), and 4-core ULX3S `os_main.bin` (`0xB403` = `46,083` words, dual SD + `/NET` cross-copy & worker CWD inheritance), plus full **`make test-os` (`25/25` PASS)** and `make test-act4c` (`6/6` PASS) with zero regressions.
- [x] **S.2 Wall-Clock Time Syscalls & Local/Remote Console Switching**
  - Implemented `THINS_MSG_TIME_GET (0x50)` + 32-bit Gregorian calendar formatter (`os_print_epoch`), automatic idle `THINS_MSG_SESSION_PING (0x13)` keepalive (`thins_tick_idle()`, resetting on every legitimate transaction so 60s ThinServer leases never expire), and live `THINS_MSG_CONSOLE_ATTACH/DETACH/TX/RX (0x80..0x83)` console multiplexing (`Ctrl-\` local emergency detach) in `mr4src/act4/os/os_thinserver.a4` & `os_uart.a4`.
  - Added Trap-1 syscalls (`SYS_UPTIME 0x06`, `SYS_SLEEP_MS 0x07`, `SYS_CON_MODE 0x08`, `SYS_TIME 0x26`) in `mr4src/act4/os/os_syscall.a4` and user-space wrappers (`sys_time`, `sys_uptime`, `sys_sleep_ms`, `sys_console_mode`, `SysTime`) in `lib/sys.a4` (zero `worker_stub.asm` changes).
  - Added shell `date` (with TZ offset formatting & offline uptime fallback), `time <cmd>` (timing both built-ins and foreground `!APP` workers), `console [local|remote|status]`, and `ls -l [dir]` (mode, byte size, and ThinServer `mtime` timestamps) in `mr4src/act4/os/os_shell.a4`; sized `MAX_CORES = 4` in `os_main_thin.a4` (`0x7AB4` < `0x7AFF` ASP on Colorlight 32K BRAM).
  - Verified **`make test-thinsrv` (`5/5` PASS)** including exact `2026-02-01 18:40:00 UTC-08:00`, `ls -l`, `time !PS`, compiled worker `TIMEAPP.PRG`, live `console remote` ↔ `local` via `CONSOLE_RX`/`TX`/`ACK`, and automatic idle `SESSION_PING` keepalive, plus `test_os.py` regression checks.
- [x] **S.3 `ThinServer` UI Messaging ABI (`lib/ui.a4`) & Example UI Applications**
  - Added universal Trap-1 UI syscalls (`SYS_UI_POLL 0x09`, `SYS_UI_SEND 0x1B`, `SYS_UI_RECV 0x27`) in `mr4src/act4/os/os_thinserver.a4`, `os_syscall.a4`, and `lib/sys.a4` (zero `worker_stub.asm` changes; always sets `THINS_FLAG_ACK_REQ` on UI mutations matching `ThinServer`'s `router.rs`), while keeping Colorlight `os_main_thin.bin` cleanly below `0x7AFF` ASP (`0x7A34`, via `vfs_chunk_ptr()`, `THINS_FD_MAX = 4`, and `THINS_PKT_WORDS = 160`).
  - Created ergonomic user-space ThinServer v1 display-list library `lib/ui.a4` (`ui_ping`, `ui_tab_set`, `ui_begin_display`/`ui_add_elem`/`ui_commit_display`, `ui_upsert_elem`, `ui_update_elem`/`text`/`val`, `ui_delete_elem`, `ui_display_clear`, `ui_poll`, `ui_recv`, `UiEvent`) with app-managed `SESSION_PING` keepalive.
  - Shipped and verified 3 live UI applications in `/BIN/` (`Makefile` + `sd-img`):
    1. `UI_DEMO.PRG` (`mr4src/act4/apps/ui_demo.a4`, `6,398 B`) — interactive control panel (`LABEL`, `DIVIDER`, `GAUGE`, `SLIDER`, `TOGGLE`, `BUTTON`s, live `ELEM_UPDATE`, `UI_EVT_CLICK`/`CHANGE`/`WINDOW_CLOSE`, `ui_ping()` keepalive),
    2. `UI_MON.PRG` (`mr4src/act4/apps/ui_mon.a4`, `6,768 B`) — live multi-core CPU/process/uptime activity monitor (`sys_ps` + `sys_uptime`, active-cores `GAUGE`, per-core status rows, auto-refresh + manual `Refresh`),
    3. `UI_MAND.PRG` (`mr4src/act4/apps/ui_mand.a4`, `19,960 B`) — interactive IEEE-754 `f16` Mandelbrot zoom/pan viewer (`24×10` shaded ASCII across 10 `LABEL` rows <= 24 B << `THINS_MAX_TEXT_BYTES = 128`, `Zoom In/Out`, `Left/Right/Up/Down`, `Reset`, `Max Iter` slider, `ui_ping()`).
  - Verified **`make test-thinsrv` (`8/8` PASS)**: all S.1/S.2 tests plus end-to-end interactive `UI_DEMO`, `UI_MON`, and `UI_MAND` (`Zoom In` 1x→2x re-render) with `0` bad frames and `0` illegal low-memory writes.
- [x] **S.4 Colorlight 5A-75B rev 8.0 Onboard SDRAM (`M12L64322A`) Parity with ULX3S**
  - Parameterized `SdramController` (`hdl/mr4/lib/sdram_controller.dart`) and `SdramCacheCluster` (`hdl/mr4/lib/cache_subsystem_top.dart`) with `(rowBits, colBits)` (`13×9` default for ULX3S `IS42S16160G` bit-identical; `11×8` for Colorlight rev 8.0 ESMT `M12L64322A` 8 MB `2M×32`, using lower `DQ[15:0]` for 32 × 64K-word core slices).
  - Wired `SdramCacheCluster`, ODDRX1F phase-shifted `sdram_clk`, and 16-bit IOB `sdram_d` capture into `Cl5Top` (`hdl/mr4/lib/cl5_top.dart`), `generate_cl5.dart`, `Makefile` (`CL5_SDRAM_CACHE=1` -> `CL5_MEM_WORDS=2048` rule matching ULX3S, updated `cl5-mr4os` to 4 cores, added `cl5-sdram-8core`), and `hdl/mr4/boards/cl5/cl5_v8.lpf` (canonical `litex-boards` `_io_v8_0` pinout).
  - Verified **`dart test test/sdram_controller_test.dart test/cache_subsystem_test.dart test/cl5_top_test.dart` (`11/11` PASS)** including 4-core concurrent writeback/eviction/readback slice isolation on a pin-level `M12L64322A` model (`CS#=GND`), plus real ECP5-25F (`LFE5U-25F-6BG256C`) synthesis & `nextpnr-ecp5` P&R:
    - **4-core `cl5-mr4os` (48 MHz):** `9,318 LUT4` (`10,506/24,288 TRELLIS_COMB` = 43%), `4,569 TRELLIS_FF` (18%), `96 DPR16X4`, `46/56 DP16KD` (82%), `2 IOLOGIC` + `15 SIOLOGIC` (`1 ODDRX1F` + all 16 DQ IOBs), **`102.44 MHz`** post-route $F_{\max}$ (PASS).
    - **8-core `cl5-sdram-8core` (72 MHz, 8× full 64K-word SDRAM cores!):** `18,624 LUT4` (`20,760/24,288 TRELLIS_COMB` = 85%), `8,789 TRELLIS_FF` (36%), `192 DPR16X4`, `32/56 DP16KD` (57%), `2 IOLOGIC` + `15 SIOLOGIC`, 8/8 `cl5_rst_core_*` repeaters preserved, **`104.18 MHz`** post-route $F_{\max}$ (PASS at 72 MHz).
- [x] **S.5 Colorlight 5A-75B 8-Core ThinServer SDRAM ROM Bootloader *(Unified with Track W.1 BootOS)***
  - Implemented self-relocating stage-1 ThinServer bootloader `mr4src/asm/bootos_thin.asm` (**`1,919` words** = `3,838 B`, fitting with `+129w` margin inside Colorlight's `2,048`-word `2K` local BRAM `0x0100..0x07FF`), relocating to `0xEE00..0xF54C` in Core 0's SDRAM slice (leaving `0x0100..0xEDFF` = `60,672w` / `121 KB` free for `/MR.OS`) with a resident `"BOOT"` magic header (`0xEE03..0xEE04`) so `!REBOOT` (`SYS_REBOOT`) cleanly closes the ThinServer session and cold-reloads an updated `/MR.OS` live from ThinServer.
  - Bumped `os_main_thin.a4` to `MAX_CORES = 8` (`PIPE_MAX = 3`, `_act4_bss_end = 0xAE0B`, `+19,700w` below `ASP`) and switched `make cl5-sdram-8core` from `monitor.asm` to `mr4src/asm/bootos_thin.asm`.
  - Verified **`make test-bootos`** (`bootos_thin_8core_cold_reboot` on 8-core cluster + live `/MR.OS` V2 cold reload + `bootos_thin_menu_custom_path`) and real **ECP5-25F (`LFE5U-25F-6BG256C`) synthesis & `nextpnr-ecp5` P&R**: **`18,624 LUT4`** (`20,760/24,288 TRELLIS_COMB` = 85%), **`8,789 TRELLIS_FF`** (36%), **`192 DPR16X4`**, **`32/56 DP16KD`** (57%), **`2 IOLOGIC` + `15 SIOLOGIC`**, **`104.18 MHz`** post-route $F_{\max}$ (**PASS at `72.00 MHz`**).
  - **Building, Programming & Network-Booting `cl5-sdram-8core` on Colorlight 5A-75B rev 8.0:**
    ```bash
    # 1. Build the 8-core ThinServer OS kernel, BootOS-Thin, /BIN/*.PRG apps, and stage build/thin_root
    make thin-root
    # (Optional: run 'make sd-img' if you also use the FAT32 simulator image)

    # 2. Build the 8-core SDRAM + 4K BRAM BootOS-Thin + RGMII Ethernet bitstream (LFE5U-25F-6BG256C @ 72 MHz)
    #    Use CL5_ETH_PORT=0 (default, RJ45 port U11) or CL5_ETH_PORT=1 (RJ45 port U13)
    make cl5-sdram-8core

    # 3. Verify JTAG probe and program the Colorlight 5A-75B (default cable: ft2232 / ESP-Prog)
    make cl5-detect CL5_CABLE=ft2232
    make cl5-prog   CL5_CABLE=ft2232     # Temporary SRAM load (lost on power-cycle)
    # OR write persistently to onboard SPI flash:
    # make cl5-flash CL5_CABLE=ft2232
    ```
    Create a minimal `thinsrv.toml` on your ThinServer host (`thinsrv` takes `--config <path.toml>`):
    ```toml
    bind_addr = "0.0.0.0:9000"
    enforce_allowlist = false            # Or true with [[clients]] entries for your LAN/127.0.0.1
    default_root_dir = "./build/thin_root"
    ```
    Then boot over **Ethernet** (primary), **single-UART bridge** (fallback), or **simulator**:
    ```bash
    # 4a. Primary - Native 1000BASE-T/100BASE-TX RGMII Ethernet (plug RJ45 into U11, or U13 with CL5_ETH_PORT=1):
    make run-thinsrv                     # Terminal 1 (UDP port 9000 on LAN or direct host NIC)
    make cl5-term CL5_BAUD=115200        # Terminal 2: plain serial console on J19 (DATA_LED-=TX/T6, KEY+=RX/R7)
    #     Auto-negotiates 1000M/100M via RTL8211FD MDIO, acquires DHCP (or 192.168.1.50/24 direct-cable
    #     static fallback), broadcasts SERVER_HELLO on UDP/9000, and boots /MR.OS over UDP.

    # 4b. Preserved Fallback - Single J19 UART bridge (when RJ45 link is unplugged or absent):
    python3 tools/thinsrv_bridge.py --port /dev/cu.usbserial-XXXX --baud 115200 --server 127.0.0.1:9000
    #     Or standalone without the Rust ThinServer binary:
    python3 tools/thinsrv_bridge.py --port /dev/cu.usbserial-XXXX --baud 115200 --mock-root build/thin_root

    # 4c. Emulator-to-ThinServer (8-core virtual RGMII Ethernet in mr4sim.py):
    make sim-eth-thinsrv                 # Live UDP forwarding -> ETH_THINSRV_UDP=127.0.0.1:9000
    make sim-eth-mock                    # Standalone built-in MockThinServer serving build/thin_root
    ```
    - `BootOS-Thin` (`3,547` words in Core 0's `4K` BRAM) relocates to `0xE000..0xECC9` (installing `"BOOT"` trampoline at `0xEE00..0xEE04`), streams `/MR.OS` into Core 0's 64K-word SDRAM slice, and drops straight into `mr4:/WORK> ` with all 8 cores online (`ps`). Inside Mr OS, use `net [status|dhcp|static|ping]` and `thinsrv [connect|eth <ip> [port]|uart|ping|status]`.
    - To update Mr OS without reflashing the FPGA: overwrite `build/thin_root/MR.OS` with a new `os_main_thin.bin` and run `! REBOOT` inside Mr OS — `SYS_REBOOT` re-enters resident `BootOS-Thin` at `0xEE00` and streams the new kernel automatically.
- [x] **S.6 `ThinServer` Network Proxy API Support *(Phase 5b)***
  - Audited live `ThinServer` v1 network proxy protocol (`src/proto/constants.rs`, `src/net/proxy.rs`, `src/core/router.rs`: `THINS_CAP_NET_PROXY = 1 << 5`, opcodes `0x70..0x76` `NET_OPEN`/`OPEN_RESP`/`CLOSE`/`READ`/`READ_RESP`/`WRITE`/`WRITE_RESP`, non-blocking TCP `1` & connected UDP `2`, `THINS_FLAG_EOF` on peer close, empty `0`-byte `WouldBlock` replies).
  - Implemented `thins_net_open`/`close`/`read`/`write` + automatic process-exit socket leak cleanup (`thins_close_owner`) in `mr4src/act4/os/os_thinserver.a4` and Trap-1 syscalls (`SYS_NET_CLOSE 0x0D`, `SYS_NET_OPEN 0x1C`, `SYS_NET_WRITE 0x1D`, `SYS_NET_READ 0x28`) in `mr4src/act4/os/os_syscall.a4` (zero `worker_stub.asm` changes); converted `handle_syscall` to `switch (id)` and aligned `FileHandle` (`16w`) & `ThinsFile` (`32w`) to powers of two, eliminating ~223 `MULT` calls and reclaiming **`~2.5K` words** on Core 0 (`os_main.lst = 0xF5F5`, `+1,290w` below `ASP = 0xFAFF`; `os_main_thin.lst = 0xB349`).
  - Added modular zero-bloat user-space client library `lib/net.a4` (`/LIB/NET.A4`: `net_open`, `net_tcp_open`, `net_udp_open`, `net_close`, `net_read`, `net_read_wait`, `net_write`, `net_write_all`, `net_puts`, `net_last_error`) and `/BIN/FETCH.PRG` (`mr4src/act4/apps/fetch.a4`, `7.8 KB`: HTTP/1.0 GET, raw TCP `-t`, UDP `-u`, `--help`, pipe-friendly batched stdout).
  - Added exact wire-compatible mock network proxy handlers (`0x70..0x76`) to `tools/thinsrv_proto.py` and verified **`make test-thinsrv` (`10/10` PASS)** (multi-chunk HTTP GET + `WouldBlock` polling + live `!FETCH ... | GREP ...` pipeline + raw TCP + UDP + error status + dual SD/ThinServer + automatic exit leak cleanup), `make test-shell2` (`9/9` PASS), `make test-os` (`25/25` PASS including Gen-2 self-hosting bootstrap), and `make test-softtools` (plus fixed latent `sys_write` 3-arg arity bug in `mbuild.a4` caught by V.3).
- [x] **S.7 Colorlight 5A-75B rev 8.0 Native Gigabit/100M RGMII Ethernet for `ThinServer` & `BootOS`**
  - [x] **S.7a** Hardware RGMII 1000BASE-T/100BASE-TX MAC (`CPU_CAPS.b13 = 0x2000`, MMIO `0x0048–0x004F`), bit-banged Clause-22 MDIO, dual-clock `DP16KD` 2 KB RX/TX packet buffers, `Ecp5EthPll` (`25 -> 125 MHz`), Port 0 (`U11`) / Port 1 (`U13`) LPFs (`CL5_ETH_PORT=0|1`), ROHD tests, and real 8-core ECP5-25F P&R.
    - Verified `dart analyze` (0 issues) + **`dart test test/rgmii_eth_mac_test.dart test/cl5_top_test.dart` (`8/8` PASS)**: IEEE 802.3 CRC-32 (`0xD604ABDB`), 1000BASE-T DDR loopback (60B padding, unicast/broadcast MAC filter, promiscuous mode, corrupt FCS drop, multi-frame RX skip), 100BASE-TX 25 MHz nibble loopback, and live `Cl5Top(enableEth: true)` Core 0 CPU execution + loopback.
    - Verified **`make cl5-sdram-8core`** (LFE5U-25F-6BG256C + `M12L64322A` + `bootos_thin.asm` + `8/8 cl5_rst_core_*` repeaters): `18,649 LUT4` (`21,132/24,288 TRELLIS_COMB` = `87%`), `9,229 TRELLIS_FF` (`37%`), `192 DPR16X4`, `34/56 DP16KD` (`60%`), `13/128 IOLOGIC`, `15/69 SIOLOGIC`, `2/2 EHXPLLL`; Port 0 (`U11`): `clk_sys = 92.99 MHz` (72 MHz target), `clk_tx = 142.01 MHz` (125 MHz target), `eth_rx_clk = 133.49 MHz` (125 MHz target); Port 1 (`U13`, `cl5_v8_eth1.lpf`): `clk_sys = 96.27 MHz`, `clk_tx = 136.02 MHz`, `eth_rx_clk = 133.01 MHz`.
  - [x] **S.7b** Simulator virtual Ethernet LAN (`tools/mr4sim.py --enable-eth` + DHCP/ARP/ICMP/UDP ThinServer), Mr OS `os_eth.a4` (`RTL8211FD` MDIO link/speed/delay config, ARP, ICMP ping, DHCP with static-IP fallback, UDP `SERVER_HELLO` broadcast discovery), and dual-transport `os_thinserver.a4` (Ethernet UDP + preserved UART bridge).
    - Implemented `VirtualEthLan` + `EthMacSim` + `Rtl8211fdMdioSim` in `tools/mr4sim.py` (with C99 accel bypass guard in `tools/mr4sim_accel.py`), native `mr4src/act4/os/os_eth.a4` (`RTL8211FD` TXDLY/RXDLY + 1000M/100M auto-adapt, ARP, ICMP ping, DHCP + `192.168.1.50` static fallback, UDP `SERVER_HELLO` discovery, `net`/`thinsrv` CLI), and `os_eth_stub.a4` so `os_main.lst` (`_act4_bss_end = 0xF8F2`, `526w` below `ASP = 0xFAFF`) stays within 64K Core 0 RAM alongside `os_main_thin.lst` (`_act4_bss_end = 0xD7A0`).
    - Fixed `mr4src/act4/apps/act4c_sh.a4` `--help` prefix check (`-h`/`--help` exact match so `--compile` works) and bumped `tools/test_os.py` self-hosting `ASM.PRG` step budget to 8B cycles; verified **`make test-eth` (`6/6` PASS)**, **`make test-thinsrv` (`10/10` PASS)**, **`make test-os` (`9/9` `test_act4c` + `25/25` OS PASS)**, and `ACT4CSH --help`/`-h`.
  - [x] **S.7c** `BootOS` Ethernet network boot (`mr4src/asm/bootos_thin.asm` in Colorlight 4K BRAM + `mr4src/act4/os/bootos.a4` / `bootos_eth.a4`): DHCP -> `SERVER_HELLO` broadcast discovery -> `/MR.OS` over native UDP, falling back cleanly to UART bridge if link down.
    - Upgraded `mr4src/asm/bootos_thin.asm` to dual-transport RGMII Ethernet UDP + preserved `0xFE 0xCA` UART bridge (`7,094 B` = **`3,547` words** `<= 4,096` words; relocated to `0xE000..0xECC9`, BSS `0xEE08..0xF072`, installing `tbl_reboot_hdr` `"BOOT"` trampoline at `0xEE00..0xEE04`) with `RTL8211FD` Clause-22 MDIO (`TXDLY`/`RXDLY` + 1000M/100M auto-adapt), ARP responder, DHCP client (`192.168.1.50` static fallback), and UDP `SERVER_HELLO` discovery; bumped `cl5-sdram-8core` Core 0 BRAM (`CL5_MEM_WORDS=4096`) in `Makefile` (`+4 DP16KD`, workers unchanged at `2048w`).
    - Added conditional `import[BOOT_ETH]` (`mr4src/act4/os/bootos_eth.a4` / `bootos_eth_stub.a4`) to `mr4src/act4/os/bootos.a4` (`boot_asp = 0xFE5F`): **`bootos.bin`** (`BOOT_SD=1 BOOT_ETH=0`, `12,034 B` = `6,017w`, `_act4_bss_end = 0xFB41`) and **`bootos_eth.bin`** (`BOOT_SD=0 BOOT_ETH=1 --reloc-to 0xD800`, `14,316 B` = `7,158w`, `_act4_bss_end = 0xF683`).
    - Verified **`make test-bootos` (`7/7` PASS)** (8-core `1000M`/`100M` DHCP + UDP `/MR.OS` boot + live V2 `! REBOOT` cold reload, static `192.168.1.50` + ARP reply, link-down UART fallback, and Act4 `bootos_eth.bin` UDP + UART fallback), **`make test-eth` (`6/6` PASS)**, **`make test-thinsrv` (`10/10` PASS)**, **`dart test test/rgmii_eth_mac_test.dart test/cl5_top_test.dart` (`8/8` PASS)**, and real ECP5-25F **`make cl5-sdram-8core`** P&R (`19,124 LUT4`, `21,597/24,288 TRELLIS_COMB` = `88%`, `9,229 TRELLIS_FF` = `37%`, `192 DPR16X4`, **`36/56 DP16KD` (`64%`)**, `13/128 IOLOGIC`, `15/69 SIOLOGIC`, `2/2 EHXPLLL`, `8/8 cl5_rst_core_*` repeaters preserved; `clk_sys = 91.91 MHz`, `clk_tx = 127.00 MHz`, `eth_rx_clk = 140.65 MHz`).
  - [x] **S.7d** End-to-end `tools/test_eth_thinsrv.py` (`make test-eth`), emulator-to-ThinServer target (`make sim-eth-thinsrv`), and updated hardware bring-up docs.
    - Hardened `VirtualEthLan` live UDP socket forwarding (`--eth-thinsrv-udp HOST:PORT`) in `tools/mr4sim.py` (supports both discovery port `9000` and custom advertised ThinServer ports, plus clean socket teardown).
    - Added `make thin-root`, `make sim-eth-thinsrv` (live `ETH_THINSRV_UDP=127.0.0.1:9000` forwarding), and `make sim-eth-mock` (built-in `MockThinServer`) targets + `make help` documentation.
    - Expanded `tools/test_eth_thinsrv.py` (**`make test-eth` `7/7` PASS**) with `live_udp_socket_forwarding` exercising 8-core `bootos_thin.bin` -> `/MR.OS` (`os_main_thin.bin`) cold boot, VFS read/write, and worker `!LS` over real host OS loopback `SOCK_DGRAM` sockets.
    - Updated Colorlight rev 8.0 hardware bring-up & user docs (`Documentation/Roadmap_Phase5.md`, `Documentation/MrOS_Tutorial.md`, `Documentation/mr4os_guide.md`, `sdcard/DOC/SHELL.ROF`, `sdcard/DOC/TUTORIAL.ROF`) with accurate `thinsrv --config <file.toml>` configuration, native RJ45 Port 0 (`U11`) / Port 1 (`CL5_ETH_PORT=1`) RGMII bring-up, `net` / `thinsrv` commands, preserved J19 UART bridge fallback, and `make sim-eth-thinsrv`.

---

### Track T: Mr OS Shell 2.0 (Redirection, Pipelines & Scripting Control Flow)
*Goal: Upgrade `os_shell.a4` from a simple command launcher into a genuinely composable UNIX-style shell with I/O redirection, pipelines, variables, expressions, and control flow.*

- [x] **T.1 Kernel Per-PID Standard I/O Descriptors & Redirection ABI**
  - Implemented `mr4src/act4/os/os_stdio.a4` with per-PID `proc_stdin_fd`/`proc_stdout_fd` (default `STDIO_CON = 0xFFFF`, buffered 16 B file-stdin prefetch), bounded 64 B kernel ring-buffer pipes (`PIPE_MAX = 4` ULX3S / `2` Colorlight), Core 0 built-in output redirection (`con_redir_begin`/`end` with non-blocking NoC pump), and automatic FD/pipe cleanup on worker exit and `kill`.
  - Routed `SYS_PUTC`, `SYS_WRITE_CON`, `SYS_GETC`, and `SYS_CLOSE` through `os_stdio.a4` in `os_syscall.a4` and added `SYS_DUP2 (0x0A)` (with `0xFFFE` `isatty` query + `DUP2_STDIN/STDOUT/SPAWN_IN/SPAWN_OUT`) and `SYS_PIPE (0x0B)` (zero `worker_stub.asm` changes).
  - Updated `lib/sys.a4` with automatic `ERR_BUSY` flow-control retry + 32 B chunking in `sys_putc`/`sys_puts`, blocking `sys_getchar()`, `sys_dup2()`, `sys_stdio_is_redir()`, and `sys_pipe()`; updated `mr4src/act4/apps/cat.a4` to stream `stdin` → `stdout` when redirected or given `-` (preserving `README.TXT` default on interactive console).
  - Verified **`make test-shell2` (`3/3` PASS)**: per-PID file `<`/`>`/`>>` via `SYS_DUP2`, true concurrent 3-core ring-buffer pipeline (`Core 2 PROD → Core 3 UPPER → Core 4 COUNT`, 240 B across two 64 B pipes with `ERR_BUSY` backpressure & exact `ERR_EOF`), and broken-pipe early-exit cleanup with zero FD/pipe leaks, plus `test_os.py` regression checks (`os_multicore_apps`, `os_spawn_multiworker`).
- [x] **T.2 Shell Redirection (`<`, `>`, `>>`) & Multi-Stage Pipelines (`|`)**
  - Implemented quote-aware `< infile`, `> outfile`, and `>> outfile` redirection on both Core 0 shell built-ins (`ls`, `ps`, `cat`, `echo`, `pwd`, `stat`, `df`, `date`, `help`, `thinsrv`, `console`) and spawned foreground/background `.PRG` workers in `mr4src/act4/os/os_shell.a4` (bumped `LINE_MAX = 80`).
  - Implemented up to 4-stage pipelines (`|`) with unified leading job control (`! cmd0 | cmd1 | cmd2` foreground, `& cmd0 | cmd1 | cmd2 > OUT` background with muted console, `builtin | cmd1 | cmd2` live Core 0 streaming, rejecting mixed `&` inside pipelines and cleanly killing all foreground stages on `Ctrl-C`).
  - Uses true concurrent multi-core kernel ring-buffer pipes whenever free worker cores & `PIPE_MAX` suffice, falling back seamlessly to sequential `/__P0.TMP` / `/__P1.TMP` staging (auto-unlinked) on 1-worker configs.
  - Verified **`make test-shell2` (`6/6` PASS)**: built-in/app `<`/`>`/`>>`, 3-core concurrent `! CAT DATA.TXT | GREP ok | WC` (and with `<`/`>`), live built-in `ls | GREP .TXT | WC` & `echo | WC`, background `& CAT | GREP | WC > BGRES.TXT`, mixed-`&` rejection, and 1-worker automatic temp-file fallback with zero FD/pipe/temp-file leaks.
- [x] **T.3 Shell Variables, Simple Expression Evaluation & Control Flow (`if`/`else`/`endif`, `while`/`endwhile`)**
  - Implemented `mr4src/act4/os/os_script.a4` with compact shell variable table (`set NAME=VAL`, `set NAME = A OP B`, `set NAME=expr ...`, `set`, `unset`, `$NAME`, `${NAME}`, `$?` last exit status updated on both `[ ... ]`/`expr` and foreground worker `SYS_EXIT`, `$1..$9` `.DO` args) and signed 16-bit expression/condition evaluators (`expr` supporting `+ - * / % == != < <= > >=`, `[ ... ]`/`test` supporting `-e`/`-f`/`-d`/`-z`/`-n`, `==`/`!=`, `-eq`/`-ne`/`-lt`/`-le`/`-gt`/`-ge`, `!`, and quoted tokens).
  - Implemented unified in-memory `.DO` script and interactive multi-line block engine (`> ` continuation prompt, `Ctrl-C` cancel) supporting nested `if <cond> ... [else ...] endif` and `while <cond> ... endwhile` (also accepting `done`) with `break` and `continue`, wired cleanly into `os_shell.a4`, `os_syscall.a4`, `os_main.a4`, and `os_main_thin.a4` (`_act4_bss_end = 0xFA1A < 0xFAFF` ASP).
  - Verified **`make test-shell2` (`9/9` PASS)** + **`test_os.py --filter os_scripts` (`1/1` PASS)**: variables/expansion/arithmetic, all 18 `[ ... ]` checks, `.DO` nested `if`/`else`/`endif` + `while`/`endwhile` + `continue`/`break` + foreground `!EXITC` `$?` checks + loop redirection, interactive multi-line blocks, and full backwards compatibility with `/BIN/BOOT.DO` and existing `.DO` scripts.

---

### Track U: UNIX *Software Tools*, Resident `mbuild`, In-OS `man` & Games
*Goal: Populate `/BIN/` with the classic Kernighan & Plauger Software Tools toolkit, a native resident build system, an in-OS manual system, and fun interactive games — making Mr OS feel like a complete, self-contained personal workstation.*

- [x] **U.1 Classic *Software Tools* Suite (`/BIN/`)**
  - Added kernel `SYS_REBOOT (0x0C)` (kills all running worker cores `1..num_cores-1` via Trap 14, closes active redirection, detaches remote console, resets kernel/shell state, and soft-reboots at `0x0100`) and `/dev/tty` direct keyboard read (`SYS_GETC(arg1=1)` / `sys_tty_getc`) in `os_syscall.a4`, `os_script.a4`, and `lib/sys.a4`.
  - Built and packaged all 8 compact, pipe-friendly `/BIN/` utilities (512 B buffered file I/O + Shell 2.0 `stdin`/`stdout` redirection, wired into `Makefile` & `sd-img`):
    - `LS.PRG` (`mr4src/act4/apps/ls.a4`, `4,444 B` — upgraded with `-l` long listing + 32-bit decimal file sizes while preserving standard output),
    - `WC.PRG` (`mr4src/act4/apps/wc.a4`, `6,056 B` — 32-bit line/word/byte counts, `-l`/`-w`/`-c`, multi-file `total`, piped `stdin`),
    - `GREP.PRG` (`mr4src/act4/apps/grep.a4`, `6,190 B` — substring & `*`/`?` glob filter, `-i`/`-v`/`-n`/`-c`, POSIX exit status `0`/`1`/`2`),
    - `TAIL.PRG` (`mr4src/act4/apps/tail.a4`, `4,996 B` — `-n N` / `-N`, default 10, max 32, streaming circular line ring buffer),
    - `MORE.PRG` (`mr4src/act4/apps/more.a4`, `4,922 B` — interactive pager with `Space`/`Enter`/`q`, piped `/dev/tty` keyboard control via `sys_tty_getc`, non-interactive passthrough when stdout redirected),
    - `DIFF.PRG` (`mr4src/act4/apps/diff.a4`, `5,414 B` — dual 512 B buffered line-by-line diff with line numbers, `-q` brief mode, exit status `0`/`1`/`2`),
    - `FIND.PRG` (`mr4src/act4/apps/find.a4`, `5,758 B` — iterative single-FD directory tree walker with case-insensitive `-name <glob>` and `-type f|d`),
    - `REBOOT.PRG` (`mr4src/act4/apps/reboot.a4`, `1,230 B` — clean multi-core kill & soft reboot).
  - Verified **`make test-softtools` (`tools/test_softtools.py`, `4/4` PASS)** + **`test_os.py --filter os_multicore_apps` (`1/1` PASS)**: all 8 utilities, 4-stage concurrent `! CAT LINES.TXT | GREP line_1 | TAIL -n 3 | WC -l` pipeline, interactive & piped `MORE`, `DIFF` & deep 3-level `FIND`, and `! REBOOT` killing spinning background workers cleanly.
- [x] **U.2 Resident `MBUILD.PRG` & `ROFF.PRG` / `MAN.PRG` In-OS Help System**
  - **`MBUILD.PRG`** (`mr4src/act4/apps/mbuild.a4`, `12,272 B`): Native Mr OS incremental recipe builder reading `MBUILD.MK` (or `-f <file>`), supporting `-B` force rebuild, `-n` dry-run, `clean`, and single-target builds, invoking resident `/BIN/ACT4C.PRG` + `/BIN/ASM.PRG` via `sys_spawn` with full error propagation and content-hash + byte-size fingerprinting in `MBUILD.DB` (catching even 1-byte same-size edits on FAT32 & ThinServer).
  - **`ROFF.PRG`** (`mr4src/act4/apps/roff.a4`, `9,710 B`) + **`MAN.PRG`** (`mr4src/act4/apps/man.a4`, `10,350 B`) sharing `mr4src/act4/apps/roff_inc.a4`: Classic *Software Tools* `runoff` formatter (`.fi`/`.nf`, `.br`, `.sp`, `.bp`, `.in [N|+N|-N]`, `.ti`, `.ce`, `.rm`, `.bo`/`.ul` ANSI styling auto-stripped on redirect, `.sh`, `.\"`) paired with built-in `/dev/tty` interactive paging (`Space`/`Enter`/`q`) and topic indexing over **`sdcard/DOC/`** (`SHELL.ROF`, `TOOLS.ROF`, `MBUILD.ROF`, `ROFF.ROF`, `ACT4.ROF`, `SYS.ROF`).
  - Verified **`tools/test_softtools.py --filter u2` (`2/2` PASS)**: `u2_roff_and_man` (all directives, piped `CAT | ROFF | WC`, `! MAN` index, interactive `--More--` paging, redirected passthrough) and `u2_mbuild_incremental` (cold `! MBUILD` running resident `ACT4C.PRG` + `ASM.PRG` → live `! HELLO.PRG` `V1` → `[up-to-date]` skip → 1-byte same-size edit rebuild → live `V2` → `! MBUILD clean`).
- [x] **U.3 Classic Terminal & Multi-Core Games (`/BIN/`)**
  - Built and packaged all 3 user-selected classic ANSI games (all fitting well under 11K words RAM, wired into `Makefile`, `sd-img`, and `/DOC/TOOLS.ROF`):
    - **`CHECKERS.PRG`** (`mr4src/act4/apps/checkers.a4`, `15,178 B`, `_act4_bss_end = 0x2684`) — 8×8 color ANSI checkerboard (`a1`..`h8`), full mandatory-capture, multi-jump chains, king promotion, 1P vs iterative non-recursive depth-3 Alpha-Beta AI & 2P hotseat toggle (`m`).
    - **`G2048.PRG`** (`mr4src/act4/apps/g2048.a4`, `10,438 B`, `_act4_bss_end = 0x1925`) — classic 4×4 sliding-tile puzzle with color-coded ANSI tiles, single-merge-per-turn rules, score/best tracking, win & game-over detection, optional deterministic seed.
    - **`ROGUE.PRG`** (`mr4src/act4/apps/rogue.a4`, `15,682 B`, `_act4_bss_end = 0x2985`) — procedural multi-room & corridor dungeon generator (`48×16`), fog-of-war visibility, melee combat vs Slimes/Goblins/Orcs/Dragons with chase AI, gold/potions/weapons/stairs descent, batched line rendering for crisp hardware & simulator refresh.
  - Verified **`tools/test_softtools.py --filter u3_games` (`1/1` PASS)**: live interactive gameplay across `G2048` (slide/restart/quit), `CHECKERS` (piece select + move + depth-3 Alpha-Beta AI reply to `Move: 2`), and `ROGUE` (dungeon render + fog-of-war + wait/move/quit) with zero leaks or bad writes.

---

### Track V: ACT4 Language Evolution, Standard Library & Selective Code Inclusion
*Goal: Mature ACT4 from a systems-bringup language into a polished, ergonomic language with a reusable standard library that never wastes a single word of 64K worker RAM on unused functions.*

- [x] **V.1 Whole-Program Dead-Code Elimination (DCE) & Selective Library Linking**
  - Added `; @SEC <TAG>` section markers to `lib/M4R_LIB.asm` (15 sections) and `lib/M4R_SYS.asm` (20 sections) with 100% backwards compatibility.
  - Upgraded **both** host `tools/act4c.py` and resident `mr4src/act4/apps/act4c.a4` (`ACT4C.PRG`) to full whole-program DCE & selective library linking:
    - Transitive reachability pruning over functions, globals (`.data` + `.bss`, following initializer chains and inline `asm` `_sym` labels), string literals, and scratch slots (`_act4_arg*`/`_act4_t*`) — verified 100% host == resident declaration parity.
    - Selective `M4R_LIB.asm` (host + resident) and `M4R_SYS.asm` (resident fast-path) emission with automatic inter-section dependency closure (`DIV`/`MOD` → `DIVMOD_CORE`, `_CMP_GE` → `_CMP_LE` → `_CMP_LT` → `_CMP_RET`, string syscalls → `_str_word_len`, full-mask `.include` fast path + fallback), shrinking binaries across `/BIN/` (`REBOOT.PRG` `1,230 B → 206 B` **-83.3%**, `PS.PRG` **-31.8%**, `CAT.PRG` **-21.7%**, `FIBERS.PRG` **-17.2%**, `LS.PRG` **-15.7%**, `WC.PRG` **-12.3%**, `FIND.PRG` **-12.1%**).
    - Reclaimed `ACT4C.PRG` BSS headroom (`_act4_bss_end` dropped from `0xFB4C` → **`0xF72D`**, restoring **`+978` words** of headroom below `ASP = 0xFAFF`) and bumped `PROC_ARG_WORDS` (`20 → 24` words = 48 B) in `mr4src/act4/os/os_proc.a4` (`os_main.lst` `_act4_bss_end = 0xFACF`).
    - Added `--size-report` CLI flag in `tools/act4c.py` reporting emitted/pruned functions/globals/strings, `M4R_LIB` sections, per-function code+BSS estimates, and `ASP = 0xFAFF` headroom.
  - Verified **`make test-act4c` (`9/9` PASS)**, **`make test-act4c-opt` (`2/2` PASS)**, **`test_os.py --filter resident_compiler` (`4/4` PASS)**, **`test_os.py --filter resident_toolchain_e2e` (`1/1` PASS)**, **`test_os.py --filter os_scripts` (`1/1` PASS)**, **`make test-shell2` (`9/9` PASS)**, **`make test-thinsrv` (`8/8` PASS)**, and `tools/test_fp4.py` (`6/6` compiler/sim tests PASS).
- [x] **V.2 Modular ACT4 Standard Library (`lib/std_*.a4` & `/LIB/`)**
  - Built 4 clean, zero-bloat, FAT32 8.3-compatible standard library modules usable identically on host `act4c.py` and resident `ACT4C.PRG` (auto-packaged into `/LIB/` on the SD image & documented in `sdcard/DOC/ACT4.ROF`):
    - `lib/std_str.a4` — `str_len`, `str_cmp`, `str_icmp`, `str_cpy`, `str_cat`, `str_chr`, `str_find`, `str_prefix`, `mem_cpy`, `mem_set`,
    - `lib/std_fmt.a4` — `fmt_u16`, `fmt_i16`, `fmt_hex`, pure-integer `fmt_f16` (handles `NaN`/`±Inf`/`±0.000`/carry-rounding), `parse_u16`, `parse_i16`, `parse_hex`, and buffered `OutBuf` builder (`out_init`, `out_reset`, `out_putc`, `out_puts`, `out_put_u16/i16/hex/f16`),
    - `lib/std_algo.a4` — non-recursive Knuth Shell `sort_u16`, overflow-safe `bsearch_u16`, standard CRC-16/CCITT-FALSE (`crc16` / `crc16_update`, `"123456789" -> 0x29B1`), and Marsaglia xorshift16 (`rng_seed`, `rng_next`, `rng_range`),
    - `lib/std_mem.a4` *(8.3-safe `/LIB/STD_MEM.A4`)* — fixed-RAM bump/reset `Arena` allocator (`arena_init`, `arena_alloc`, `arena_alloc_zero`, `arena_alloc_bytes`, `arena_mark`, `arena_restore`, `arena_reset`, `arena_used`, `arena_avail`) plus `mem_zero` / `mem_cmp`.
  - Fixed resident `ACT4C.PRG` (`mr4src/act4/apps/act4c.a4`) import-first file parse order in `act4c_parse_program()` (matching host `act4c.py` so `type`/`const` declarations in imported libraries like `Arena`/`OutBuf` are visible to callers) and raised `ACT4C_MAX_TOKENS` to `2048` (`_act4_bss_end = 0xF8B4`, `+587` words below `ASP = 0xFAFF`).
  - Added `tools/test_stdlib.py` + `make test-stdlib` — verified **`6/6` PASS** (all 4 modules at `-O0` & `-O1`, exact **`1,326 B == 1,326 B`** zero-bloat DCE when importing all 4 modules, and live resident `ACT4C.PRG` + `ASM.PRG` compile/DCE/execution inside Mr OS) plus `test_os.py` `resident_compiler` (`4/4` PASS) & `resident_toolchain_e2e` (`1/1` PASS).
- [x] **V.3 High-Value ACT4 Language Ergonomics (Host + Resident Parity)**
  - Implemented all 5 ergonomics upgrades with **100% parity** across host `tools/act4c.py` (`-O0` & `-O1`) and resident `mr4src/act4/apps/act4c.a4` (`ACT4C.PRG`, packing token metadata into 1 word/token to reclaim 2,048w of BSS; `_act4_bss_end = 0xF956`, `+425` words below `ASP = 0xFAFF`):
    - **`for (init; cond; step) { body }`** — optional init/cond/step clauses, `continue;` jumping directly to `step` before re-evaluating `cond`, `break;` exiting cleanly, full arbitrary nesting.
    - **`switch (expr) { case K1[, K2...]: ... default: ... }`** — **no automatic fallthrough** (arms implicitly exit on completion), explicit fallthrough via **`continue;`** (jumping straight into the next arm's body), early exit via **`break;`**, comma-separated multi-value cases, braced or bare arm bodies, duplicate `case` & `default`-not-last diagnostics, and nested `switch` / `for`-in-`switch` / `switch`-in-`for` support.
    - **`enum [Name] { A, B = 5, C, };`** — anonymous and named `u16`-aliased enumerations usable in `case` labels, `const` expressions, array sizes, and declarations.
    - **`type Alias = Target;`** — typedef aliases for primitives, pointers, structs, and chained aliases (usable everywhere including `sizeof(Alias)`), plus true inline-at-import-point parsing in `tools/act4c.py`.
    - **`const T LUT[N] = { ... };` / `LUT[]`** — ROM lookup tables placed in `.rodata` BEFORE `_act4_bss_start` (**0 BSS words**), subject to V.1 DCE, with compile-time write protection (`cannot modify const`).
    - **Short-circuit `&&` / `||` guarantees & sharper diagnostics** (const write rejection, duplicate `case`, `default` ordering, `break`/`continue` validation, function call arity checking in `act4c.py`).
  - Documented in `sdcard/DOC/ACT4.ROF`; added `tools/test_act4_v3.py` + `make test-act4-v3` — verified **`3/3` PASS** (host `-O0`/`-O1`, `6/6` host diagnostics, live resident `ACT4C.PRG` + `ASM.PRG` full V.3 compile/DCE/diagnostics/execution `V3_RESIDENT_OK`), plus `make test-act4c` (`9/9`), `make test-act4c-opt` (`2/2`), `make test-stdlib` (`6/6`), `resident_compiler` (`4/4`), and `resident_toolchain_e2e` (`1/1`).
- [x] **V.4 ACT4 Conditional Compilation (`import[COND]` / `import[!COND]`) *(Phase 5b, Host + Resident Parity)***
  - Extended `import` syntax in **both** `tools/act4c.py` and resident `mr4src/act4/apps/act4c.a4` (`ACT4C.PRG`, packed `act4c_symbol_param_info` and trimmed path/IO buffers so `_act4_bss_end = 0xF9FA`, `+262` words below `ASP = 0xFAFF`) to support optional compile-time condition brackets:
    - `import[COND] "file.a4";` — imports the file iff `COND` evaluates non-zero (supporting CLI `-D NAME[=VAL]`, earlier in-file `const`, numeric literals, and `!` negation; undefined names evaluate to `0`; skipped files need not exist on disk).
    - `import[!COND] "file.a4";` — imports the file iff `COND` is `0` or undefined.
  - Added CLI `-D NAME[=VAL]` / `-DNAME[=VAL]` compile-time constant definitions to both `tools/act4c.py` and `ACT4C.PRG` (also usable as `u16` constants in code and `.define` output).
  - Documented in `sdcard/DOC/ACT4.ROF` and verified **`tools/test_act4_v3.py` (`5/5` PASS)** (host + resident `ACT4C.PRG` + `ASM.PRG` undef / `-D` / `-D NAME=VAL` / in-file `const` tests), `make test-act4c` (`9/9`), `make test-act4c-opt` (`2/2`), `make test-stdlib` (`6/6`), `resident_compiler` (`4/4`), and `resident_toolchain_e2e` (`1/1`).

---

### Track W: Phase 5b — "Mr OS" Identity, BootOS (`MR.OS`), Long Filenames & Documentation
*Goal: Graduate MR4OS ("Mr OS") into a self-booting, friendly, thoroughly documented personal workstation — with a unified SD/ThinServer stage-1 bootloader (`BootOS`), 31-character long filenames, consistent "Mr OS" identity, universal `--help`/usage output, and a hands-on tutorial.*

- [x] **W.1 `BootOS` Stage-1 Bootloader (`MR.OS` from SD Card or ThinServer)**
  - Added general-purpose `.PHASE` / `.DEPHASE` relocation directives to `tools/mr4asm.py` and `--reloc-to <addr>` self-relocating stub codegen to `tools/act4c.py` (with automatic `0x424F, 0x4F54` `"BOOT"` resident magic header).
  - Built unified SD Card FAT32 + ThinServer stage-1 bootloader `mr4src/act4/os/bootos.a4` + `bootos_sd.a4` + `bootos_sd_stub.a4` (using Track V.4 `import[BOOT_SD]` / `import[!BOOT_SD]`, **`5,813` words** = `11,626 B` fitting inside ULX3S `8K` BRAM — saving `56 DP16KD` blocks vs `64K` BRAM; relocating to `0xE300..0xFA89`, leaving `0x0100..0xE2FF` = `57,856w` free for full `os_main.bin` at `0x0100..0xE0ED`) plus Colorlight 2K-BRAM `mr4src/asm/bootos_thin.asm` (Track **S.5**):
    - Probes `CPU_CAPS.b5` (`CAP_SPI`), mounts FAT32 MBR/BPB, offers interactive boot-config countdown & menu (`[1] SD /MR.OS`, `[2] ThinServer MR.OS`, `[3] Custom`, `[R] Retry`), auto-falls back from SD to ThinServer, streams raw `.bin` (skipping bytes `0..511`, word-packed 480 B ThinServer chunks, cleanly issuing `SESSION_CLOSE` before handoff), validates reset vector, and jumps to `0x0100`.
    - Packaged `/MR.OS` (`os_main.bin`) automatically into `build/sd_root/MR.OS` (`make sd-img`), added `make ulx3s-mr4os-bootos`, `make sim-bootos`, and `make test-bootos`, and wired `SYS_REBOOT` (`os_syscall.a4` + `thins_disconnect`) to cold-reload `/MR.OS` via resident `BootOS` at `0xEE00` when present.
  - Verified **`make test-bootos` (`4/4` PASS)** (8-core `bootos_thin` + live `/MR.OS` V2 cold reboot, `bootos_thin` menu/custom path, full `os_main.bin` FAT32 SD boot, SD-absent ThinServer fallback + menu override & error recovery), **`test_thinsrv.py` (`10/10` PASS)**, **`test_lfn.py` (`3/3` PASS)**, **`test_act4_v3.py` (`5/5` PASS)**, **`test_act4c.py` (`9/9` PASS)**, and **`u1_reboot_kills_workers` (`1/1` PASS)**.
- [x] **W.2 Long Filenames (up to 31 Characters across FAT32 & ThinServer)**
  - Implemented standard compact 31-character VFAT LFN support in `tools/mksdimage.py` and `mr4src/act4/os/os_fat32.a4` (preserving compact 1-slot 8.3 SFN entries for valid 8.3 filenames; emitting 1–3 VFAT LFN entries + unique `~1..~9`/`~A..~Z` SFN aliases for >8.3/multi-dot/mixed-case names; case-insensitive lookup matching both LFN and SFN alias; full LFN+SFN cleanup on `unlink`/`rmdir`/`rename`/overwrite; sector-spanning directory growth with `0x00→0xE5` tail marking; LFN-aware `readdir`, `stat`, `chdir`, and upward `getcwd`).
  - Expanded `DirEntry` (`19w` = `attr + size_lo + size_hi + name[16]`, 31 chars + NUL) across `os_fs_types.a4`, `os_thinserver.a4` (full 31-char `FILE_LIST_RESP` & leaf extraction), `os_syscall.a4`, `os_shell.a4` (`sh_cmd[20]`, `sh_arg[32]`, `48 B` redirection/exec/mv/cp paths), `lib/sys.a4`, `lib/M4R_SYS.asm`, `man.a4`, and `find.a4` (`96 B` path stack).
  - Added a post-BSS `-O1` adjacent-address `R0` delta peephole (`LOAD16 R0, sym` → `INC/DEC R0`) in `tools/act4c.py` (shrinking `XI.PRG` `-11.52%`, `test-act4c-opt` `-19.5%`, and reclaiming `~2,050w` on Core 0) plus hoisted per-class `noc_rx_word()` headers in `os_syscall.a4`: `os_main.lst = 0xF6F3` (`+1,036w` below `ASP = 0xFAFF`), `os_main_thin.lst = 0xAC67`, `act4c.lst = 0xF3E6` (`+1,817w` below `ASP`).
  - Added `tools/test_lfn.py` + `make test-lfn` and verified **`test_lfn.py` (`3/3` PASS)** (host `mksdimage.py` VFAT LFNs + `~1`/`~2` aliases + `!LS -l`/`!CAT`/`!FIND`/`cd`/`pwd`, live in-OS FAT32 CRUD + sector-spanning growth, and `ThinServer` 31-char parity), **`test_os.py` (`25/25` PASS)**, **`test_shell2.py` (`9/9` PASS)**, **`test_thinsrv.py` (`10/10` PASS)**, **`test_stdlib.py` (`6/6` PASS)**, **`test_act4_v3.py` (`5/5` PASS)**, **`test-act4c` (`9/9` PASS)**, and **`test-act4c-opt` (`2/2` PASS)**.
- [x] **W.3 Adopt "Mr OS" Alias Across Docs, Banners & Code**
  - Keep the official name **MR4OS** where technical/ABI-relevant while adopting the friendlier **"Mr OS"** alias consistently across boot banners, prompts/help text, `/DOC/*.ROF` manuals, `Documentation/`, and comments.
- [x] **W.4 Complete Documentation, Universal `--help` / Usage & Mr OS Tutorial**
  - Added compact `sys_arg_is_help(u16 *arg)` helper to `lib/sys.a4` and wired clean `--help` and `-h` usage output into **all 26 `/BIN/*.PRG` utilities** (`LS`, `PS`, `CAT`, `XI`, `FIBERS`, `MUL`, `ASM`, `ACT4C`, `ACT4CSH`, `UI_DEMO`, `UI_MON`, `UI_MAND`, `WC`, `GREP`, `TAIL`, `MORE`, `DIFF`, `FIND`, `REBOOT`, `MBUILD`, `ROFF`, `MAN`, `G2048`, `CHECKERS`, `ROGUE`, `FETCH`) plus universal `<builtin> --help` / `-h` and updated `help` in `mr4src/act4/os/os_shell.a4` (`os_main.lst` `_act4_bss_end = 0xF7BB`, `+836w` below `ASP`; `os_main_thin.lst = 0xAE8C`; `act4c.lst = 0xF52E`).
  - Wrote the hands-on **Mr OS Getting Started Tutorial** in both `Documentation/MrOS_Tutorial.md` (host + ULX3S + Colorlight `cl5-sdram-8core` network boot + 4 in-OS lessons + `/BIN/` cheat-sheet) and in-OS `sdcard/DOC/TUTORIAL.ROF` (packed into `/tmp/mr4_sd.img`, accessible via **`! MAN TUTORIAL`**).
  - Refreshed `Documentation/mr4os_guide.md` (Shell 2.0, full syscall table `0x01–0x28`, 19-word 31-char `DirEntry`, BootOS & FPGA targets), `Documentation/act4_language_compiler_reference_manual.md` (`-D`, `--reloc-to`, `--hw-fp4`, `--size-report`, V.1–V.4 + stdlib), `Documentation/microrisc4_assembler_reference_manual.md` (`.phase`/`.dephase`/`.resw`), and `sdcard/DOC/{SHELL,TOOLS,SYS}.ROF`.
  - Added `test_w4_help_and_tutorial` to `tools/test_softtools.py` verifying shell `help` / `ls --help` / `ps -h`, **all 26/26 `/BIN/*.PRG` tools** (`--help` / `-h` including non-rebooting `! REBOOT --help`), `! MAN` index listing `TUTORIAL`, and live interactive `! MAN -12 TUTORIAL` paging — **`[PASS] w4_help_and_tutorial`**.

---

## 3. Open Design Decisions to Align On Before Starting Tracks R, S, U & V

1. **Track R (`fp4x4`, Vectors & Matrices):** Confirm 4-bit float encoding (**OCP MXFP4 `E2M1`** recommended for standard ML/DSP range vs custom `E1M2`) and choose the vector/matrix architecture (Option A fixed SIMD regs vs Option B streaming SRAM vector/tile-GEMM engine vs Option C ACT4 sugar).
2. **Track S (`ThinServer`):** Pull exact wire packet headers/opcodes from [github.com/jockm/ThinServer](https://github.com/jockm/ThinServer) before coding `os_thinserver.a4` so MR4OS speaks its native protocol out of the box.
3. **Track T (Pipelines):** Decide whether initial pipes use true concurrent multi-core kernel ring buffers (faster, showcases multi-core MR4OS!) or temp-file staging first (simpler on 1-worker configs), or both.
4. **Track U (Games):** Pick the top 2–3 games to ship first (e.g., Checkers + data-driven Adventure + Life/Rogue-lite).

---

## 4. Phase 5 Exit Criteria

Phase 5 is complete when:
1. **Silicon Speed Frontier:** Verified closed-GDSII (`0` DRC, `6_final_lec` PASS) reaches **`>= 550 MHz`** on IHP 130 nm hard SRAM, **`>= 2.1 GHz`** on 45 nm, and **`>= 4.5 GHz`** (RVT) / **`>= 5.0 GHz`** (Mixed-Vt SLVT) on 7 nm ASAP7.
2. **`FP4x4`, Vectors & Matrices:** `fp4` / `fp4x4` hardware accelerator + ACT4 language support + chosen vector and matrix extensions pass ROHD/simulator/FPGA tests with a live quantized compute & distributed 2D-mesh GEMM demo.
3. **`ThinServer` MR4OS:** Colorlight 5A-75B boots MR4OS over a single UART with working `ThinServer` remote FS, time syscalls, local/remote console switching, and at least 2 live UI apps.
4. **Shell 2.0 & Software Tools:** Redirection (`<`, `>`, `>>`), pipelines (`|`), `if`/`else`/`while` scripts, `ls -l`, `more`, `wc`, `tail`, `diff`, `find`, `grep`, `MBUILD.PRG`, `ROFF.PRG` + `!MAN`, and >= 2 games run natively on MR4OS and pass `tools/test_os.py`.
5. **ACT4 Stdlib, Ergonomics & Conditional Imports:** Importing `std_*.a4` emits only referenced functions/runtime stubs on both host `act4c.py` and resident `ACT4C.PRG`, with `for`, `switch`, `enum`, ROM `const` tables, and `import[COND]`/`import[!COND]` verified end-to-end.
6. **Phase 5b Mr OS Polish:** `BootOS` boots `/MR.OS` from SD Card or `ThinServer` (including 8-core Colorlight SDRAM), `ThinServer` network proxy syscalls work from user apps, 31-character long filenames work across FAT32 and `ThinServer`, "Mr OS" branding is adopted, and all tools/docs have `--help`/usage plus an in-OS tutorial.
7. **Address Open Questions and Make New Track Items If Needed:**
    1. Do we need `os_main_thin.a4` thin anymore, given we can boot from thinserver?
    2. Have we documented how to build our different configurations, generate reports, and what to look for in them?
    3. I have manually bumped the version number of Mr OS to 0.2, have I missed anywhere?
    4. Do We have a make target to launch ThinServer and then launch Mr OS in emulation to boot from the server?
        1. Is it documented?
    5. We set lots of variables on make targets and I am wondering if there is a better way.  Does make support something like node's `.env` file?  That way we could have a local file with ALL things that are specific to the user's environment so we don't need to specify them ALL the time? Like `.env` we would check in a template file, but not the user's working version

