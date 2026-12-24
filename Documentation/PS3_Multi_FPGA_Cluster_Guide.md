# Stage PS-3: Multi-FPGA Mini-Cluster Build & Test Guide

> **Status:** RTL & ROHD simulation **complete** ([mr4_serial_gateway_link.dart](../hdl/mr4/lib/mr4_serial_gateway_link.dart), [serial_gateway_link_test.dart](../hdl/mr4/test/serial_gateway_link_test.dart)). **Awaiting physical multi-board hardware** (ULX3S-85F / multiple Colorlight 5A-75B boards) for live bring-up.

---

## 1. Architecture Overview

Stage PS-3 links **2 to 4 physical Lattice ECP5 boards** (ULX3S-85F and/or Colorlight 5A-75B rev 8.0) into one unified distributed-memory MicroRISC4 cluster running **64–200 live cores** over standard 3.3 V jumper wires or short twisted-pair ribbon cables:

```text
  ┌─────────────────────────┐          ┌─────────────────────────┐
  │ Board 0 (Node 0,0)      │          │ Board 1 (Node 1,0)      │
  │  Mr4MeshTile × N        │  6 wires │  Mr4MeshTile × N        │
  │  └─ Mr4NodeGateway (E)  │◄────────►│  └─ Mr4NodeGateway (W)  │
  │     └─ SerialLink (E)   │  + GND   │     └─ SerialLink (W)   │
  └───────────▲─────────────┘          └───────────▲─────────────┘
              │ 6 wires + GND                      │ 6 wires + GND
              ▼                                    ▼
  ┌─────────────────────────┐          ┌─────────────────────────┐
  │ Board 2 (Node 0,1)      │          │ Board 3 (Node 1,1)      │
  │  Mr4MeshTile × N        │  6 wires │  Mr4MeshTile × N        │
  │  └─ Mr4NodeGateway (E)  │◄────────►│  └─ Mr4NodeGateway (W)  │
  │     └─ SerialLink (E)   │  + GND   │     └─ SerialLink (W)   │
  └─────────────────────────┘          └─────────────────────────┘
```

Each inter-board edge wraps the Stage PS-2 credit-based 2-VC `Mr4NodeGateway` (`VC_DATA = 0`, `VC_CTRL = 1`) in a **`Mr4SerialGatewayLink`** bridge that reduces the parallel off-chip link to **6 signal wires + GND** per edge.

### Wire Protocol (Fixed 64-Bit Frame, MSB-First)

| Bits | Field | Description |
| :--- | :--- | :--- |
| `[63:61]` | `sync_hdr` | Fixed `3'b101` alignment marker |
| `[60]` | `flit_v` | `1` = carries valid flit, `0` = credit-only frame |
| `[59]` | `vc` | `0` = `VC_DATA`, `1` = `VC_CTRL` (Trap 14 doorbell) |
| `[58]` | `type` | `0` = Data FIFO, `1` = MBOX Doorbell |
| `[57:56]` | `cred_ret` | `[1]` = `VC_CTRL` credit return, `[0]` = `VC_DATA` credit return |
| `[55:40]` | `src[15:0]` | Full Cluster source ID (zero-extended if `idWidth < 16`) |
| `[39:24]` | `dst[15:0]` | Full Cluster destination ID (zero-extended if `idWidth < 16`) |
| `[23:8]` | `pay[15:0]` | 16-bit payload word |
| `[7:0]` | `crc8[7:0]` | CRC-8/ATM (poly `0x07`, init `0x00`) over bits `[63:8]` |

- **Zero dropped credits:** Incoming credit-return pulses during frame shift are latched into 4-bit saturating pending counters (`tx_pc0`, `tx_pc1`) and piggybacked onto subsequent outgoing frames.
- **Fault protection:** Any frame failing `sync_hdr == 3'b101` or CRC-8 is dropped (`gw_rx_valid = 0`) and increments the sticky 8-bit `crc_err_count` diagnostic output.
- **Clock divider (`bitDiv`):** Set `bitDiv = 4` or `8` on 50 MHz ECP5 boards for conservative `6.25–12.5 MHz` jumper-wire transfers (use `bitDiv = 1` for fast simulation or matched-length differential adapters).

