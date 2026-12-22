# Active Work: Phase 6 — Track 6.2 (Code Cleanup & Constant Hygiene)

Roadmap: `Documentation/road_to_phase6.md` (fast local wins first; Pano G2 deferred to Phase 7).

## Current Step: 6.2b — HDL Hygiene, `make analyze` Warnings & `_f16_min` Fix
- Goal: Fix the pre-existing `test/fpu16_accelerator_test.dart` failure (`_f16_min` undefined symbol in `mr4asm`), clear the 30 `make analyze` warnings in `hdl/mr4/` (and optionally `swizzle`→`concat` infos if low-risk).
- Verify: `make analyze`, `make test-rohd`, `make test-fp16`, `make asic-node256-check`.

## Upcoming Phase 6 Queue
1. **6.2** Code cleanup, constants into `sys.a4`, `make analyze` warnings & `_f16_min` fix
2. **6.3** `ASM.PRG` / `ACT4C.PRG` multi-pass refactor study (Go/No-Go memo)
3. **6.4** `FP8x2` / `FP8` & `BF16` (+ vector/matrix sizing decision)
4. **6.5** 256-core ASAP7 inter-tile + inter-supertile skid buffers & PDN closure (>=2.5 GHz, 0 DRC, IR <5%)

## Baseline Exit Verification (keep green)
- `make apps`, `make test-rohd`, `make test-act4c`, `make test-fp16`, `make test-mesh2d`, `make test-os`, `make tapeout-verify`, `make hw-soak-selftest`, `make orfs-preflight`, `make asic-node256-check`.
