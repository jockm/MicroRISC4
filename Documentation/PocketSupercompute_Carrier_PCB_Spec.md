# Pocket Supercomputer Carrier PCB & Chiplet Specification (v1 — 130 nm `IHP SG13G2`)

> **Status:** Complete v1 Architecture & Carrier PCB Specification (ready for KiCad schematic capture once the exact MPW package footprint is assigned).
> **Related Documents:** [Road_to_Pocket_Supercomputer.md](Road_to_Pocket_Supercomputer.md) · [PocketSupercompute_Multi_FPGA_Cluster_Guide.md](PocketSupercompute_Multi_FPGA_Cluster_Guide.md) · [ACTIVE.md](ACTIVE.md)

---

## 1. Locked v1 Design Decisions

| Parameter | v1 Selection | Rationale |
| :--- | :--- | :--- |
| **Silicon Target** | Open-source **130 nm `IHP SG13G2` MPW** | Verified `0.64 mm²`/tile w/ 4 KB hard SRAM; `10×10 mm` reticle holds `64` cores (`8×8` Node) with zero NDA barriers. |
| **Cluster Size** | **`2×2` = 4 Nodes** (**256 real-silicon cores**) | Matches Stage PS-2 4-Node cluster & `node256_boot.asm` directly; fits on a `~100 × 100 mm` 4-layer PCB. |
| **Inter-Node Link PHY** | **`Mr4SerialGatewayLink`** (LVCMOS, 6 pins/edge) | Zero custom analog SerDes/PLL risk; `24` link pins/die; CRC-8/ATM (`0x07`); piggybacked per-VC credit return. |
| **Backing Memory / Node** | On-die **`4 KB`/tile SRAM** (`256 KB`/Node) + optional **Octal HyperRAM/PSRAM** (`13` pins) | DNP-safe first light from SRAM; populating `8–32 MB` HyperRAM unlocks full `128 KB`/core private RAM (`64 × 128 KB = 8 MB` exact). |
| **Host I/O & Boot** | **USB-C** (`5 V` + UART bridge), **microSD**, **QSPI flash**, **JTAG daisy-chain** | Standalone cold-booting Mr OS Cluster board with single-cable host access. |
| **Upgrade Path** | Pin/protocol compatible with **`28 nm / 7 nm` `FBGA-256`** | Same `Mr4NodeGateway` + `Mr4SerialGatewayLink` framing scales to 256 cores/die (`1,024` cores on a `2×2` PCB or `65,536` on `16×16`). |

---

## 2. System Block Diagram (`2×2` MR4 Nodes = 256 Real-Silicon Cores)

```text
  [USB-C 5V + UART]     [microSD (Mr OS)]     [QSPI Boot Flash]
          │                     │                     │
          ▼                     ▼                     ▼
  ┌─────────────────────────────────┐      ┌─────────────────────────────────┐
  │ Node (0,0) — IHP SG13G2 (64c)   │ 6w   │ Node (1,0) — IHP SG13G2 (64c)   │
  │  8×8 tiles · 256 KB L1 SRAM     │◄────►│  8×8 tiles · 256 KB L1 SRAM     │
  │  [opt. Octal HyperRAM 8–32 MB]  │ +GND │  [opt. Octal HyperRAM 8–32 MB]  │
  └────────────────▲────────────────┘      └────────────────▲────────────────┘
                   │ 6w + GND                               │ 6w + GND
                   ▼                                        ▼
  ┌─────────────────────────────────┐      ┌─────────────────────────────────┐
  │ Node (0,1) — IHP SG13G2 (64c)   │ 6w   │ Node (1,1) — IHP SG13G2 (64c)   │
  │  8×8 tiles · 256 KB L1 SRAM     │◄────►│  8×8 tiles · 256 KB L1 SRAM     │
  │  [opt. Octal HyperRAM 8–32 MB]  │ +GND │  [opt. Octal HyperRAM 8–32 MB]  │
  └─────────────────────────────────┘      └─────────────────────────────────┘

  Shared Rails & Control:
    • 1.2 V VDD_CORE (SG13G2 core), 3.3 V VDD_IO (pad ring & links), GND plane
    • 25 MHz low-jitter oscillator fanned out equally to all 4 Nodes (`CLK_IN`)
    • Common `RST_N` push-button + supervisor IC
    • 4-pin JTAG daisy-chain (`TCK/TMS` parallel, `TDI → TDO` across Nodes 0→1→2→3)
    • Strapped `NODE_ID[1:0]` resistors (`00`, `01`, `10`, `11`)
```

---

## 3. Per-Node Pad-Ring / Package Pin Budget (`IHP SG13G2`, ~`64`-Core `8×8` Die)

