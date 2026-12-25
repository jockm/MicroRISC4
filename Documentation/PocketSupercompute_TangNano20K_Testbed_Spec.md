# `4 × Tang Nano 20K` Multi-FPGA Mini-Cluster Testbed Specification

> **Status:** Specification Complete (ready for Tang Nano 20K port + passive `2×2` carrier PCB).
> **Related Documents:** [PocketSupercompute_Multi_FPGA_Cluster_Guide.md](PocketSupercompute_Multi_FPGA_Cluster_Guide.md) · [PocketSupercompute_Carrier_PCB_Spec.md](PocketSupercompute_Carrier_PCB_Spec.md) · [Road_to_Pocket_Supercomputer.md](Road_to_Pocket_Supercomputer.md)

---

## 1. Why Tang Nano 20K (`GW2AR-LV18QN88C8/I7`)

| Metric | Per Tang Nano 20K Board | **`2×2` Cluster (4 Boards)** |
| :--- | :---: | :---: |
| **FPGA** | Gowin `GW2AR-LV18QN88C8/I7` | 4 identical boards (~\$120–140 total) |
| **LUT4 / FFs** | `20,736` LUT4 / `15,552` FFs | `82,944` LUT4 / `62,208` FFs |
| **On-Chip BSRAM** | `103.5 KB` (`46 × 18 Kbit`) | `414 KB` |
| **In-Package RAM** | **`8 MB` 32-bit SDRAM** (`64 Mbit`) | **`32 MB` SDRAM** *(no external RAM chips!)* |
| **MR4 Cores** | **`8–16` cores** (`2×4` or `4×4` Node) | **`32–64` live real-chip cores** |
| **Private RAM / Core** | Full **`128 KB`** (`64K` words) via SDRAM | `64 × 128 KB = 8 MB` (24 MB surplus RAM disk!) |
| **On-Board Peripherals** | USB-C (JTAG + UART), microSD, `27 MHz` osc, 6 LEDs, 2 buttons | Master Node `(0,0)` uses its own USB-C + microSD |
| **Toolchain** | `yosys` + `nextpnr-himbaechel` (`gowin`) or free Gowin EDA | Identical bitstream RTL with `node_id` strap/generic |

---

## 2. Topology & Inter-Board Connections (`2×2` Passive Carrier PCB)

```text
  [USB-C Host + microSD on Board 0]
               │
               ▼
  ┌──────────────────────────┐    6w     ┌──────────────────────────┐
  │ Board 0 — Node (0,0)     │◄─────────►│ Board 1 — Node (1,0)     │
  │  4×4 = 16 MR4 Cores      │  + GND    │  4×4 = 16 MR4 Cores      │
  │  8 MB in-pkg 32-bit SDRAM│           │  8 MB in-pkg 32-bit SDRAM│
  └────────────▲─────────────┘           └────────────▲─────────────┘
               │ 6w + GND                             │ 6w + GND
               ▼                                      ▼
  ┌──────────────────────────┐    6w     ┌──────────────────────────┐
  │ Board 2 — Node (0,1)     │◄─────────►│ Board 3 — Node (1,1)     │
  │  4×4 = 16 MR4 Cores      │  + GND    │  4×4 = 16 MR4 Cores      │
  │  8 MB in-pkg 32-bit SDRAM│           │  8 MB in-pkg 32-bit SDRAM│
  └──────────────────────────┘           └──────────────────────────┘
```

Each board sits in standard **2 × 20-pin 0.1" (2.54 mm) female headers** on a **passive 2-layer carrier PCB** (`~120 × 120 mm`), so any board can be swapped or probed cleanly.

---

## 3. Per-Board Pin Allocation (Standard 0.1" Headers)

