# Phase 8 Roadmap Log

- **8.1a**: Added `cap2Conveyor` (`CPU_CAPS2.b1`), `CONV_CTRL/STAT/BASE/EPOCH` (`0x002C–0x002F`), `CpuConfig.enableConveyor` (default `false`) + `conveyorWords` (`1024`, pinned `0xFC00–0xFFFF`), and `ConveyorRing` (`--enable-conveyor` / `--conveyor-words`) in `tools/mr4sim.py`; `dart analyze` **0 issues**, 4-core zero-copy ring rotation parity **PASS**.
