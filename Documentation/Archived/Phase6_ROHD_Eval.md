# Phase 6 — Track 6.1 Decision Memo (ROHD 0.7.7 Modernization)

## 6.1b — Memory Simulation & Tooling Evaluation

### Benchmark: 20,000-cycle Synchronous Memory Stress (macOS arm64)

| Engine / Model | Depth | Compile | Run Walltime | Throughput |
| --- | ---: | ---: | ---: | ---: |
| Pure ROHD 0.7.7 (`TdpBram`) | 2048×16 | 0 ms | 296.8 ms | **67.4 kHz** |
| Pure ROHD 0.7.7 (`TdpBram`) | 65536×16 | 0 ms | 274.2 ms | **72.9 kHz** |
| Pure ROHD 0.7.7 (`AsicSinglePortSramAdapter`) | 2048×16 | 0 ms | 266.6 ms | **75.0 kHz** |
| Icarus Verilog 14.0 (`iverilog`/`vvp`) | 2048×16 | 69.4 ms | 66.1 ms | **302.8 kHz** |
| Verilator 5.053 (`--binary --timing`) | 2048×16 | 5,966.4 ms | 5.0 ms internal / 120.0 ms proc | **4,000 kHz** (internal) |

### Findings & Decisions

1. **Keep pure-ROHD behavioral memories (`Uint16List`) as default for unit/integration tests.**
   - `TdpBram` shows $O(1)$ scaling from 2K to 64K words (~67–75 kHz) with zero compile latency, and ROHD 0.7.7's dirty-only `previousValue` tracking eliminates quadratic tick overhead in multi-test files.
   - For short runs (<~20k cycles), pure ROHD avoids Icarus/Verilator compile overhead entirely.
2. **Keep `iverilog` and `verilator` for 4-state `-DSYNTHESIS` & large multi-core runs.**
   - `iverilog`/`vvp` is still required for 4-state `0xDEAD` / `X`-propagation gate/RTL preflight (`asic-*-sim`, post-route GLS) and `rohd_cosim` lockstep checks.
   - `verilator` is ~50× faster internally than pure ROHD (4 MHz vs 75 kHz) once compiled (~6 s), making it the clear choice for 16-tile / 256-core full-chip simulations (`asic-mesh-verilator`, `asic-node256-verilator`).
3. **Waveform & Debugger Tooling (ROHD 0.7.7):**
   - `WaveDumper` was removed in 0.7.0; use `Module.dumpWaves()` (VCD) or ROHD 0.7's new compact **FST** waveform capture + query API, both natively supported by the installed **GTKWave v4.0.0-prealpha**.
   - Source tracing / **FLC** sidecars allow Dart ↔ SystemVerilog cross-probing during ASIC/timing debug.
   - The DevTools live debugger moved to opt-in `rohd_live_debugger`; do **not** add it as a permanent dependency in `pubspec.yaml` (add ad-hoc only when interactively debugging complex FSMs).

## 6.1c — `rohd_hcl` & `rohd_vf` Adoption Audit

### `rohd_hcl 0.3.5` Component Audit

| Custom Component | File | `rohd_hcl` Equivalent | Decision | Rationale |
| --- | --- | --- | --- | --- |
| `NocFifoRam` | `hdl/mr4/lib/noc_router.dart` | `Fifo` / `ReadyValidFifo` | **Keep custom** | Needs ECP5 `ram_style = "distributed"` LUTRAM, `(* keep_hierarchy = "true" *)`, and clean ASIC wrapper. |
| `SdramBurstArbiter` / `Mr4MeshRouter` RR | `cache_subsystem_top.dart`, `mesh_router.dart` | `MaskRoundRobinArbiter` / `RotateRoundRobinArbiter` | **Keep custom** | `Mr4MeshRouter` requires timing-critical one-hot grants strictly independent of `outReady` (zero ready→valid loops for 2.5+ GHz ASAP7). |
| `KoggeStoneAdder16` | `hdl/mr4/lib/prefix_adder.dart` | `arithmetic/prefix_networks` | **Keep custom** | Simultaneously emits `sum` and `sumInv` (XNOR, zero trailing inverter delay) with `inCin` folded into Stage 0 and 1-gate OR-propagate `pCarry`. |
| `ResetRepeater`, `KeepSyncReg`, `KeepConstSyncReg` | `hdl/mr4/lib/reset_repeater.dart` | `clocking/cdc/synchronizer` | **Keep custom** | Requires `(* keep_hierarchy = "true" *)` and `(* keep, syn_preserve, dont_touch *)` so Yosys `opt_merge` preserves per-core repeaters. |
| *(Future)* FP8 / BF16 math | Track 6.4 | `arithmetic/floating_point` | **Evaluate in 6.4** | Good reference/candidate for `FloatingPointAdder`, `FloatingPointMultiplier`, `FloatingPointConverter`. |
| *(Future)* NoC skid buffers | Track 6.5 | `ReadyValidElasticPipeline` / `ReadyValidRegister` | **Evaluate in 6.5** | Compare against the proven 1-deep skid-buffer pattern in `mesh_router.dart`. |

### `rohd_vf 0.7.0` Prototype & Recommendation

- Added `rohd_vf: ^0.7.0` to `dev_dependencies` in `hdl/mr4/pubspec.yaml`.
- Implemented `hdl/mr4/test/mesh_router_vf_test.dart` (`Env` / `Sequencer` / `Driver` / `Monitor` / `Scoreboard`) verifying **64 flits** West→East across `Mr4MeshRouter(pipelineRouter: true)` under deterministic pseudo-random `eOutReady` backpressure (**PASS**, 0 dropped / mismatched / duplicate flits, 0 analyzer issues).
- **Recommendation:** Adopt `rohd_vf` selectively for protocol-heavy verification (NoC routers, cache coherence, RGMII MAC) where scoreboarding and ready/valid backpressure add high value; keep lightweight direct-pin Dart tests for simple unit modules.
