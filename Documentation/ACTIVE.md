# Active Work: Phase 6 — Track 6.2 (Code Cleanup & Constant Hygiene)

Roadmap: `Documentation/road_to_phase6.md` (fast local wins first; Pano G2 deferred to Phase 7).

## Current Step: 6.2a — OS Constant Consolidation
- Goal: Audit `mr4src/act4/os/*.a4` and `mr4src/act4/apps/*.a4` for hardcoded syscall IDs, MMIO addresses, buffer sizes, and exit codes; move shared OS constants into `mr4src/act4/lib/sys.a4`.
- Verify: `make apps`, `make test-os`, `make test-act4c`.

## Upcoming Phase 6 Queue
1. **6.2** Code cleanup, constants into `sys.a4`, `make analyze` warnings & `_f16_min` fix
2. **6.3** `ASM.PRG` / `ACT4C.PRG` multi-pass refactor study (Go/No-Go memo)
3. **6.4** `FP8x2` / `FP8` & `BF16` (+ vector/matrix sizing decision)
4. **6.5** 256-core ASAP7 inter-tile + inter-supertile skid buffers & PDN closure (>=2.5 GHz, 0 DRC, IR <5%)

## Baseline Exit Verification (keep green)
- `make apps`, `make test-rohd`, `make test-act4c`, `make test-fp16`, `make test-mesh2d`, `make test-os`, `make tapeout-verify`, `make hw-soak-selftest`, `make orfs-preflight`, `make asic-node256-check`.
