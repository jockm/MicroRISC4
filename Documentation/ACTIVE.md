# Active Work: Phase 7 — Track 7.2 / 7.3

Roadmap: `Documentation/road_to_phase7.md` (Phase 7 log at `Documentation/Archived/Roadmap_Phase7_Log.md`).

## Current Step: 7.2c (Optional) / 7.3a — Lightweight TCP/IP Stack Design
- **Pending live sweep (user/Docker):** Run `python3 tools/sweep_asap7_pareto.py --level tile --vts rvt,lvt --freqs-mhz 500,1000,2000 --execute` to populate concrete ASAP7 MHz / mW / W-per-core Pareto numbers.
- **Next coding track (7.3a):** Design modular `mr4src/act4/os/os_tcp.a4` (IPv4 + ARP + ICMP + UDP demux + RFC 9293-subset TCP, 4–8 sockets, fixed MSS) alongside existing UDP ThinServer (`os_eth.a4`) and `SYS_NET_*` extensions in `os_syscall.a4`.

## Completed in Phase 7
- **7.1 Core Sleep & Event-Driven Wake-Up (`f57dc36`, `77db85d`):** `CpuConfig.enableSleep`, `CPU_CAPS2.b0`, `PWR_CTRL` (`0x001F`), `ClockGate`, accelerator gating, `mr4sim.py --enable-sleep`, `worker_stub.asm`; **116/116** ROHD, **9/9** `test_act4c.py`, **25/25** `test_os.py`.
- **7.2a/7.2b Dual Profile & Opt-In RTL Power Cuts (`200a0c8`):** `POWER_PROFILE=perf|balanced|lowpower`, `tools/sweep_asap7_pareto.py`, `CpuConfig.enableLowPower`, ALU operand isolation, `Mr4MeshRouter` zero-toggle idle hold; `orfs-preflight` **15/15**, **117/117** ROHD.

## Upcoming Phase 7 Queue
1. **7.2c** DVFS / MTCMOS / 45 nm ceiling notes (+ live ASAP7 Pareto sweep when Docker available)
2. **7.3** Lightweight TCP/IP stack (`os_tcp.a4`, 4–8 sockets) alongside UDP ThinServer
3. **7.4** Pano Logic G2 port (Ethernet + max cores)
4. **7.5** Memory Conveyor scoping memo (for Phase 8)
5. **7.6** Level-2 ASAP7 H-tree clock-skew & PSM sign-off follow-up

## Baseline Exit Verification (keep green)
- `make apps`, `make test-rohd`, `make test-act4c`, `make test-fp16`, `make test-mesh2d`, `make test-os`, `make tapeout-verify`, `make hw-soak-selftest`, `make orfs-preflight`, `make asic-node256-check`.
