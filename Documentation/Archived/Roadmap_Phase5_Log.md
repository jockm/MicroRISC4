# Roadmap Phase 5 Completion Log

## Q.3a-revisit: Nangate 45 nm `mr4_asic_fakeram` (8-stage, `BTB=16`, `sramDiv=4`)
- Applied dual-slot `buildSlotRegMask` (`cpu_core.dart`), `rfRrOhQ`/`rfRlOhQ`/`rfAddAIdxQ`/`rfAddAOhQ` + flat one-hot `readRfFlat()` (`cpu_core.dart`), Stage-1 L0 tag compare (`multicycle_sram.dart`, -40 FFs), and `KeepConstSyncReg` `ram_pa_addr` mirror (`cpu_core.dart`).
- Best run (`360×300`, `61%` util, `CLOCK_PERIOD=0.45`): **1.956 GHz** (`wns=-0.06 ns`, `tns=-8.67 ns`, 57,460 µm², 0 DRC, VDD 1.18%, VSS 0.95%, `sram_clk` MET +0.65 ns). Tight-die test (`344×240`, `79%` util) congested route (48 s → 74 s, 1.858 GHz), confirming ~1.96 GHz as the single-Vt Nangate45 physical ceiling. Restored `61%` floorplan (`47cf6e0`).

## Q.4: 256-Core ASAP7 7 nm Node Timing Closure (`8`-stage, `BTB=16`, `sramDiv=3`, `mixed` Vt)
- Ported `--pipeline-depth`, `--btb-entries`, `--sram-div`, `--l0-words` to `generate_asic_node256.dart` & `Makefile` (`6c935a8`), forwarded `sramDiv`/`l0BufferWords` in `Mr4MeshTile` (`mr4_mesh_tile.dart`, fixing `CTS-0114`), and forwarded `ASAP7_VT_MODE` into `ORFS_EXTRA_ARGS` (`Makefile`).
- Full 3-level results (0 DRC at all levels):
  - Level-0 `mr4_node256_tile_asap7` (`350 ps`): **2,809.57 MHz** (`wns=-5.93 ps`, internal FF→FF **MET +5.88 ps**, `sram_clk` **MET +191.25 ps**, 6,404 µm², 39.4 mW, VDD 0.78%, VSS 0.75%).
  - Level-1 `mr4_supertile16_asap7` (`360 ps`): **1,141.93 MHz** reported (~**2.0 GHz** internal `u_tile_0_2 -> u_tile_0_1`, `wns=-138.16 ps`, 331,601 µm², 67% util, VDD 4.46%, VSS 4.34%).
  - Level-2 `mr4_node256_asap7` (`360 ps`, 256 cores / 1 MB SRAM): **1,327.94 MHz** (**+72.9%** vs Phase 4 `768.24 MHz`, `wns=-393.05 ps`, 8,325,107 µm² / 93% util, 1.935M cells, avg IR VDD 1.0% / VSS 0.8%, worst hotspot VDD 27.80% / VSS 43.21%, 2h32m, peak 27.5 GB).
- Follow-up saved for future phase: register inter-supertile NoC links with 1-deep skid buffers (`mr4_node256.dart`), account for propagated macro clock latency in `mr4_supertile16_asap7/constraint.sdc`, and densify `M8`/`M9` straps in `mr4_node256_asap7/pdn_asap7.tcl`.

## Section 4.7: Phase 5 Closeout Questions
- `os_main_thin.a4`: kept (`BootOS-Thin` is bootloader-only; `os_main_thin.bin` is `/MR.OS` for Colorlight & ThinServer boot).
- Version bump audit: fixed `v0.1-Thin` → `v0.2-Thin` in `mr4src/act4/os/os_main_thin.a4:34` (`xi.a4:434` `v0.1` is XI's own version).
- ThinServer targets & `local.mk`: verified `make run-thinsrv`, `make sim-eth-thinsrv`, `make sim-eth-mock`, and `local.mk.example` / `.gitignore` / `-include local.mk`.
- Docs updated: added `make run-thinsrv` and `local.mk` notes to `MrOS_Tutorial.md` and `mr4os_guide.md`, plus `make orfs-report` metrics table and `local.mk` note in `Engineering_Playbook.md`.