Fits comfortably inside a standard **QFN-88 / TQFP-100 / BGA-100** open-MPW package:

| Signal Group | Pin Count | Direction / Standard | Notes |
| :--- | :---: | :--- | :--- |
| **Inter-Node Links (N/S/E/W)** | **`24`** | `3.3 V` LVCMOS | `4 edges × (ser_tx_frame, ser_tx_data, ser_tx_clk, ser_rx_frame, ser_rx_data, ser_rx_clk)` |
| **Octal HyperRAM / PSRAM (opt.)** | **`13`** | `3.3 V` / `1.8 V` LVCMOS | `CK/CK#`, `CS#`, `RWDS`, `DQ[7:0]`, `RESET#` — DNP-safe on v1 bring-up |
| **Host UART + microSD (SPI) + QSPI** | **`12`** | `3.3 V` LVCMOS | `UART_TX/RX` (2), `SD_CS/SCK/MOSI/MISO` (4), `QSPI_CS/SCK/IO[3:0]` (6) — used on Node `(0,0)`, available/parked on others |
| **System, Boot & Debug** | **`10`** | `3.3 V` LVCMOS | `CLK_IN` (1), `RST_N` (1), `NODE_ID[1:0]` (2), `JTAG` (`TCK/TMS/TDI/TDO`, 4), `ERR_LED` (1), `HEARTBEAT` (1) |
| **Power & Ground (`VDD_CORE`/`VDD_IO`/`VSS`)** | **`~28–40`** | `1.2 V` / `3.3 V` / `0 V` | Interleaved around pad ring for clean return paths & low `L·di/dt` |
| **Total Package Pins** | **`~87–99`** | **QFN-88 / TQFP-100 / BGA-100** | Matches identical die footprint across all 4 board positions |

> **Why identical dies?** All 4 positions mount the **exact same packaged silicon**. Role specialization (`Node 0` master vs `Nodes 1..3` workers) is set strictly by the 2 external strap resistors on `NODE_ID[1:0]` and `0x00` vs `0x01/0x02/0x03`.

---

## 4. Power Delivery & Thermal Budget (`2×2` Board @ `100–200 MHz`)

| Rail | Voltage | Per-Node Est. | 4-Node Board Est. | Regulator Strategy |
| :--- | :---: | :---: | :---: | :--- |
| **`VDD_CORE`** | `1.2 V` | `~0.15 – 0.35 W` (`~0.13 – 0.30 A`) | **`~0.6 – 1.4 W`** (`~1.2 A` peak) | Dedicated high-efficiency buck converter (`5 V → 1.2 V`, `3 A` rated) |
| **`VDD_IO`** | `3.3 V` | `~0.10 – 0.25 W` | **`~0.5 – 1.2 W`** (`~0.4 A` peak) | Shared `5 V → 3.3 V` buck (`2 A` rated) feeding pad rings, SD, QSPI, UART |
| **HyperRAM (opt.)** | `1.8 V` / `3.3 V` | `~0.10 W` active | **`~0.4 W`** | Optional LDO (`3.3 V → 1.8 V`) if `1.8 V` HyperRAM part is chosen |
| **Total Board** | **`5 V` USB-C** | `~0.35 – 0.70 W` | **`~1.5 – 3.0 W`** | Standard `5 V / 1 A` USB-C (no PD negotiation required!) — passive cooling only |

- **Decoupling:** `100 nF` 0402 ceramic per `VDD`/`VSS` pair placed `< 2 mm` from package pins + `10 µF` bulk cap per Node edge.

---

## 5. PCB Stackup, Layout & Routing Rules

- **Board Dimensions:** `100 × 100 mm`, **4-layer FR-4** (`1.6 mm` thick, `1 oz` outer / `0.5 oz` inner copper) — fits standard low-cost prototype pricing.
- **Layer Stackup:**
  - **L1 (Top):** Node packages, USB-C, microSD, QSPI, clocks, short straight-across `Mr4SerialGatewayLink` traces.
  - **L2 (Inner 1):** Solid unbroken **`GND`** reference plane.
  - **L3 (Inner 2):** Split **`1.2 V VDD_CORE`** + **`3.3 V VDD_IO`** power planes (wide pours, zero narrow necks).
  - **L4 (Bottom):** Optional HyperRAM footprints (directly beneath each Node for shortest traces), strap resistors, decoupling caps, test points.
