# Road to Phase 7: Low-Power / Sleep, Speed–Power Pareto, TCP/IP & Pano G2

> **Scope:** Preserve our existing **max-speed** build profiles while adding **sleep, clock-gating, and low-power** profiles targeting a **USB-PD 5V/3A–9V/3A (15–27 W max, 5–10 W nominal) passive-cooled 256-core / 1K-core cluster**, plus a **lightweight TCP/IP stack** for Mr OS and the **Pano Logic G2 port**.
> **Memory Conveyor:** Short scoping/design study in Track 7.5; full implementation deferred to Phase 8.

---

## Baseline Entering Phase 7 (from Phase 6 Closeout)

- **ROHD toolchain:** `rohd 0.7.7`, `rohd_hcl 0.3.5`, `rohd_cosim 0.4.0`, `rohd_vf 0.7.0` (`dart analyze` **0 err / 0 warn**, **111/111** ROHD tests passing).
- **Math accelerators:** `Fpu16` (`0x0030–0x0034`), `Fp4x4` (`0x0038–0x003C`), `Fp8x2` (`0x0050–0x0054`, `E4M3FN`/`E5M2`), `Bf16` (`0x0058–0x005C`), all optional / OFF by default, with ACT4C flags (`--hw-fpu`, `--hw-fp4`, `--hw-fp8`, `--hw-bf16`) and `mr4sim.py` parity.
- **Mr OS:** `make apps`, `make test-act4c` (9/9), `make test-os` (25/25 including Stage-7 bootstrap), `lib/sys.a4` consolidated constants, UDP ThinServer (`os_eth.a4`).
- **256-core ASAP7 7 nm (`275b293`, wire-only Level-2 top):**
  - Level-0 `mr4_node256_tile_asap7`: **2,809.57 MHz**, IR worst `5.30 / 4.83 mV` (`0.69% / 0.63%`).
  - Level-1 `mr4_supertile16_asap7`: **~2.0 GHz** internal, IR worst `29.1 / 41.9 mV` (`3.78% / 5.44%`), `64` `mr4_supertile_noc_hop`s.
  - Level-2 `mr4_node256_asap7` (`9.67 mm²`, 1 MB SRAM): **`5_2_route` in `38m 21s`** (>11× faster), **0 antenna**, **88% util**, **`14,670` nets**, **`601,376 µm` WL**, **`49,677` vias**, **`9.46 ps`** inter-supertile wire delay, **`11.6 mW`** L2 top power (**98.7% clock!**), **`952.22 MHz`** reported (`768.6 ps` baked macro `clk→Q` + `579.8 ps` L2 skew). L2 PSM OOM'd at `28.06 GB` (`80 µm` PDN grid).
- **Nangate 45 nm (`mr4_asic_fakeram`):** **1.956 GHz** (single-Vt ceiling, `sramDiv=4`, `0` DRC).

---

## Track 7.1 — Core Sleep & Event-Driven Wake-Up

**Goal:** Idle worker cores draw near-zero dynamic power while waiting for work (`spawn` / Trap-14 / UART / timer), behind an opt-in `CpuConfig.enableSleep` flag so **max-speed** builds stay unchanged.

- **7.1a — Sleep Architecture & Config Design:**
  - Define a software-triggered sleep interface (e.g., `PWR_CTRL` MMIO or `TRAP` / idle instruction) and exact wake sources: **NoC Mailbox / Trap 14**, **UART RX valid**, and optional **timer tick**.
  - Define `CpuConfig.enableSleep` (default `false`) and `CPU_CAPS2.b0` capability bit.
- **7.1b — Clock-Gated Core Sleep & Wake RTL:**
  - Gate the core's internal clock enable (`sleepQ` → integrated clock-gating cell / `CE` enable) while keeping the NoC NI, mailbox doorbell, and wake decoder alive.
  - Add `mr4sim.py` behavioral parity (sleep cycle counter / active-vs-idle energy report) and **event-driven sub-block wake** (keep `Fpu16`, `Fp4`, `Fp8`, `Bf16`, `Vec` gated unless addressed/busy).
- **7.1c — Mr OS Scheduler Integration:**
  - Update `worker_stub.asm` / `os_proc.a4` so idle worker cores enter sleep instead of spin-polling `0x0023`.
  - Verify wake latency, zero missed doorbells, and active-vs-idle power ratio in ROHD + `mr4sim.py` + `make test-os`.

**Exit Criteria:** Idle workers sleep & wake cleanly on Trap 14 in ROHD, Verilator, and Mr OS; zero regression when `enableSleep = false`.

---

## Track 7.2 — Low-Power Architecture & Speed–Power Pareto Study

**Goal:** Find the sweet-spot operating curve meeting **USB-PD 5V/3A–9V/3A (15–27 W max, 5–10 W nominal, passive cooling)** for a 256-core / 1K-core cluster **without sacrificing the existing max-speed build targets**.

- **7.2a — Dual Build Profiles (`max-speed` vs `low-power`):**
  - Parameterize `Makefile` / ORFS configs with explicit `POWER_PROFILE=perf|balanced|lowpower` (preserving existing defaults untouched).
  - Sweep **ASAP7 Vt** (`rvt` vs `lvt` vs `mixed` vs `slvt`) × **frequency** (`250 MHz`, `500 MHz`, `1.0 GHz`, `2.0 GHz`, `2.5 GHz`) at Level-0 (`mr4_node256_tile_asap7`) and Level-1 (`mr4_supertile16_asap7`) to produce a concrete **MHz / mW / perf-per-watt / leakage** Pareto table.
