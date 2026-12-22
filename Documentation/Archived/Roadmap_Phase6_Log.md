# Phase 6 Roadmap Log

- **6.1a (uncommitted):** Upgraded `rohd` `0.6.11→0.7.7`, `rohd_hcl` `0.2.1→0.3.5`, `rohd_cosim` `0.3.0→0.4.0`, `rohd_vf` `0.6.0→0.7.0` (+ `rohd_hierarchy 0.1.2`). Migrated `IfBlock→If.block` (2), `generateSynth()→dumpSystemVerilog()` (46), and `Const`-only `mux()→mux<Logic>()` (31).
  - Verify: `dart analyze` 0 errors / 30 warnings / 269 infos (262 newly deprecated `swizzle`), `dart test` **104/105** pass (only pre-existing `_f16_min`), `make asic-fakeram-check` & `make asic-node256-check` (0 err, 0 warn) PASS.
