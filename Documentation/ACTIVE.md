# Active Work: Pocket Supercomputer Roadmap (Stages PS-2–PS-6)

Roadmap: `Documentation/Road_to_Pocket_Supercomputer.md` (Phase 8: `Documentation/Archived/Roadmap_Phase8_Log.md`, Phase 7: `Documentation/Archived/Roadmap_Phase7_Log.md`).

## Remaining Items (`Road_to_Pocket_Supercomputer.md`)
- [x] **PS-1: 256-Core MR4 Node (`16×16`)** — Closed (Phase 4 Track M): 2-level ASAP7 closure (`9.15 mm²`, `1 MB` SRAM, `0` DRC, `2.48 GHz` tile / `962 MHz` chip, `2.45 W` @ `962 MHz`), Verilator 256-core sim PASS.
- [x] **PS-2: Hierarchical Cluster Addressing & `Mr4NodeGateway` RTL** — **COMPLETE** (ROHD cycle-accurate; Verilator not installed on this Mac):
  - [x] `Mr4MeshRouter` + `Mr4MeshTile` opt-in `enableClusterRouting` (`{node_id, tile_id}` XY/Torus routing, zero single-node impact, `CPUID`/`NocRouterNi` auto-widened).
  - [x] `Mr4NodeGateway` (`hdl/mr4/lib/mr4_node_gateway.dart`): 2-VC credit-based N/S/E/W edge concentrators, strict `VC_CTRL` priority bypass, 1-cycle credit return, pure-XY lane dispatch (`dst_tile_x` on N/S, `dst_tile_y` on E/W), boot wave passthrough.
  - [x] `node_gateway_test.dart` **3/3 pass** (incl. 4-Node `2×2 × 4×4 = 64` routers); `mesh_router_vf_test` + `node256_test` **3/3 pass**; **`cluster4_cpu_test.dart` PASS** (4-Node, **16 full `CpuCore`s** running `node256_boot.asm` over `Mr4NodeGateway` links → **`NODE256 PASS`** over UART, all 15 workers cross-node Trap 14 + 4-word boot wave).
- [x] **PS-3: Multi-FPGA Mini-Cluster Prototype** — **RTL & Guide Built (Awaiting Hardware)**:
  - [x] `Mr4SerialGatewayLink` (`hdl/mr4/lib/mr4_serial_gateway_link.dart`): 6-wire (3 TX + 3 RX + GND) 64-bit framed link, CRC-8/ATM (`0x07`), pending per-VC credit accumulators, configurable `bitDiv`, `crc_err_count`.
  - [x] `serial_gateway_link_test.dart` **3/3 pass** (piggybacked credits, CRC-8 1-bit error drop, full-duplex 2-board `Mr4NodeGateway ↔ Mr4SerialGatewayLink`).
  - [x] Build & test guide: `Documentation/PS3_Multi_FPGA_Cluster_Guide.md`; `4 × Tang Nano 20K` (64c, in-pkg 32-bit SDRAM) spec: `Documentation/PS3b_TangNano20K_Testbed_Spec.md`.
  - [ ] Pending physical multi-board hardware bring-up (ULX3S-85F / multiple Colorlight 5A-75B).
- [x] **PS-4: Fast Rust 65,536-Core Cluster Simulator (`mr4cluster_sim`)** — **BUILT & BENCHMARKED**:
  - [x] Zero-dependency Rust `std` simulator (`tools/mr4cluster_sim/`), builds in `1.37s` release with **0 warnings**.
  - [x] `--selftest`: **65,536 cores** (`16×16` Nodes × `16×16` Tiles), **1,048,576 insns on 8 threads in `113.8 ms` (`9.2 MIPS`)**; 4 KB boot wave **`2,258` cycles**; 16-step `allreduce_sum` **`root=0x8000` PASS** (`avg_hops=2.13`, `max_hops=8`, `226` cycles).
  - [x] Added `lib/csp_cluster.a4` (`csp_node_id`, `csp_tile_id`, `csp_global_id`, `csp_bcast`, `csp_allreduce_sum_steps`, `csp_allreduce_max_steps`, `csp_barrier_steps`, `csp_set_cluster`).
  - [x] Fixed `NOC_STAT` bit mapping (`b1=MBOX_AVAIL`, `b2=TX_READY`), `0x0000`-based `.hex` loading, and Trap 14 `XCHG R0` swap. *Follow-up:* debug worker 2 stall in `node256_boot.hex` after `k=1` reply (`0xC60E` verified).
- [x] **PS-5: Tier 3 Mega-Cluster Wormhole Encapsulation & Dragonfly Sim** — **COMPLETE**:
  - [x] Added `tools/mr4cluster_sim/src/dragonfly.rs` (`--dragonfly-selftest`): exact 32-bit `GigaAddr` (`NOC_DST_CLUSTER=0x0064` + `NOC_DST_CORE=0x0021`), 1-flit/2-flit wormhole encapsulation & Border Gateway header stripping.
  - [x] `16×16 = 256` Clusters (`1,048,576` virtual cores demo / `16.7M` full): **`200,000/200,000` packets delivered (`100.0%`, `0` drops)** across **`18/120` killed optical links + `4` dead nodes**; UGAL `avg_hops=2.33`, **`max_hops=3`**, `45,044` fault bypasses in **`10.5 ms`**.
