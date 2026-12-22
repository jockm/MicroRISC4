# Active Work: Phase 6 — Track 6.5 (256-Core ASAP7 Timing & PDN Closure)

Roadmap: `Documentation/road_to_phase6.md` (fast local wins first; Pano G2 deferred to Phase 7).

## Current Step: 6.5d — Move Inter-Supertile Skid Buffers Inside Level-1 `mr4_supertile_4x4` (optional next spin)
- Goal: Remote ORFS run (`0e07956`) achieved **0 DRC** and **`54.1 ps` datapath delay**, but placing 192 loose `RegisteredNocHop`s at Level-2 caused **`2,944.9 ps` CTS skew** (`sthop` 5.31 ns vs macro 2.36 ns → `387.01 MHz`) and 28 GB PSM OOM. Moving those skid buffers **inside** `Mr4Supertile4x4` eliminates loose Level-2 FFs (cutting routing time, RAM, and CTS skew). Also remaining in Phase 6: ACT4C `fp8`/`fp8x2`/`bf16` syntax + `SPEC.md` / compiler manual updates (6.4b/c).
- Verify: `make asic-node256-check`, `make asic-node256-verilator`, and Phase 6 exit suite.

## Upcoming Phase 6 Queue
1. **6.5** 256-core ASAP7 inter-tile + inter-supertile skid buffers & PDN closure (>=2.5 GHz, 0 DRC, IR <5%)
2. **Exit Verification:** Full baseline suite green (`make apps`, `test-rohd`, `test-act4c`, `test-fp16`, `test-mesh2d`, `test-os`, `tapeout-verify`, `hw-soak-selftest`, `orfs-preflight`, `asic-node256-check`).

## Baseline Exit Verification (keep green)
- `make apps`, `make test-rohd`, `make test-act4c`, `make test-fp16`, `make test-mesh2d`, `make test-os`, `make tapeout-verify`, `make hw-soak-selftest`, `make orfs-preflight`, `make asic-node256-check`.
