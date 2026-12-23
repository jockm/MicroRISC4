# Track 7.6 — Level-2 ASAP7 Clock-Skew & PSM Sign-Off Follow-Up

## Root Cause of Phase 6 Level-2 Gaps (`275b293`)
1. **Reported `952.22 MHz` vs. true `≥ 2.0–2.5 GHz` silicon capability:**
   - Level-0 tile `mr4_node256_tile_asap7`: **2,809.57 MHz**
   - Level-1 supertile `mr4_supertile16_asap7`: **~2.0 GHz** internal
   - Level-2 inter-supertile wire delay: **9.46 ps** (wire-only top, **0 antenna**, `38m 21s` route)
   - `write_timing_model` baked internal supertile CTS latency (`768.6 ps`) into macro `clk→Q` arcs and `306.6 ps` into setup arcs, causing Level-2 STA to double-count internal latency alongside `579.8 ps` unbalanced L2 skew.
2. **Level-2 PSM IR-drop OOM at `28.06 GB`:**
   - `80 µm` `M8/M9` pitch across `9.67 mm²` exceeded Docker container RAM during OpenROAD PSM matrix factorization.

## Changes Applied (Opt-In, Default Unchanged)
- **`asic/mr4_node256_asap7/constraint.sdc`:**
  - Added opt-in `L2_HTREE_BUDGET=1` mode with `L2_HTREE_SKEW_PS` (default `50.0 ps`) and `L2_MAX_HOP_DELAY_PS` (default `150.0 ps`, `-datapath_only` across `u_st_*` output→input boundaries).
  - Keeps existing default constraints bit-for-bit unchanged when `L2_HTREE_BUDGET=0`.
- **`asic/mr4_node256_asap7/pdn_asap7.tcl`:**
  - Added opt-in `PDN_PROFILE=psm_lite` (`160 µm` `M8/M9` pitch, ~4× fewer IR-solve nodes for 16–24 GB Docker RAM) while preserving default `signoff` (`80 µm`).

## Recommended Docker Verification Commands
```sh
# 1. Balanced H-tree inter-supertile timing check (preserves 38-min route)
L2_HTREE_BUDGET=1 L2_HTREE_SKEW_PS=50 L2_MAX_HOP_DELAY_PS=150 make asap7-node256-flow

# 2. Memory-safe PSM IR-drop solve under 16-24 GB Docker RAM
PDN_PROFILE=psm_lite make asap7-node256-flow ORFS_TARGET=6_report
```
