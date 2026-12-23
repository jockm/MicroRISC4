# Active Work: Phase 7 — Track 7.2 (Low-Power Dual Profile & Vt×Freq Pareto)

Roadmap: `Documentation/road_to_phase7.md` (Phase 7 log at `Documentation/Archived/Roadmap_Phase7_Log.md`).

## Current Step: 7.2a — Dual Build Profiles (`perf` vs `balanced` vs `lowpower`)
- Goal: Parameterize `Makefile` / ORFS configs with explicit `POWER_PROFILE=perf|balanced|lowpower` (preserving all existing max-speed targets untouched), and prepare ASAP7 Vt (`rvt`/`lvt`/`mixed`/`slvt`) × frequency (`250 MHz`–`2.5 GHz`) sweep at Level-0 (`mr4_node256_tile_asap7`) and Level-1 (`mr4_supertile16_asap7`).
- Verify: `make orfs-preflight`, recorded MHz / mW / perf-per-watt / leakage Pareto table vs USB-PD 5–10 W nominal / 15–27 W max envelope.

## Completed in Phase 7
- **7.1 Core Sleep & Event-Driven Wake-Up (`7.1a` / `7.1b` `f57dc36` / `7.1c`):** Opt-in `CpuConfig.enableSleep` (default `false`), `CPU_CAPS2.b0`, `PWR_CTRL` (`0x001F`), `ClockGate`, sub-block gating, `mr4sim.py --enable-sleep`, `worker_stub.asm` sleep; **116/116** ROHD, **9/9** `test_act4c.py`, **25/25** `test_os.py`.

## Upcoming Phase 7 Queue
1. **7.2** Low-power dual profile (`perf` vs `lowpower`), ASAP7 Vt×freq Pareto & opt-in RTL power cuts
2. **7.3** Lightweight TCP/IP stack (`os_tcp.a4`, 4–8 sockets) alongside UDP ThinServer
3. **7.4** Pano Logic G2 port (Ethernet + max cores)
4. **7.5** Memory Conveyor scoping memo (for Phase 8)
5. **7.6** Level-2 ASAP7 H-tree clock-skew & PSM sign-off follow-up

## Baseline Exit Verification (keep green)
- `make apps`, `make test-rohd`, `make test-act4c`, `make test-fp16`, `make test-mesh2d`, `make test-os`, `make tapeout-verify`, `make hw-soak-selftest`, `make orfs-preflight`, `make asic-node256-check`.
