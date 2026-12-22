# Active Work: Phase 6 — Track 6.5 (256-Core ASAP7 Timing & PDN Closure)

Roadmap: `Documentation/road_to_phase6.md` (fast local wins first; Pano G2 deferred to Phase 7).

## Current Step: 6.5c — 3-Level ASAP7 ORFS Run (Docker Host)
- Goal: Local `make asic-node256-verilator ASIC_NODE256_PIPE_HOPS=1` is **PASS** (0 drops, exact 36-cycle Boot Wave). Run `asap7-node256-tile-flow`, `asap7-supertile16-flow`, and `asap7-node256-flow` (`ASIC_NODE256_PIPE_HOPS=1 ASAP7_VT_MODE=mixed`, ~2.5 h / ~27.5 GB RAM) on the Docker host to verify >=2.5 GHz, 0 DRC, IR <5%.
- Verify: Record Level-0/1/2 frequency, DRC, and VDD/VSS IR drop from ORFS reports, then run Phase 6 exit suite.

## Upcoming Phase 6 Queue
1. **6.5** 256-core ASAP7 inter-tile + inter-supertile skid buffers & PDN closure (>=2.5 GHz, 0 DRC, IR <5%)
2. **Exit Verification:** Full baseline suite green (`make apps`, `test-rohd`, `test-act4c`, `test-fp16`, `test-mesh2d`, `test-os`, `tapeout-verify`, `hw-soak-selftest`, `orfs-preflight`, `asic-node256-check`).

## Baseline Exit Verification (keep green)
- `make apps`, `make test-rohd`, `make test-act4c`, `make test-fp16`, `make test-mesh2d`, `make test-os`, `make tapeout-verify`, `make hw-soak-selftest`, `make orfs-preflight`, `make asic-node256-check`.
