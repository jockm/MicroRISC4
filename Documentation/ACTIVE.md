# Active Work: Phase 6 — Track 6.1 (ROHD Modernization)

Roadmap: `Documentation/road_to_phase6.md` (fast local wins first; Pano G2 deferred to Phase 7).

## Current Step: 6.1b — Memory Simulation & Tooling Evaluation
- Goal: Benchmark pure-ROHD memory simulation speed vs Icarus/Verilator co-sim; check whether compiled `iverilog` fallbacks are still needed and evaluate debugger / waveform viewer ergonomics.
- Verify: `make test-rohd`, benchmark numbers recorded in decision memo.

## Upcoming Phase 6 Queue
1. **6.1** ROHD / `rohd_hcl` / `rohd_vf` audit & memory sim benchmark
2. **6.2** Code cleanup, constants into `sys.a4`, `make analyze` warnings & `_f16_min` fix
3. **6.3** `ASM.PRG` / `ACT4C.PRG` multi-pass refactor study (Go/No-Go memo)
4. **6.4** `FP8x2` / `FP8` & `BF16` (+ vector/matrix sizing decision)
5. **6.5** 256-core ASAP7 inter-tile + inter-supertile skid buffers & PDN closure (>=2.5 GHz, 0 DRC, IR <5%)

## Baseline Exit Verification (keep green)
- `make apps`, `make test-rohd`, `make test-act4c`, `make test-fp16`, `make test-mesh2d`, `make test-os`, `make tapeout-verify`, `make hw-soak-selftest`, `make orfs-preflight`, `make asic-node256-check`.
