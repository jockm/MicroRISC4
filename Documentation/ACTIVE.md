# Active Work: Phase 7 — Track 7.1 (Core Sleep & Event-Driven Wake-Up)

Roadmap: `Documentation/road_to_phase7.md` (Phase 6 archived at `Documentation/Archived/road_to_phase6.md`).

## Current Step: 7.1c — Mr OS Scheduler Integration
- Goal: Update `mr4src/asm/worker_stub.asm` `_loader_idle` to check `CPU_CAPS2.b0` (`0x001D`) and sleep via `PWR_CTRL` (`0x001F`: `SLEEP_REQ | WAKE_EN_NOC_RX | WAKE_EN_TRAP14`) instead of spin-polling `0x0023`.
- Verify: `make apps`, `make test-os`, and `mr4sim.py --enable-sleep` wake/doorbell verification with zero regression when `enableSleep=false`.
- Completed: **7.1a** (design spec approved) & **7.1b** (clock-gated sleep RTL, `ClockGate`, sub-block gating, `mr4sim.py --enable-sleep`, **116/116** ROHD tests passing).

## Upcoming Phase 7 Queue
1. **7.1** Core sleep & event-driven wake-up (`enableSleep`, Trap-14 wake, sub-block gating)
2. **7.2** Low-power dual profile (`perf` vs `lowpower`), ASAP7 Vt×freq Pareto (5–10 W nominal / 15–27 W USB-PD)
3. **7.3** Lightweight TCP/IP stack (`os_tcp.a4` / optional net worker, 4–8 sockets) alongside UDP ThinServer
4. **7.4** Pano Logic G2 port (Ethernet + max cores)
5. **7.5** Memory Conveyor scoping memo (for Phase 8)
6. **7.6** Level-2 ASAP7 H-tree clock-skew & PSM sign-off follow-up

## Baseline Exit Verification (keep green)
- `make apps`, `make test-rohd`, `make test-act4c`, `make test-fp16`, `make test-mesh2d`, `make test-os`, `make tapeout-verify`, `make hw-soak-selftest`, `make orfs-preflight`, `make asic-node256-check`.
