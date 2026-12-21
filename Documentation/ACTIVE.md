# Active Work: MicroRISC4 Phase 5 Closeout

## Remaining Tasks

### 1. Q.3a-revisit: Nangate 45 nm >= 2.1 GHz
- Goal: Re-run `nangate45` with `b031dac` + ID/RF/L0-tag flattening to clear 2.1-2.5 GHz.
- Latest run (`CLOCK_PERIOD=0.45`, `sramDiv=4`): 1.870 GHz (`wns=-0.08`, `tns=-14.20`, 58,321 um^2, 0 DRC, `sram_clk` MET +0.65 ns); both `id_slot_q` & `rf_rl_q` cleared, new crit path `a_tag_s1_addr_q[2] -> a_tag_s1_valid_q` (`0.71 ns`).
- Next: Fix applied (moved L0 tag compare to Stage 1 -> 4-bit `l0HitBankQ`, -40 FFs, folded `aTagS1NextValid` in `hdl/mr4/lib/multicycle_sram.dart`; `asic-fakeram-check`/`sim` & tests PASS). Re-run `asic-fakeram-flow` on Docker host.

### 2. Q.4: 256-Core ASAP7 7 nm Node Timing Closure
- Goal: Port Q.1-Q.3 improvements (8-stage, `sramDiv=3`, multi-Vt, `TNS_END_PERCENT=100`) + pipelined inter-supertile hops into `generate_asic_node256.dart` to close at >= 2.5-3.5 GHz.
- Last run baseline (Phase 4 4-stage tile, 0 DRC):
  - `mr4_node256_tile_asap7`: 2502.60 MHz (wns 0.00)
  - `mr4_supertile16_asap7`: 1000.97 MHz (wns -499.03)
  - `mr4_node256_asap7`: 768.24 MHz (wns -801.67, VSS IR drop 28.77%)
- Commands: `make asic-node256-check`, then `make asap7-node256-tile-flow && make asap7-supertile16-flow && make asap7-node256-flow`.

### 3. Phase 5 Closeout Questions (Section 4.7)
- [ ] Evaluate whether `os_main_thin.a4` is still needed now that BootOS boots from ThinServer.
- [ ] Audit docs for building configurations, generating reports, and interpreting report metrics.
- [ ] Audit codebase/docs for any missed Mr OS version 0.2 bumps.
- [ ] Verify whether a Make target exists (and is documented) to launch ThinServer + emulated Mr OS boot.
- [ ] Check if `local.mk` (gitignored, with checked-in template) can replace repeated CLI Make variables.

## Phase 5 Exit Verification
- Keep green: `make apps`, `make test-rohd`, `make test-act4c`, `make test-fp16`, `make test-mesh2d`, `make test-os`, `make tapeout-verify`, `make hw-soak-selftest`, `make orfs-preflight`.
