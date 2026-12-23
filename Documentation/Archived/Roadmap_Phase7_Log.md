# Phase 7 Roadmap Log

- **7.1a** (approved): Core sleep design — opt-in `CpuConfig.enableSleep` (default `false`), `CPU_CAPS2.b0` (`0x0001`), single `PWR_CTRL` (`0x001F`), race-free wake (`NoC RX` + `Trap 14` + `UART RX` + optional `wake_timer`), event-driven gating for all optional accelerators.
- **7.1b** (`f57dc36`): Implemented `ClockGate`, core/accelerator gating in `CpuCore`, `rxNotEmpty` tile wiring (`Mr4MeshTile`/`Mr4Tile`), `mr4sim.py --enable-sleep` parity, and `sleep_wake_test.dart`; **116/116** ROHD tests passing, `dart analyze` 0 err / 0 warn.
- **7.1c**: Integrated opt-in sleep in `worker_stub.asm` (`CPU_CAPS2.b0` guard -> `PWR_CTRL = 0x0007`); verified `test_act4c.py` **9/9**, `test_os.py` **25/25** (incl. Stage-7 bootstrap), and live `mr4sim.py --enable-sleep` worker sleep/wake (`sleep_cycles=322`, Trap-14 + NoC RX wake).
