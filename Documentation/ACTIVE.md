# Active Work: Phase 7 — Track 7.4 (Pano Logic G2 Port)

Roadmap: `Documentation/road_to_phase7.md` (Phase 7 log at `Documentation/Archived/Roadmap_Phase7_Log.md`).

## Current Step: 7.4a — Pano Logic G2 Board Top, Constraints & Clocking
- Goal: Pin map / `.ucf` constraints, clock PLL, DDR/SRAM interface, and Ethernet PHY (`RGMII`/`MDIO`) bring-up for Pano Logic G2, targeting maximum practical core count and clean timing closure.
- Also pending (user/Docker): Live ASAP7 Pareto sweep (`python3 tools/sweep_asap7_pareto.py --level tile --vts rvt,lvt --freqs-mhz 500,1000,2000 --execute`) and non-sandbox `make test-eth` check for `live_udp_socket_forwarding`.

## Completed in Phase 7
- **7.1 Core Sleep & Wake (`f57dc36`, `77db85d`):** `CpuConfig.enableSleep`, `CPU_CAPS2.b0`, `PWR_CTRL` (`0x001F`), `ClockGate`, accelerator gating, `mr4sim.py --enable-sleep`, `worker_stub.asm`; **116/116** ROHD, **9/9** `test_act4c.py`, **25/25** `test_os.py`.
- **7.2a/7.2b Dual Profile & Low-Power RTL (`200a0c8`, `228ce13`):** `POWER_PROFILE=perf|balanced|lowpower`, `tools/sweep_asap7_pareto.py`, `CpuConfig.enableLowPower`, ALU operand isolation, `Mr4MeshRouter` idle hold; `orfs-preflight` **15/15**, **117/117** ROHD.
- **7.3a/7.3b/7.3c Lightweight TCP/IP Stack:** `os_tcp.a4` (4 sockets, `MSS=256`, retransmit, `LISTEN`/`ACCEPT`), `os_eth.a4` `proto==6` hook, `SYS_NET_LISTEN`/`ACCEPT`, `tcp_test.a4`, `tools/test_tcp.py` (**2/2** pass incl. retransmit).

## Upcoming Phase 7 Queue
1. **7.4** Pano Logic G2 port (Ethernet + max cores)
2. **7.5** Memory Conveyor scoping memo (for Phase 8)
3. **7.6** Level-2 ASAP7 H-tree clock-skew & PSM sign-off follow-up

## Baseline Exit Verification (keep green)
- `make apps`, `make test-rohd`, `make test-act4c`, `make test-fp16`, `make test-mesh2d`, `make test-os`, `make tapeout-verify`, `make hw-soak-selftest`, `make orfs-preflight`, `make asic-node256-check`.