- **7.2b — High-Leverage RTL Power Reductions (opt-in):**
  - **Clock-tree power cut (biggest lever — clock was 77–99% of L2 top power!):** Coarse + fine-grained ICGs on `CpuCore`, idle accelerators, and `Mr4MeshRouter` input buffers; suppress unused `rst_sync` toggling.
  - **Operand isolation:** Gate ALU, shifter, multiplier, and FP accelerator inputs when not selected to kill wasted combinational switching/glitching.
  - **SRAM bank / retention gating:** Gate chip-enable (`CE`) aggressively on `fakeram` / `TdpBram` banks so idle fetch/L0 hits do not toggle SRAM wordlines/bitlines.
  - **NoC zero-toggle idle:** Hold `out_type`/`src`/`dst`/`payload` steady when `valid == 0` to stop spurious switching across 24–64 µm inter-tile / inter-supertile channels.
- **7.2c — System-Level Power Options (Study / Modeling):**
  - **DVFS / Voltage-Frequency scaling** ($P_{dyn} \propto C V^2 f$): model 0.77 V (perf) vs 0.60–0.65 V (efficiency) corners for passive USB-PD envelopes.
  - **Power gating (MTCMOS / header switches)** & **body biasing** for dark-silicon leakage on 64K-core credit-card concepts.
  - **45 nm Nangate ceiling notes** (from `ObservedIssues.md`): document multi-Vt, deeper pipeline (10–12 stage), IF/L0 pre-decode, pulsed latches, and dual-issue IPC trade-offs for future 45 nm spins.

**Exit Criteria:** Recorded Pareto table (RVT/LVT/mixed × freq, W/core, projected 256-core & 1K-core watts vs 5–10 W nominal / 15–27 W USB-PD ceiling) + verified `low-power` RTL switches.

---

## Track 7.3 — Lightweight TCP/IP Stack for Mr OS (UDP ThinServer + TCP)

**Goal:** Run a full lightweight IPv4 + ARP + ICMP + UDP + TCP stack alongside existing UDP ThinServer (`os_eth.a4`) using a **modular `os_tcp.a4` / optional dedicated network core or worker** with **4–8 sockets** and fixed MSS.

- **7.3a — Stack Architecture & Socket ABI:**
  - Keep existing `os_eth.a4` UDP ThinServer & network proxy 100% intact.
  - Design modular `mr4src/act4/os/os_tcp.a4` (IPv4 + ARP + ICMP echo/ping + UDP demux + RFC 9293-subset TCP state machine: `CLOSED`, `SYN_SENT`, `SYN_RCVD`, `ESTABLISHED`, `FIN_WAIT`, `TIME_WAIT`, fixed MSS, single-segment/small-window retransmit timer).
  - Define clean `SYS_NET_*` extensions (4–8 socket table, client connect + optional listen/accept) in `lib/sys.a4` and `os_syscall.a4`.
- **7.3b — Implementation & Optional Network Worker:**
  - Support running in kernel or offloaded to a dedicated worker core via Lean Ring NoC IPC so compute cores stay decoupled.
  - Add minimal CLI test/utility apps (e.g., `ping`, `nc` / HTTP GET demo).
- **7.3c — Loopback & Host Verification:**
  - Test against virtual LAN / host Python TCP echo & HTTP server in `make test-eth` and `make test-os` (including packet loss / retransmit / RST / FIN teardown).

**Exit Criteria:** Existing UDP ThinServer tests stay green + TCP connect/read/write/close/retransmit pass end-to-end against a host server.

---

## Track 7.4 — Pano Logic G2 Port (Ethernet + Max Cores)

**Goal:** Bring MicroRISC4 + Mr OS + Ethernet (`RGMII`) up on the **Pano Logic G2** FPGA board with maximum practical core count and clean timing closure.

- **7.4a — Board Top, Constraints & Clocking:** Pin map / `.ucf` or XDC constraints, clock PLL, DDR/SRAM interface, and Ethernet PHY (`RGMII`/`MDIO`) bring-up.
- **7.4b — Core Count Scaling & Synthesis:** Sweep max core count matching Pano G2 LUT/BRAM budget; verify `make test-rohd` / sim boot and report exact resource usage + $F_{\max}$.

**Exit Criteria:** Clean bitstream build + sim-verified boot with Ethernet & max core count (never program live hardware directly from automation).

---

## Track 7.5 — Memory Conveyor Scoping Study (for Phase 8)

**Goal:** Short design/feasibility memo referencing `Documentation/road_to_memory_conveyor.md` to define interfaces, hazards, and hardware cost before Phase 8 implementation.

**Exit Criteria:** Concise feasibility memo with Go/No-Go scope for Phase 8.

---

## Track 7.6 — Level-2 ASAP7 Clock-Tree & PSM Closure Follow-Up

**Goal:** Close the remaining Phase 6 Level-2 sign-off gap without hurting our **38-min** route time:
- Balanced H-tree / matched-latency clock specification (and proper `write_timing_model` / `set_clock_latency` handling so Level-2 STA stops double-counting `768.6 ps` baked macro `clk→Q` + `306.6 ps` setup!).
- Option to run `PSM` IR drop on a lighter `M8/M9` mesh or with higher Docker RAM limit (>32 GB) / coarser solve step.

**Exit Criteria:** Realistic Level-2 sign-off timing reflecting true **≥ 2.0–2.5 GHz** hardware capability + clean IR-drop report.

---

## Phase 7 Exit Verification
- Keep green: `make apps`, `make analyze`, `make test-rohd`, `make test-act4c`, `make test-fp16`, `make test-mesh2d`, `make test-os`, `make test-eth`, `make orfs-preflight`, `make asic-node256-check`.