---

## 2. Physical Wiring & Safety Rules

> **⚠️ Electrical Safety (3.3 V LVCMOS Only):**
> - Connect a **shared `GND` wire** directly between every pair of linked boards **before** connecting signal lines.
> - Power boards from **5 V USB** or their regulated supply; keep all inter-board GPIO banks strictly at **3.3 V LVCMOS** (`IO_TYPE=LVCMOS33`).
> - Keep jumper wires **≤ 15 cm** (twist each signal wire with a ground return for links above 10 MHz).

### Signals Per Inter-Board Edge (Cross TX ↔ RX)

| Board A Signal | Direction | Board B Signal | Notes |
| :--- | :---: | :--- | :--- |
| `ser_tx_frame` | → | `ser_rx_frame` | Active-high frame envelope (64 bits) |
| `ser_tx_data` | → | `ser_rx_data` | MSB-first serial bit stream |
| `ser_tx_clk` | → | `ser_rx_clk` | Bit clock reference (for optional async RX sampling) |
| `ser_rx_frame` | ← | `ser_tx_frame` | Return active-high frame envelope |
| `ser_rx_data` | ← | `ser_tx_data` | Return MSB-first serial bit stream |
| `ser_rx_clk` | ← | `ser_tx_clk` | Return bit clock reference |
| `GND` | ↔ | `GND` | **Mandatory common ground reference** |

### Known Board Pins (from Repo LPFs)

- **Colorlight 5A-75B rev 8.0** ([cl5_v8.lpf](../hdl/mr4/boards/cl5/cl5_v8.lpf)):
  - Clock: `clk_25mhz` = `P6`
  - UART (J19): `uart_txd` = `T6`, `uart_rxd` = `R7`
  - **Inter-board link pins:** Assign 6 free **3.3 V HUB75 J1/J2 header** pins per edge (add `LOCATE COMP` + `IOBUF ... IO_TYPE=LVCMOS33` to a copy of `cl5_v8.lpf` matching your ribbon adapter — avoid SDRAM pins `A2–A10`, `B2–B10`, `C3–C10`, `D5–D9`, `E5–E9`).
- **ULX3S-85F** ([ulx3s_v20.lpf](../hdl/mr4/boards/ulx3s/ulx3s_v20.lpf)):
  - Assign 6 free **3.3 V `gp[]` / `gn[]` GPIO header** pins per edge (add `LOCATE COMP` + `IOBUF ... IO_TYPE=LVCMOS33` in a board LPF copy).

### Node ID Strapping (`{node_y, node_x}`)

| Topology | Board | `node_id` | Active Edges |
| :--- | :--- | :---: | :--- |
| **2-Board (`1×2`)** | Board 0 | `(0,0)` = `0x00` | East → Board 1 West |
| **2-Board (`1×2`)** | Board 1 | `(1,0)` = `0x01` | West → Board 0 East |
| **4-Board (`2×2`)** | Board 0 | `(0,0)` = `0x00` | East → B1 West, South → B2 North |
| **4-Board (`2×2`)** | Board 1 | `(1,0)` = `0x01` | West → B0 East, South → B3 North |
| **4-Board (`2×2`)** | Board 2 | `(0,1)` = `0x02` | North → B0 South, East → B3 West |
| **4-Board (`2×2`)** | Board 3 | `(1,1)` = `0x03` | North → B1 South, West → B2 East |

---

## 3. Running Automated Pre-Hardware Verification (Already Passing)

Run the ROHD unit and end-to-end link tests from the repo root (or `hdl/mr4`):

```bash
cd hdl/mr4
dart test test/serial_gateway_link_test.dart
dart test test/node_gateway_test.dart
dart test test/cluster4_cpu_test.dart
```

What these verify before touching hardware:
- `serial_gateway_link_test.dart`:
  1. `VC_DATA` + `VC_CTRL` framing and **piggybacked pending credit returns** (zero lost credits during busy shifting).
  2. **CRC-8 single-bit corruption drop** (`gw_rx_valid == 0`, `crc_err_count == 1`).
  3. **Full-duplex 2-board loopback:** `Mr4NodeGateway ↔ Mr4SerialGatewayLink ↔ wire ↔ Mr4SerialGatewayLink ↔ Mr4NodeGateway` carrying simultaneous `VC_DATA` (`0x1234`) and Trap 14 `VC_CTRL` (`0xC014`).
