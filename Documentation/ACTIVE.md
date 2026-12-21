# Active Work: MicroRISC4 Phase 5 Closeout

## Remaining Tasks

### 1. Q.3a-revisit: Nangate 45 nm >= 2.1 GHz (Closed at Physical Ceiling)
- Best run (`CLOCK_PERIOD=0.45`, `sramDiv=4`, `61%` util): **1.956 GHz** (`wns=-0.06`, `tns=-8.67`, 57,460 um^2, 0 DRC, `VDD` 1.18%, `VSS` 0.95%, `sram_clk` MET +0.65 ns).
- Tight-die test (`344x240`, `79%` util, explicit top-edge macros): 1.858 GHz (`wns=-0.09`, `tns=-13.11`, 57,944 um^2, 0 DRC, route 48s→74s), confirming ~1.96 GHz is the single-Vt Nangate45 physical ceiling. RTL wins carried forward to Q.4.

### 2. Q.4: 256-Core ASAP7 7 nm Node Timing Closure
- Goal: Close 8-stage + `BTB=16` + `sramDiv=3` + multi-Vt + `TNS_END_PERCENT=100` at >= 2.5-3.5 GHz.
- Status: Q.1-Q.3 flags (`--pipeline-depth`, `--btb-entries`, `--sram-div`, `--l0-words`), `ASAP7_VT_MODE`, and `TNS_END_PERCENT=100` ported to `generate_asic_node256.dart`, `Makefile`, and all 3 `asic/mr4_*_asap7/config.mk`. `make asic-node256-check` **PASS** (3 configs, 0 errors/warnings).
- Last run baseline (Phase 4 4-stage tile, 0 DRC): tile 2502.60 MHz (`wns=0.00`), supertile 1000.97 MHz (`wns=-499.03`), node256 768.24 MHz (`wns=-801.67`, VSS IR 28.77%).
- Next: Run `asap7-node256-tile-flow`, `asap7-supertile16-flow`, and `asap7-node256-flow` on Docker host with `ASIC_PIPELINE_DEPTH=8 ASIC_BTB_ENTRIES=16 ASIC_SRAM_DIV=3 ASAP7_VT_MODE=mixed`.

### 3. Phase 5 Closeout Questions (Section 4.7)
- [ ] Evaluate whether `os_main_thin.a4` is still needed now that BootOS boots from ThinServer.
- [ ] Audit docs for building configurations, generating reports, and interpreting report metrics.
- [ ] Audit codebase/docs for any missed Mr OS version 0.2 bumps.
- [ ] Verify whether a Make target exists (and is documented) to launch ThinServer + emulated Mr OS boot.
- [ ] Check if `local.mk` (gitignored, with checked-in template) can replace repeated CLI Make variables.

## Phase 5 Exit Verification
- Keep green: `make apps`, `make test-rohd`, `make test-act4c`, `make test-fp16`, `make test-mesh2d`, `make test-os`, `make tapeout-verify`, `make hw-soak-selftest`, `make orfs-preflight`.
