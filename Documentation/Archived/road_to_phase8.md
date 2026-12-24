# Road to Phase 8: Memory Conveyor, Bank Switching, TCP/IP Utilities & `chawk`

> **Primary Target:** **Colorlight 5A-75B rev 8.0** (`cl5-sdram-8core`, ECP5-25F + SDRAM + RGMII Ethernet).
> **Pano Logic G2 rev C:** Saved for **Track 8.5 (end of phase)** so `Particle` can keep using the Pano G2 hardware uninterrupted during Tracks 8.1–8.4.
> **Baseline:** Phase 7 complete (`7e07ecb`–`1c24ee3`) — opt-in core sleep (`PWR_CTRL` @ `0x001F`), `POWER_PROFILE=perf|balanced|lowpower`, live 7 nm ASAP7 Pareto (`rvt` 256c @ 2 GHz = `5.48 W`, 1K @ 2 GHz = `21.91 W`), `os_tcp.a4` (`test_tcp.py` 3/3, `make test-eth` 7/7), Pano G2 32c + MII Ethernet (`789 mW`), and `Track_7_5_Memory_Conveyor_Memo.md` (**GO**).

---

## Track 8.1 — Memory Conveyor (SDRAM-Cached Cores Only)

**Goal:** Implement the opt-in zero-copy rotating ring window from `Documentation/Track_7_5_Memory_Conveyor_Memo.md` on **Colorlight 5A-75B** (`cl5-sdram-8core`).

- **Fixed / Always-Pinned Window:** `1K` words (`0xFC00–0xFFFF`, `2 KB`, 8-word burst aligned). **Always pinned and excluded from bank switching** (Track 8.2) — conveyor memory is always one fixed area of logical memory.
- **8.1a — Config, Capability & Simulator Parity:**
  - Add `CpuConfig.enableConveyor` (default `false`; requires `enableSdramCache = true`), `CpuConfig.conveyorWords` (default `1024`), and `CPU_CAPS2.b1` (`cap2Conveyor = 1 << 1` = `0x0002`).
  - Add `CONV_CTRL` (`0x002C`), `CONV_STAT` (`0x002D`), `CONV_BASE` (`0x002E`), `CONV_EPOCH` (`0x002F`) to `constants.dart` and `mr4sim.py --enable-conveyor`.
- **8.1b — Dirty D-Cache Flush & Wired-AND Global Barrier RTL:**
  - Add conveyor dirty-range flush+invalidate FSM to `DataCache` (`cache_controllers.dart`) so dirty lines in `[CONV_BASE .. 0xFFFF]` drain to SDRAM before asserting local `conv_ready`.
  - Gate `conv_ready` on `~vec_busy` (if `VectorEngine` is present).
  - Top-level wired-AND `all_conv_ready` fires 1-cycle `conv_step` rotating `slot_idx = (slot_idx + 1) % N` on the SDRAM request address adder (**0 extra BRAM**, ~40–50 FFs/core).
  - Anchor conveyor-worker stacks below the pinned window (`RSP = 0xFBFF`, `ASP = 0xF7FF`).
- **8.1c — ACT4 Library, Mr OS Demo & CL5 Benchmark (`cl5-sdram-8core`):**
  - Add **`lib/conveyor.a4`** with helper wrappers (`conv_cap_check`, `conv_base`, `conv_epoch`, `conv_slot`, `conv_flush`, `conv_ready`, `conv_wait_step`).
  - Add Mr OS demo app (**`mr4src/act4/apps/convdemo.a4`** → `convdemo.prg`) showcasing a live rotating ring pipeline across worker cores.
  - End-to-end 4-core `fp4x4` / `fp16` tiled pipeline benchmark comparing Memory Conveyor vs. Lean Ring NoC FIFO message-passing baseline.

**Exit Criteria:** Clean `make test-rohd`, `mr4sim.py` parity, `lib/conveyor.a4` + `convdemo.prg` running in Mr OS, and verified CL5 SDRAM-cached bitstream + benchmark speedup.

---

## Track 8.2 — Bank Switching / Simple MMU (`4 × 16K`-Word Windows)

**Goal:** Break the per-core 128 KB (`64K × 16`) ceiling on SDRAM/DDR-backed targets (CL5, ULX3S, future Pano G2 DDR2) where LUTs run out long before external RAM.