- [x] **PS-6: Pocket Supercomputer Hardware Target** — **v1 Spec COMPLETE** (`Documentation/PS6_Carrier_PCB_Spec.md`):
  - [x] Open-source **130 nm `IHP SG13G2` MPW** (~64-core `8×8` die) · **`2×2` = 4 Nodes (256 real-silicon cores)** on `~100×100 mm` 4-layer PCB.
  - [x] `Mr4SerialGatewayLink` (6 LVCMOS pins/edge, CRC-8/ATM) · `4 KB`/tile SRAM + optional Octal HyperRAM (`13` pins, DNP-safe) · USB-C + microSD + QSPI + JTAG daisy-chain · `28 nm / 7 nm FBGA-256` upgrade path.
  - [ ] Pending future MPW shuttle submission & KiCad layout when package footprint is assigned.
- **Supporting Gaps (not yet built):** `128 KB`/core Node backing DRAM (`VC_MEM` quadrant controllers + hybrid L1 cache, §4.2), `17×16 → 16×16` spare column / health bitmap / CRC-8/16 link retry (§7.3), `FBGA-256` pinout / SerDes or UCIe wrapper (§5.1, §6.1).

## Phase 8 Closed Summary (Tracks 8.1–8.7)
- **8.1 Memory Conveyor** (`e7ee346`, `ddcb18d`): `CPU_CAPS2.b1`, `CONV_CTRL..EPOCH` (`0x002C–0x002F`), pinned `1K` @ `0xFC00–0xFFFF`, `ConveyorUnit`, `lib/conveyor.a4`, `convdemo.prg`.
- **8.2 Bank Switching** (`9f656a4`): `CPU_CAPS2.b2`, `BANK_SEL0..3` (`0x0060–0x0063`), `4 × 16K` windows, `BankMmu`, pinned low MMIO + conveyor.
- **8.3 TCP/IP Utils** (`f48e125`): `net_listen`/`net_accept` in `lib/net.a4`, `netstat`/`ping`/`fget`/`nc`/`httpget` `.PRG` builds.
- **8.4 `chawk` Port** (`f3d4208`): `mr4src/act4/apps/awk.a4` → `build/os/awk.prg` (`37 KB`), `tools/test_awk.py` **10/10** pass.
- **8.5 Pano G2 rev C** (`dc78f0c`, `ddb66aa`): `tx_ram`/`rx_ram` both in `RAMB16BWER`; **32c + MII Eth @ 60 MHz** `35,089` LUTs (`55%`), `134/268` BRAM16, `85.53 MHz`, live `CAPS=0x25C7`.
- **8.6 Resident `act4c.a4`** (`f530349`): `fp8`/`fp8x2`/`bf16` types, 15 FP8 + 20 BF16 intrinsics, `--hw-fp8`/`--hw-bf16`, `build/os/act4c.prg` (`92 KB`), `test-act4c` **9/9**.
- **8.7 Doc Sync** (`9943aeb`): Synced `SPEC.md`, `README.md`, `mr4os_guide.md`, and `act4_language_compiler_reference_manual.md` with Phase 7 + Phase 8.

## Phase 7 Closed Highlights
- **7.1 Sleep/Wake** (`f57dc36`, `77db85d`): `PWR_CTRL`, `ClockGate`, `worker_stub.asm`, **116/116** ROHD, **25/25** `test_os.py`.
- **7.2 Power** (`200a0c8`, `228ce13`, `664a856`, `1c24ee3`): Live ASAP7 Pareto (**`rvt` 256c@2GHz = `5.48 W`**, **1K@2GHz = `21.91 W`**), `enableLowPower`, `Track_7_2c_Power_Study.md`.
- **7.3 TCP/IP** (`7e757d4`, `664a856`): `os_tcp.a4`, `test_tcp.py` **3/3**, `make test-eth` **7/7**.
- **7.4 Pano G2 rev C** (`c784eba`–`dc1abb6`): Live 1 Mbaud, **48c @ `84.1 MHz` / `656.29 mW`**, **32c + MII Eth @ `60 MHz` / `789.00 mW` (`0` timing err)**.
- **7.5 Conveyor Memo** (`edb19c9`): **GO for Phase 8**.
- **7.6 L2 ASAP7** (`1e6777b`): `5_2_route` **`38m 14s`**, LEC **PASS**, skew **`579.8 → 289.74 ps` (-50%)**, hold **`+26.04 ps` MET**, WNS **`-393.05 ps`** (`1,119.8 MHz`).
