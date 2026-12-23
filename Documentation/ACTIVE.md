# Active Work: Phase 7 — Track 7.1 (Core Sleep & Event-Driven Wake-Up)

Roadmap: `Documentation/road_to_phase7.md` (Phase 6 archived at `Documentation/Archived/road_to_phase6.md`).

## Current Step: 7.1a — Sleep Architecture & Config Design
- Goal: Define software-triggered sleep interface (`PWR_CTRL` MMIO or idle instruction), wake sources (Trap 14 / NoC Mailbox, UART RX, optional timer), `CpuConfig.enableSleep` (default `false`), and `CPU_CAPS2.b0` capability bit.
- Verify: Design spec agreed before implementing clock-gated sleep RTL (`7.1b`) and Mr OS worker sleep (`7.1c`).

## Upcoming Phase 7 Queue
1. **7.1** Core sleep & event-driven wake-up (`enableSleep`, Trap-14 wake, sub-block gating)
2. **7.2** Low-power dual profile (`perf` vs `lowpower`), ASAP7 Vt×freq Pareto (5–10 W nominal / 15–27 W USB-PD)
3. **7.3** Lightweight TCP/IP stack (`os_tcp.a4` / optional net worker, 4–8 sockets) alongside UDP ThinServer
4. **7.4** Pano Logic G2 port (Ethernet + max cores)
5. **7.5** Memory Conveyor scoping memo (for Phase 8)
6. **7.6** Level-2 ASAP7 H-tree clock-skew & PSM sign-off follow-up

## Baseline Exit Verification (keep green)
- `make apps`, `make test-rohd`, `make test-act4c`, `make test-fp16`, `make test-mesh2d`, `make test-os`, `make tapeout-verify`, `make hw-soak-selftest`, `make orfs-preflight`, `make asic-node256-check`.
