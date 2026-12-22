# Active Work: Phase 6 — Track 6.5 (256-Core ASAP7 Timing & PDN Closure)

Roadmap: `Documentation/road_to_phase6.md` (fast local wins first; Pano G2 deferred to Phase 7).

## Current Step: 6.5a — Registered Skid Buffers (Inter-Tile & Inter-Supertile)
- Goal: Reuse the 1-deep registered skid-buffer pattern from `hdl/mr4/lib/mesh_router.dart` on both inter-tile NoC links inside `Mr4Supertile4x4` and inter-supertile NoC links + boot-wave outputs inside `Mr4Node256` (`hdl/mr4/lib/mr4_node256.dart`), gated behind `--pipeline-noc-hops` in `generate_asic_node256.dart` / `Makefile`.
- Verify: `make asic-node256-check`, `make asic-node256-verilator`, `make test-rohd`.

## Upcoming Phase 6 Queue
1. **6.5** 256-core ASAP7 inter-tile + inter-supertile skid buffers & PDN closure (>=2.5 GHz, 0 DRC, IR <5%)
2. **Exit Verification:** Full baseline suite green (`make apps`, `test-rohd`, `test-act4c`, `test-fp16`, `test-mesh2d`, `test-os`, `tapeout-verify`, `hw-soak-selftest`, `orfs-preflight`, `asic-node256-check`).

## Baseline Exit Verification (keep green)
- `make apps`, `make test-rohd`, `make test-act4c`, `make test-fp16`, `make test-mesh2d`, `make test-os`, `make tapeout-verify`, `make hw-soak-selftest`, `make orfs-preflight`, `make asic-node256-check`.
