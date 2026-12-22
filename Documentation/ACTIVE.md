# Active Work: MicroRISC4 Phase 5 Closeout

## Remaining Tasks

### 1. Q.3a-revisit: Nangate 45 nm >= 2.1 GHz (Closed at Physical Ceiling)
- Best run (`CLOCK_PERIOD=0.45`, `sramDiv=4`, `61%` util): **1.956 GHz** (`wns=-0.06`, `tns=-8.67`, 57,460 um^2, 0 DRC, `VDD` 1.18%, `VSS` 0.95%, `sram_clk` MET +0.65 ns).
- Tight-die test (`344x240`, `79%` util, explicit top-edge macros): 1.858 GHz (`wns=-0.09`, `tns=-13.11`, 57,944 um^2, 0 DRC, route 48s→74s), confirming ~1.96 GHz is the single-Vt Nangate45 physical ceiling. RTL wins carried forward to Q.4.

### 2. Q.4: 256-Core ASAP7 7 nm Node Timing Closure (Full 3-Level Run Complete!)
- Level-0 tile (`mr4_node256_tile_asap7`, `mixed` Vt, `350 ps`, `sramDiv=3`): **2,809.57 MHz** (`wns=-5.93 ps`, internal FF→FF **MET +5.88 ps**, `sram_clk` **MET +191.25 ps**, 6,404 um^2, 39.4 mW, VDD 0.78%, VSS 0.75%, 0 DRC).
- Level-1 supertile (`mr4_supertile16_asap7`, `mixed` Vt, `360 ps`): **1,141.93 MHz** reported (`~2.0 GHz` internal `u_tile_0_2 -> u_tile_0_1`, `wns=-138.16 ps`, 331,601 um^2, 67% util, VDD 4.46%, VSS 4.34%, 0 DRC).
- Level-2 full node (`mr4_node256_asap7`, `mixed` Vt, `360 ps`, 256 cores / 1 MB SRAM): **1,327.94 MHz** (**+72.9%** vs Phase 4 `768.24 MHz`!, `wns=-393.05 ps`, 8,325,107 um^2 / 93% util, 1.935M cells, 0 DRC, avg IR VDD 1.0% / VSS 0.8%, worst hotspot VDD 27.80% / VSS 43.21%, 2h32m, peak 27.5 GB).
- Next (optional push to >=2.5 GHz): pipeline inter-supertile hops (`u_st_2_2 -> u_st_2_1`) + tighten `M8`/`M9` PDN grid/bumps for worst-case IR; or proceed to Section 4.7 closeout items below.

### 3. Phase 5 Closeout Questions (Section 4.7)
- [x] `os_main_thin.a4` IS still needed: `BootOS-Thin` is only the bootloader; `os_main_thin.bin` is `/MR.OS` (the SD-less ThinServer kernel used by Colorlight, `test-thinsrv`, `test-eth`, `sim-eth-thinsrv`, `sim-eth-mock`).
- [x] Docs audit: `Engineering_Playbook.md` has `orfs-report`, but `MrOS_Tutorial.md` / `mr4os_guide.md` / `README.md` lack `run-thinsrv`, `local.mk`, and ORFS metric-interpretation notes.
- [x] Version bump audit: fixed missed `v0.1-Thin` → `v0.2-Thin` in `mr4src/act4/os/os_main_thin.a4:34` (`xi.a4:434` `v0.1` is XI's own version).
- [x] ThinServer Make targets exist (`make run-thinsrv`, `make sim-eth-thinsrv`, `make sim-eth-mock`); `run-thinsrv` needs to be added to `MrOS_Tutorial.md` / `mr4os_guide.md`.
- [x] `local.mk` already implemented (`local.mk.example` template, `.gitignore:95`, `-include local.mk` at `Makefile:27`).

## Phase 5 Exit Verification
- Keep green: `make apps`, `make test-rohd`, `make test-act4c`, `make test-fp16`, `make test-mesh2d`, `make test-os`, `make tapeout-verify`, `make hw-soak-selftest`, `make orfs-preflight`.