- **Window Layout:** **`4 × 16K`-word** switchable windows per core:
  - Window 0: `0x0000–0x3FFF` (low MMIO `0x0000–0x00FF` + trap table always bypass banking)
  - Window 1: `0x4000–0x7FFF`
  - Window 2: `0x8000–0xBFFF`
  - Window 3: `0xC000–0xFFFF` (**top `1K` `0xFC00–0xFFFF` is ALWAYS pinned to Memory Conveyor when `enableConveyor = true`**, never banked)
- **8.2a — Config, MMIO & Simulator Model:**
  - Opt-in `CpuConfig.enableBanking` (default `false`; requires `enableSdramCache = true`), `CpuConfig.bankCount` (default `4` = 512 KB/core; supports `4` / `8` = 1 MB/core), and `CPU_CAPS2.b2` (`cap2Banking = 1 << 2` = `0x0004`).
  - Bank-select MMIO (`BANK_SEL0..3` @ `0x0060–0x0063`, outside `0x0000–0x005F` peripherals) + `mr4sim.py --enable-banking`.
- **8.2b — RTL & Cache Coherency:**
  - Append `bank_id` tag bits on external SDRAM request addresses (and invalidate/tag I-Cache & D-Cache lines with `bank_id` so bank switches never alias stale cached words).
  - Verify zero regression on non-banked builds (`enableBanking = false`) and zero impact on L0/cache-hit critical path.
- **8.2c — Verification:**
  - ROHD unit tests + `mr4sim.py` test switching code & data across 4 banks while verifying low MMIO, trap vectors, and the pinned `0xFC00–0xFFFF` conveyor window remain untouched.

**Exit Criteria:** Programs cleanly read/write/execute across 4+ SDRAM-backed banks per core with zero stale-cache aliasing and clean CL5 synthesis.

---

## Track 8.3 — Mr OS TCP/IP Utilities & Dedicated Network Worker (SDRAM-Backed)

**Goal:** Ship a complete, everyday TCP/IP utility suite on **Colorlight 5A-75B** (`cl5-sdram-8core`) over RGMII Ethernet using a **dedicated network worker core running out of cached SDRAM** (zero BRAM bloat on Core 0, continuous non-blocking `tcp_poll()`, and Track 7.1 `PWR_CTRL` sleep when idle).

- **8.3a — Network Worker Core Integration:**
  - Run `os_tcp.a4` on 1 dedicated worker core (e.g., Worker 7) in cached SDRAM via Lean Ring NoC IPC; forward `SYS_NET_OPEN`/`WRITE`/`READ`/`CLOSE`/`LISTEN`/`ACCEPT` cleanly from Core 0 with zero app ABI changes.
  - Keep direct Core 0 fallback for 1-core / non-worker builds.
- **8.3b — TCP/IP Utilities (`.PRG` worker apps via `SYS_NET_*`):**
  - **`ping`** — ICMP echo CLI (wraps `os_eth.a4` ping with count/RTT)
  - **`nc`** — raw TCP/UDP client (`nc <ip> <port>`) & listener (`nc -l <port>`)
  - **`httpget`** — minimal HTTP/1.0 GET client (stdout or file output)
  - **`fget`** — simple LAN file fetch/push without requiring a ThinServer mount
  - **`netstat`** — prints the 4-entry `os_tcp.a4` socket table (state, local/remote IP:port, retries) & ARP cache
- **8.3c — Loopback & Live CL5 Ethernet Verification:**
  - Test against host Python echo / HTTP server in `make test-eth` / `tools/test_tcp.py` (including multi-segment `>256 B` transfers, retransmit, and `RST`/`FIN` teardown), then verify live on **Colorlight 5A-75B**.

**Exit Criteria:** All 5 utilities run cleanly on Mr OS (`cl5-sdram-8core` + host server), keeping existing `make test-eth` (7/7) and `make test-os` (25/25) green.

---

## Track 8.4 — Port `chawk` (`Superchig/chawk`) to ACT4 / Mr OS

**Goal:** Faithfully port **`chawk`** (`https://github.com/Superchig/chawk` — smallest standalone C AWK, ~1K–2K LOC, permissive license) to ACT4 (`mr4src/act4/apps/awk.a4`).

