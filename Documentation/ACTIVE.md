# Active Work: MicroRISC4 Phase 5 Closeout

## Remaining Tasks

### 1. Q.3a-revisit: Nangate 45 nm >= 2.1 GHz (Closed at Physical Ceiling)
- Best run (`CLOCK_PERIOD=0.45`, `sramDiv=4`, `61%` util): **1.956 GHz** (`wns=-0.06`, `tns=-8.67`, 57,460 um^2, 0 DRC, `VDD` 1.18%, `VSS` 0.95%, `sram_clk` MET +0.65 ns).
- Tight-die test (`344x240`, `79%` util, explicit top-edge macros): 1.858 GHz (`wns=-0.09`, `tns=-13.11`, 57,944 um^2, 0 DRC, route 48s→74s), confirming ~1.96 GHz is the single-Vt Nangate45 physical ceiling. RTL wins carried forward to Q.4.

### 2. Q.4: 256-Core ASAP7 7 nm Node Timing Closure
- Goal: Close 8-stage + `BTB=16` + `sramDiv=3` + multi-Vt + `TNS_END_PERCENT=100` at >= 2.5-3.5 GHz.
- Tile run (`CLOCK_PERIOD=350`, **RVT only** because `ASAP7_VT_MODE` wasn't in `ORFS_EXTRA_ARGS`): **2,588.16 MHz** (`wns=-36.37 ps`, 6,443 um^2, 35% util, 0 DRC, VDD 0.76%, VSS 0.84%, `sram_clk` MET +170.15 ps); crit path inside `mesh_router.in_buf_e -> in_buf_n` (CPU core already >2.6 GHz!).
- Next: Added `ASAP7_VT_MODE` to `ORFS_EXTRA_ARGS` in `Makefile`. Re-run `asap7-node256-tile-flow` with `ASAP7_VT_MODE=mixed`, then `asap7-supertile16-flow` and `asap7-node256-flow`.

### 3. Phase 5 Closeout Questions (Section 4.7)
- [ ] Evaluate whether `os_main_thin.a4` is still needed now that BootOS boots from ThinServer.
- [ ] Audit docs for building configurations, generating reports, and interpreting report metrics.
- [ ] Audit codebase/docs for any missed Mr OS version 0.2 bumps.
- [ ] Verify whether a Make target exists (and is documented) to launch ThinServer + emulated Mr OS boot.
- [ ] Check if `local.mk` (gitignored, with checked-in template) can replace repeated CLI Make variables.

## Phase 5 Exit Verification
- Keep green: `make apps`, `make test-rohd`, `make test-act4c`, `make test-fp16`, `make test-mesh2d`, `make test-os`, `make tapeout-verify`, `make hw-soak-selftest`, `make orfs-preflight`.
