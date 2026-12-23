# Active Work: Phase 6 Complete (Tracks 6.1–6.5 Done) — Ready for Phase 7

Roadmap: `Documentation/road_to_phase6.md` (Phase 7: Sleep, Low Power, Pano G2, and 45 nm Fmax notes).

## Current Status
- **6.1–6.4:** Complete & committed (`2725c4a`..`ce2a440`) — ROHD 0.7.7 upgrade, sim benchmark, `rohd_hcl`/`rohd_vf` audit + prototype, OS constant hygiene, 0 `dart analyze` warnings, `_f16_min` fix, multi-pass study, `Fp8x2Accelerator` + `Bf16Accelerator` + ACT4C `fp8`/`fp8x2`/`bf16` + docs.
- **6.5d (`275b293`):** Remote ASAP7 L1+L2 complete — `5_2_route` **38m 21s** (>11× faster), **0 antenna**, **9.46 ps** inter-supertile wire delay, **11.6 mW** L2 top power (28.6× lower), **952.22 MHz** reported (`768.6 ps` baked macro `clk→Q` + `579.8 ps` L2 skew). L2 PSM OOM'd at 28.06 GB (due to `80 µm` PDN grid).

## Next: Phase 7 Follow-ups
- Run baseline exit suite if closing out Phase 6 tag; proceed to Phase 7 (low-power/sleep, Pano G2, H-tree clock balancing for >2.5 GHz L2 STA sign-off).

## Baseline Exit Verification (keep green)
- `make apps`, `make test-rohd`, `make test-act4c`, `make test-fp16`, `make test-mesh2d`, `make test-os`, `make tapeout-verify`, `make hw-soak-selftest`, `make orfs-preflight`, `make asic-node256-check`.