- **8.4a — Source Snapshot & ACT4 Porting Plan:**
  - Pull reference `chawk` source (read-only reference under `third_party/` or notes, preserving license header & attribution).
  - Map C constructs to ACT4 rules: replace `malloc`/dynamic lists with fixed static arrays, flatten any recursive parser/eval calls with an explicit stack, map integers to `u16` (unsigned-only), and wire stdin/stdout to Mr OS pipe-friendly `SYS_READ`/`SYS_WRITE`.
- **8.4b — Core Port & Build (`awk.prg`):**
  - Compile cleanly via `./mbuild` into `build/os/awk.prg` targeting SDRAM-cached worker cores (fits comfortably in 16K–32K words).
- **8.4c — Conformance Test Suite:**
  - Add `tools/test_awk.py` exercising `BEGIN`/`END`, field splitting (`$0`, `$1..$N`, `NR`, `NF`, `FS`, `OFS`), pattern matching, conditionals/loops, `print`/`printf`, and piped pipelines (`cat data.txt | awk '...'`) inside Mr OS.

**Exit Criteria:** `awk.prg` passes `tools/test_awk.py` inside Mr OS (and runs on CL5), with `chawk` attribution preserved.

---

## Track 8.5 — Pano Logic G2 rev C Final Validation (Saved for Last)

**Goal:** After Tracks 8.1–8.4 are green on **Colorlight 5A-75B**, re-check everything on **Pano Logic G2 rev C** (`xc6slx100-3-fgg484`).

- Optimize `fpga/panog2/panog2_mii_mac.v` LUT usage (investigate the `+14.5K` LUT jump vs. non-Ethernet 32c build; target **48c + MII Ethernet** if feasible).
- Verify live **32c/48c + 100BASE-TX MII Ethernet**, TCP/IP utilities (`ping`, `nc`, `httpget`, `fget`, `netstat`), and `awk.prg` on Pano G2.
- *(Note: DDR2 hard memory controller bring-up for Conveyor / Bank Switching on Pano G2 can either finish here or split into Phase 9 if time warrants.)*

**Exit Criteria:** Clean ISE 14.7 bitstream + timing closure + live verification on Pano G2 rev C.

---

## Track 8.6 — Documentation Sync (Phase 7 + Phase 8)

**Goal:** Bring all architecture specs, reference manuals, and guides fully up to date with everything shipped in **Phase 7** and **Phase 8**.

- **Phase 7 additions to document:** `PWR_CTRL` (`0x001F`), `CPU_CAPS2.b0` (`cap2Sleep`), `ClockGate`, `worker_stub.asm` sleep, `POWER_PROFILE=perf|balanced|lowpower`, `CpuConfig.enableLowPower`, live 7 nm ASAP7 Pareto (`rvt` 256c @ 2 GHz = `5.48 W`, 1K = `21.91 W`), `os_tcp.a4` + `SYS_NET_LISTEN`/`ACCEPT`, Pano Logic G2 rev C (`xc6slx100-3-fgg484`, 16/32/48c & 32c+MII Ethernet `xpwr` metrics, `make pano-*`), `L2_HTREE_BUDGET=1` & `PDN_PROFILE=psm_lite`.
- **Phase 8 additions to document:** Memory Conveyor (`CPU_CAPS2.b1`, `CONV_*` @ `0x002C–0x002F`, `lib/conveyor.a4`, `convdemo.prg`), `4 × 16K` bank switching (`CPU_CAPS2.b2`, `BANK_SEL0..3` @ `0x0060–0x0063`), dedicated SDRAM-backed network worker + `ping`/`nc`/`httpget`/`fget`/`netstat`, and `chawk` (`awk.prg`).
- **Target docs:** `Documentation/SPEC.md`, `Documentation/microrisc4_spec.md`, `Documentation/mr4os_guide.md`, `Documentation/act4_language_compiler_reference_manual.md`, `Documentation/Engineering_Playbook.md`, and root `README.md`.

**Exit Criteria:** Zero drift between specs/manuals/guides and actual RTL/OS/CLI behavior.

---

## Phase 8 Exit Verification
- Keep green: `make apps`, `make analyze`, `make test-rohd`, `make test-act4c`, `make test-fp16`, `make test-mesh2d`, `make test-os`, `make test-eth`, `python3 tools/test_tcp.py`, `python3 tools/test_awk.py`, `make orfs-preflight`, `make asic-node256-check`.
