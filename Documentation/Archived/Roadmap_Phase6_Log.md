# Phase 6 Roadmap Log

- **6.1a (`2725c4a`):** Upgraded `rohd` `0.6.11→0.7.7`, `rohd_hcl` `0.2.1→0.3.5`, `rohd_cosim` `0.3.0→0.4.0`, `rohd_vf` `0.6.0→0.7.0` (+ `rohd_hierarchy 0.1.2`). Migrated `IfBlock→If.block` (2), `generateSynth()→dumpSystemVerilog()` (46), and `Const`-only `mux()→mux<Logic>()` (31).
  - Verify: `dart analyze` 0 errors / 30 warnings / 269 infos (262 newly deprecated `swizzle`), `dart test` **104/105** pass (only pre-existing `_f16_min`), `make asic-fakeram-check` & `make asic-node256-check` (0 err, 0 warn) PASS.
- **6.1b (`87508a3`):** Benchmarked 20k-cycle memory sim: pure ROHD 0.7.7 `67–75 kHz` (`O(1)` 2K→64K), Icarus 14.0 `302.8 kHz` (`69 ms` compile), Verilator 5.053 `4,000 kHz` internal (`6.0 s` compile). Decision memo in `Documentation/Archived/Phase6_ROHD_Eval.md`.
- **6.1c (uncommitted):** Audited `rohd_hcl 0.3.5` (keep custom FIFO/arbiter/adder/reset-repeater for synthesis & timing; evaluate `floating_point` in 6.4 & `ReadyValidElasticPipeline` in 6.5). Added `rohd_vf: ^0.7.0` dev_dep + `hdl/mr4/test/mesh_router_vf_test.dart` (64 flits under backpressure: PASS, 0 analyzer issues, `make asic-node256-check` PASS).
