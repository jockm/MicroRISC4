# Active Work: Phase 7 — Track 7.4 (Pano Logic G2 Port)

Roadmap: `Documentation/road_to_phase7.md` (Phase 7 log at `Documentation/Archived/Roadmap_Phase7_Log.md`).

## Active Planning: Phase 8 (`Documentation/road_to_phase8.md`)
- Primary target: **Colorlight 5A-75B** (`cl5-sdram-8core`); **Pano Logic G2** saved for Track 8.5 (last) so `Particle` stays unblocked.
- Tracks: **8.1** Memory Conveyor (`1K` pinned @ `0xFC00–0xFFFF`) → **8.2** Bank Switching (`4 × 16K` windows) → **8.3** Dedicated SDRAM-backed net worker + `ping`/`nc`/`httpget`/`fget`/`netstat` → **8.4** `chawk` port (`awk.a4`) → **8.5** Pano G2 final check.
- **Pending from Phase 7 (running on `JOCK-ZEN` Docker):** Track 7.6 `L2_HTREE_BUDGET=1 make asap7-node256-flow` (in DRT).

## Completed in Phase 7
- **7.1 Core Sleep & Wake (`f57dc36`, `77db85d`):** `CpuConfig.enableSleep`, `CPU_CAPS2.b0`, `PWR_CTRL` (`0x001F`), `ClockGate`, accelerator gating, `mr4sim.py --enable-sleep`, `worker_stub.asm`; **116/116** ROHD, **9/9** `test_act4c.py`, **25/25** `test_os.py`.
- **7.2a/7.2b Dual Profile & Low-Power RTL (`200a0c8`, `228ce13`):** `POWER_PROFILE=perf|balanced|lowpower`, `tools/sweep_asap7_pareto.py`, `CpuConfig.enableLowPower`, ALU operand isolation, `Mr4MeshRouter` idle hold; `orfs-preflight` **15/15**, **117/117** ROHD.
- **7.3 Lightweight TCP/IP Stack (`7e757d4`):** `os_tcp.a4` (4 sockets, `MSS=256`, retransmit, `LISTEN`/`ACCEPT`), `os_eth.a4` `proto==6` hook, `SYS_NET_LISTEN`/`ACCEPT`, `tcp_test.a4`, `tools/test_tcp.py` (**2/2** pass), `make test-eth` (**7/7** pass).
- **7.5 Memory Conveyor Memo (`edb19c9`):** `Documentation/Track_7_5_Memory_Conveyor_Memo.md` (**GO for Phase 8**).
- **7.6 Level-2 ASAP7 Clock-Skew & PSM Follow-Up:** Opt-in `L2_HTREE_BUDGET=1` SDC & `PDN_PROFILE=psm_lite` (160 µm M8/M9) + `Documentation/Track_7_6_L2_Signoff_Notes.md`; `orfs-preflight` **15/15**.

## Baseline Exit Verification (keep green)
- `make apps`, `make test-rohd`, `make test-act4c`, `make test-fp16`, `make test-mesh2d`, `make test-os`, `make test-eth`, `make tapeout-verify`, `make hw-soak-selftest`, `make orfs-preflight`, `make asic-node256-check`.
