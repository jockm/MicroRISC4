# Active Work: Phase 6 — Track 6.4 (New Floating-Point Types: `FP8x2` / `FP8` & `BF16`)

Roadmap: `Documentation/road_to_phase6.md` (fast local wins first; Pano G2 deferred to Phase 7).

## Current Step: 6.4b — `FP8x2` & `BF16` Hardware Accelerators, `mr4sim` Parity & ACT4 Support
- Goal: Implement optional `Fp8x2Accelerator` (`enableFp8`, `0x0050–0x0054`, `CPU_CAPS.b14`) and `Bf16Accelerator` (`enableBf16`, `0x0058–0x005C`, `CPU_CAPS.b15`) per `Documentation/Archived/Phase6_FP8_BF16_Design.md`, wire into `CpuCore`, add `mr4sim.py` behavioral parity, and add ROHD tests (`6.4c`).
- Verify: `make analyze`, `make test-rohd`, `make asic-node256-check`.

## Upcoming Phase 6 Queue
1. **6.4** `FP8x2` / `FP8` & `BF16` (+ vector/matrix sizing decision)
2. **6.5** 256-core ASAP7 inter-tile + inter-supertile skid buffers & PDN closure (>=2.5 GHz, 0 DRC, IR <5%)

## Baseline Exit Verification (keep green)
- `make apps`, `make test-rohd`, `make test-act4c`, `make test-fp16`, `make test-mesh2d`, `make test-os`, `make tapeout-verify`, `make hw-soak-selftest`, `make orfs-preflight`, `make asic-node256-check`.
