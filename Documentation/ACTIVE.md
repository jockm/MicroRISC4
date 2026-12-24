# Active Work: Phase 7 — Track 7.4 (Pano Logic G2 Port)

Roadmap: `Documentation/road_to_phase7.md` (Phase 7 log at `Documentation/Archived/Roadmap_Phase7_Log.md`).

## Status: Phase 7 Code-Complete! (Pending Optional Remote/Docker Runs)
- **Completed:** `7.1`, `7.2a/7.2b/7.2c`, `7.3` (`test_tcp.py` **3/3**, `make test-eth` **7/7**), `7.4` (live Pano G2 rev C + 16/32/48c builds + 100 Mbps MII Ethernet MAC `PANO_ENABLE_ETH=1`), `7.5`, `7.6`.
- **Optional remote runs:**
  - Pano G2 32c + MII Ethernet: `make pano-build PANO_CORES=32 PANO_CLOCK_MHZ=60 PANO_ENABLE_ETH=1`
  - Docker ASAP7 Pareto sweep: `python3 tools/sweep_asap7_pareto.py --level tile --vts rvt,lvt --freqs-mhz 500,1000,2000 --execute`
  - Docker L2 H-tree/PSM: `L2_HTREE_BUDGET=1 make asap7-node256-flow` / `PDN_PROFILE=psm_lite make asap7-node256-flow ORFS_TARGET=6_report`

## Completed in Phase 7
- **7.1 Core Sleep & Wake (`f57dc36`, `77db85d`):** `CpuConfig.enableSleep`, `CPU_CAPS2.b0`, `PWR_CTRL` (`0x001F`), `ClockGate`, accelerator gating, `mr4sim.py --enable-sleep`, `worker_stub.asm`; **116/116** ROHD, **9/9** `test_act4c.py`, **25/25** `test_os.py`.
- **7.2a/7.2b Dual Profile & Low-Power RTL (`200a0c8`, `228ce13`):** `POWER_PROFILE=perf|balanced|lowpower`, `tools/sweep_asap7_pareto.py`, `CpuConfig.enableLowPower`, ALU operand isolation, `Mr4MeshRouter` idle hold; `orfs-preflight` **15/15**, **117/117** ROHD.
- **7.3 Lightweight TCP/IP Stack (`7e757d4`):** `os_tcp.a4` (4 sockets, `MSS=256`, retransmit, `LISTEN`/`ACCEPT`), `os_eth.a4` `proto==6` hook, `SYS_NET_LISTEN`/`ACCEPT`, `tcp_test.a4`, `tools/test_tcp.py` (**2/2** pass), `make test-eth` (**7/7** pass).
- **7.5 Memory Conveyor Memo (`edb19c9`):** `Documentation/Track_7_5_Memory_Conveyor_Memo.md` (**GO for Phase 8**).
- **7.6 Level-2 ASAP7 Clock-Skew & PSM Follow-Up:** Opt-in `L2_HTREE_BUDGET=1` SDC & `PDN_PROFILE=psm_lite` (160 µm M8/M9) + `Documentation/Track_7_6_L2_Signoff_Notes.md`; `orfs-preflight` **15/15**.

## Baseline Exit Verification (keep green)
- `make apps`, `make test-rohd`, `make test-act4c`, `make test-fp16`, `make test-mesh2d`, `make test-os`, `make test-eth`, `make tapeout-verify`, `make hw-soak-selftest`, `make orfs-preflight`, `make asic-node256-check`.
