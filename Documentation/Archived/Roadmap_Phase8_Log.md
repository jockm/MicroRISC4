# Phase 8 Roadmap Log

- **8.1a** (`e7ee346`): Added `cap2Conveyor` (`CPU_CAPS2.b1`), `CONV_CTRL/STAT/BASE/EPOCH` (`0x002C–0x002F`), `CpuConfig.enableConveyor` (default `false`) + `conveyorWords` (`1024`, pinned `0xFC00–0xFFFF`), and `ConveyorRing` (`--enable-conveyor` / `--conveyor-words`) in `tools/mr4sim.py`; `dart analyze` **0 issues**, 4-core zero-copy ring rotation parity **PASS**.
- **8.1b/8.1c**: Added `ConveyorUnit` + wired-AND `ConveyorBarrier` (`hdl/mr4/lib/conveyor_unit.dart`), `hdl/mr4/test/conveyor_unit_test.dart` (**2/2** pass, `dart analyze` **0 issues**), `lib/conveyor.a4` helper library, and `mr4src/act4/apps/convdemo.a4` (`build/os/convdemo.prg` built cleanly via `./mbuild`).
