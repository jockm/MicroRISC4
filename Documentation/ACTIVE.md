# Active Work: Phase 6 — Track 6.4 (New Floating-Point Types: `FP8x2` / `FP8` & `BF16`)

Roadmap: `Documentation/road_to_phase6.md` (fast local wins first; Pano G2 deferred to Phase 7).

## Current Step: 6.4a — Format & Config Design
- Goal: Define exact `FP8` encoding (OCP `E4M3` / `E5M2`), `BF16` semantics, MMIO register layout (matching `Fpu16Accelerator` / `Fp4x4Accelerator` conventions), CPU capability bits, and vector/matrix sizing decision; record Posit/LNS feasibility note.
- Verify: Design spec agreed before RTL/compiler implementation in 6.4b.

## Upcoming Phase 6 Queue
1. **6.4** `FP8x2` / `FP8` & `BF16` (+ vector/matrix sizing decision)
2. **6.5** 256-core ASAP7 inter-tile + inter-supertile skid buffers & PDN closure (>=2.5 GHz, 0 DRC, IR <5%)

## Baseline Exit Verification (keep green)
- `make apps`, `make test-rohd`, `make test-act4c`, `make test-fp16`, `make test-mesh2d`, `make test-os`, `make tapeout-verify`, `make hw-soak-selftest`, `make orfs-preflight`, `make asic-node256-check`.