| Signal Group | Pins | Direction / Standard | Notes |
| :--- | :---: | :--- | :--- |
| **Horizontal `Mr4SerialGatewayLink`** | **`6`** | `3.3 V` LVCMOS | `h_tx_frame/data/clk`, `h_rx_frame/data/clk` (Board 0↔1, Board 2↔3) |
| **Vertical `Mr4SerialGatewayLink`** | **`6`** | `3.3 V` LVCMOS | `v_tx_frame/data/clk`, `v_rx_frame/data/clk` (Board 0↔2, Board 1↔3) |
| **Common `RST_N`** | **`1`** | `3.3 V` LVCMOS | Tied to carrier reset button + `10 kΩ` pull-up |
| **Strapped `NODE_ID[1:0]`** | **`2`** | `3.3 V` LVCMOS | Carrier pull-up/pull-down jumpers (`00`, `01`, `10`, `11`) |
| **Link `CRC_ERR` Test Header** | **`1–2`** | `3.3 V` LVCMOS | Optional LED / scope tap for link error monitoring |
| **Common `GND` & `5 V` Power Bus** | **`≥ 4`** | `0 V` / `5 V` | Star-fed `5 V` rail from carrier USB-C/barrel (with Schottky backfeed isolation) |
| **Total Used on Headers** | **`~15–17`** | — | **~`23+` GPIO pins remain free** for probing, audio, or expansion |

> **⚠️ Schematic Check Before PCB Layout:**
> Verify exact **package pin numbers AND bank `VCCIO` (`3.3 V` vs `1.8 V`)** for every chosen header pin against the official **Sipeed Tang Nano 20K rev schematic** (do *not* guess pin numbers, and avoid pins shared with the onboard `27 MHz` clock, TF/microSD card, HDMI, or BL616 USB bridge).

---

## 4. `Mr4SerialGatewayLink` Configuration

- Use our verified Stage PS-3 bridge ([mr4_serial_gateway_link.dart](../hdl/mr4/lib/mr4_serial_gateway_link.dart)):
  - **64-bit MSB-first frame**, `sync_hdr = 3'b101`, **CRC-8/ATM (`0x07`)**, piggybacked per-VC credit return.
  - Start bring-up at **`bitDiv = 8`** (`~3.4 MHz` @ `27 MHz` or `~6.25 MHz` @ `50 MHz`), then step down to `bitDiv = 4` / `2` / `1` on the short passive carrier PCB traces (`≤ 40 mm`).
- **Node Identity (`{node_y, node_x}`):** Strapped via `NODE_ID[1:0]` so **all 4 boards run the exact same bitstream!**

---

## 5. Power & Carrier PCB Design Rules

- **Power:** Each Tang Nano 20K draws roughly `~0.25–0.5 A` @ `5 V` (`~1.0–2.0 A` total for 4 boards).
  - Power the carrier from a **single `5 V / 3 A` USB-C supply** (or barrel jack) feeding each board's `5 V` pin via an ideal diode / Schottky diode so plugging a laptop USB-C into any single board for JTAG/UART **never back-feeds** the other boards.
  - **Mandatory solid `GND` plane** on the bottom layer of the 2-layer carrier PCB.
- **Routing:**
  - Keep `Mr4SerialGatewayLink` traces **`≤ 40 mm`**, routed straight across between adjacent headers with zero unnecessary vias.
  - Match `tx_clk` / `tx_frame` / `tx_data` lengths within `±5 mm`.
  - Add a `2×6` pin header tapping **Board 0 ↔ Board 1** link signals for logic-analyzer debugging.

---

## 6. Software & Bring-Up Plan

1. **Single-Board Gowin Bring-Up:**
   - Port lean `Mr4MeshTile` (`4×4 = 16` cores) + `Mr4NodeGateway` + `2 × Mr4SerialGatewayLink` to Gowin `GW2AR-18` (swap ECP5 `DP16KD`/`DPR16X4` for Gowin `BSRAM`/distributed RAM inference).
   - Add an in-package **32-bit SDRAM controller** hookup (adapting our existing `SdramCacheCluster` design) for full `128 KB`/core private RAM.
   - Verify UART console + microSD boot + external jumper-wire `Mr4SerialGatewayLink` loopback (`crc_err_count == 0`).
2. **2-Board Test (Board 0 ↔ Board 1, `32` cores):**
   - Run cross-board `VC_DATA` ping-pong + Trap 14 `VC_CTRL` doorbell round-trip (`crc_err_count == 0`).
3. **4-Board Full Cluster Test (`64` cores):**
   - Drop all 4 boards into the carrier PCB with `NODE_ID` jumpers `00..11`.
   - Run `node256_boot.asm` (spanning-tree 4-word boot broadcast wave + Trap 14 sweep across all `63` workers); expect **`NODE256 PASS`** on Board 0 UART.
   - Boot Mr OS on Node `(0,0)` from its onboard microSD card and run multi-board ACT4 CSP programs using [lib/csp_cluster.a4](../lib/csp_cluster.a4).
