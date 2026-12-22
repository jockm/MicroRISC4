# Active Work: Phase 6 — Track 6.3 (Resident `ASM.PRG` / `ACT4C.PRG` Multi-Pass Study)

Roadmap: `Documentation/road_to_phase6.md` (fast local wins first; Pano G2 deferred to Phase 7).

## Current Step: 6.3a — Current Headroom Measurement
- Goal: Measure binary sizes, BSS headroom below `ASP = 0xFAFF`, symbol-table caps, and compile/assemble time on representative programs (including self-hosting workloads) for `ASM.PRG` and `ACT4C.PRG`.
- Verify: Recorded benchmark table and Go/No-Go memo before touching production compiler/assembler binaries.

## Upcoming Phase 6 Queue
1. **6.3** `ASM.PRG` / `ACT4C.PRG` multi-pass refactor study (Go/No-Go memo)
2. **6.4** `FP8x2` / `FP8` & `BF16` (+ vector/matrix sizing decision)
3. **6.5** 256-core ASAP7 inter-tile + inter-supertile skid buffers & PDN closure (>=2.5 GHz, 0 DRC, IR <5%)

## Baseline Exit Verification (keep green)
- `make apps`, `make test-rohd`, `make test-act4c`, `make test-fp16`, `make test-mesh2d`, `make test-os`, `make tapeout-verify`, `make hw-soak-selftest`, `make orfs-preflight`, `make asic-node256-check`.
