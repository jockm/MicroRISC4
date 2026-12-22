# Active Work: Phase 6 — Track 6.5 (256-Core ASAP7 Timing & PDN Closure)

Roadmap: `Documentation/road_to_phase6.md` (fast local wins first; Pano G2 deferred to Phase 7).

## Current Step: 6.5d — Remote ASAP7 Re-Run (Levels 1 & 2, Wire-Only Top)
- Goal: All local Phase 6 software, RTL, compiler, doc, and Verilator checks are **green**. Pull and re-run **Level-1 (`asap7-supertile16-flow`) and Level-2 (`asap7-node256-flow`)** with `ASIC_NODE256_PIPE_HOPS=1 ASAP7_VT_MODE=mixed` (Level-0 is unchanged!) to verify zero loose top-level FFs eliminate the `2.95 ns` CTS skew and PSM OOM.
- Verify: Record final L1/L2 frequency, DRC, and IR drop; run Phase 6 exit suite if closing Phase 6.

## Upcoming Phase 6 Queue
1. **6.5** 256-core ASAP7 inter-tile + inter-supertile skid buffers & PDN closure (>=2.5 GHz, 0 DRC, IR <5%)
2. **Exit Verification:** Full baseline suite green (`make apps`, `test-rohd`, `test-act4c`, `test-fp16`, `test-mesh2d`, `test-os`, `tapeout-verify`, `hw-soak-selftest`, `orfs-preflight`, `asic-node256-check`).

## Baseline Exit Verification (keep green)
- `make apps`, `make test-rohd`, `make test-act4c`, `make test-fp16`, `make test-mesh2d`, `make test-os`, `make tapeout-verify`, `make hw-soak-selftest`, `make orfs-preflight`, `make asic-node256-check`.