- `node_gateway_test.dart`: 2-VC credit exhaustion bypass, N/S `dst_tile_x` pure-XY dispatch, boot wave hop, and **4-Node `2×2 × 4×4 = 64` router cluster**.
- `cluster4_cpu_test.dart`: **4-Node 16-core full-CPU cluster** running unmodified `node256_boot.asm` → **`NODE256 PASS`** over UART.

---

## 4. Building Bitstreams When Hardware Is Available

1. **Create per-board LPF copies** (do not overwrite the shared base LPFs) adding the 6-wire `ser_tx_*` / `ser_rx_*` ports for each active edge (`e_`, `w_`, `n_`, `s_`).
2. **Generate & build per-board bitstreams** with unique `node_id` (`0..3`) and conservative `bitDiv = 8` (`6.25 MHz` @ 50 MHz system clock):
   ```bash
   # Example: verify existing single-board builds first
   make cl5-detect
   make cl5-bit CL5_NOC_CORES=16
   # Flash Board 0 (Node 0,0) ... Board 3 (Node 1,1) with their node_id-specific bitstreams
   make cl5-prog
   ```
3. **Host UART:** Connect a USB-UART adapter to **Board 0 (Node 0,0)** only (`T6`/`R7` on Colorlight 5A-75B J19) and open the serial terminal:
   ```bash
   make cl5-term
   ```

---

## 5. Step-by-Step Hardware Bring-Up & Smoke Test

1. **Single-Board External Loopback (1 board, 3 jumper wires):**
   - Wire `ser_tx_frame → ser_rx_frame`, `ser_tx_data → ser_rx_data`, `ser_tx_clk → ser_rx_clk` on the same board.
   - Send a `VC_DATA` flit + Trap 14 `VC_CTRL` doorbell out the East gateway; confirm loopback arrives cleanly and **`crc_err_count == 0`**.
2. **2-Board Link Bring-Up (Board 0 ↔ Board 1):**
   - Power off both boards. Connect common `GND` first, then the 6 crossed TX/RX wires (`B0 East ↔ B1 West`).
   - Power on both boards. Hold both in reset briefly, release Board 1 then Board 0.
   - Verify cross-board `send`/`recv` (`VC_DATA`) and round-trip Trap 14 doorbell (`VC_CTRL`) with `crc_err_count == 0`.
   - If `crc_err_count > 0`: double `bitDiv` (`8 → 16 → 32`), shorten jumper wires, or add interleaved `GND` return wires.
3. **4-Board Full Cluster Test (Nodes 0..3):**
   - Add Board 2 (Node `0,1`) and Board 3 (Node `1,1`) with the 4-edge cabling table above.
   - Load `node256_boot.asm` (spanning-tree 4-word broadcast boot + Trap 14 sweep across all workers on all 4 boards).
   - **Pass criterion:** Board 0 UART prints `MR4 NODE256 OK` followed by **`NODE256 PASS`**, with `crc_err_count == 0` on all 4 inter-board links.
4. **Throughput Check (Optional):**
   - Step `bitDiv` down (`16 → 8 → 4 → 2`) while re-running the cluster test to find the highest error-free link clock for your physical cabling.

---

## 6. Troubleshooting

| Symptom | Likely Cause | Fix |
| :--- | :--- | :--- |
| `crc_err_count` increments steadily | Signal integrity / ringing or missing common `GND` | Verify common `GND`, shorten wires, increase `bitDiv` |
| Packets work one way only | TX/RX pair not crossed on `frame` or `data` | Swap `ser_tx_*` ↔ `ser_rx_*` on that edge |
| Stalls after exactly `maxCredits` (4) flits | Credit returns blocked or corrupted | Check reverse link continuity and `crc_err_count` |
| `NODE256 FAIL` on UART | Worker mismatch or wrong `node_id` strapping | Verify each board's strapped `{node_y, node_x}` and reset order |