- **Routing Guidelines:**
  - Place Nodes in a strict **`2×2` grid** with matching cardinal edge orientation so **East → West** and **South → North** link bundles cross straight across with **zero vias and zero trace crossovers**.
  - Match `ser_tx_clk` / `ser_tx_frame` / `ser_tx_data` within `±5 mm` per bundle; keep total inter-node trace length **`≤ 40 mm`**.
  - Fan out `CLK_IN` from the `25 MHz` oscillator using equal-length star traces (`±3 mm`) through a low-skew clock buffer IC (`1:4`).
  - Expose test points on **Node `(0,0)`** `UART_TX/RX`, `RST_N`, `1.2 V`, `3.3 V`, `GND`, and one `Mr4SerialGatewayLink` bundle (`B0 East ↔ B1 West`) for oscilloscope / logic-analyzer capture.

---

## 6. Key BOM Skeleton

| Ref / Block | Suggested Part Class | Qty | Purpose |
| :--- | :--- | :---: | :--- |
| `U1–U4` | MR4 `IHP SG13G2` 64-core Node (QFN-88/TQFP-100/BGA-100) | 4 | Compute cluster (256 real-silicon cores) |
| `U5–U8` *(DNP opt.)* | Octal HyperRAM/PSRAM (`8–32 MB`, e.g., `S27KS0641` / `APS6408L`) | 0–4 | Full `128 KB`/core private backing RAM |
| `U9` | USB-to-UART bridge (e.g., `CH340N` / `FT230X` / `CP2102N`) | 1 | Single-cable host console into Node `(0,0)` |
| `U10` | `1:4` LVCMOS Clock Buffer + `25 MHz` XO | 1 | Equal-skew system clock distribution |
| `U11` | QSPI NOR Flash (`16 MB`, `W25Q128JV`) | 1 | Cold-boot ROM / Mr OS kernel image |
| `U12–U13` | `5 V → 1.2 V` (`3 A`) & `5 V → 3.3 V` (`2 A`) Buck Regulators | 2 | Core and I/O power rails |
| `J1` | USB-C receptacle (with `5.1 kΩ` CC1/CC2 pulldowns) | 1 | `5 V` power + UART host connection |
| `J2` | microSD push-push socket | 1 | Mr OS FAT32 root volume & `.PRG` apps |
| `J3` | 10-pin Cortex/standard JTAG header | 1 | Shared 4-Node JTAG daisy-chain |

---

## 7. Bring-Up Checklist (When First-Silicon Boards Arrive)

1. **Unpowered Shorts Check:** Verify `> 100 Ω` on `5 V`, `3.3 V`, `1.2 V` to `GND`.
2. **Power Rails:** Bring up on current-limited `5 V` (`250 mA` cap); confirm `3.3 V ± 2%` and `1.2 V ± 2%`.
3. **Single-Node Heartbeat & JTAG:** Confirm `CLK_IN` (`25 MHz`), release `RST_N`, verify JTAG IDCODE scan sees all 4 Nodes in chain order `0→1→2→3`.
4. **Node `(0,0)` UART & Boot:** Confirm serial boot banner on USB-C UART; test QSPI flash read and microSD FAT32 mount.
5. **Inter-Node Link Integrity:** Run `Mr4SerialGatewayLink` ping/loopback across all 4 links (`B0↔B1`, `B0↔B2`, `B1↔B3`, `B2↔B3`); verify **`crc_err_count == 0`**.
6. **256-Core Cluster Boot Test:** Run `node256_boot.asm` (4-word spanning-tree broadcast wave + Trap 14 sweep across all 255 workers on all 4 dies); expect **`NODE256 PASS`**.
7. **Optional HyperRAM Bring-Up:** Populate `U5–U8` (or verify on pre-populated unit), run marching memory test per core, then boot full Mr OS Cluster shell from microSD.

---

## 8. Upgrade Path to `28 nm / 7 nm` `FBGA-256`

When moving beyond the 130 nm MPW demonstrator to a full 256-core/die Node (`mr4_node256_top`, `9.15 mm²` @ 7 nm ASAP7):
- Swap `Mr4SerialGatewayLink` (6 LVCMOS pins/edge) for `2–4` differential SerDes/LVDS pairs per edge (`32–64` pins total) behind the **exact same `Mr4NodeGateway` interface**.
- Swap Octal HyperRAM for `1× 16-bit LPDDR4X/LPDDR5` (`34–38` pins, `6.4–12.8 GB/s`) or `2×` Octal HyperRAM.
- Move from `5 V` USB-C to `48 V` DC distribution + vertical backside PoL VRMs (see [Road_to_Pocket_Supercomputer.md §6.3](Road_to_Pocket_Supercomputer.md#L186-L199)) when scaling from `2×2` (1K cores) to `16×16` (**65,536 cores**).
