# MicroRISC4 Shuttle Tapeout Signoff Package (`tapeout/`)

Reproducible release & signoff kit for MicroRISC4's open-PDK silicon tapeout candidates (Phase 4, Track N.1).

---

## 1. Frozen Tapeout Candidates

| Candidate ID | Top Module | PDK / Process | Footprint | Memory Architecture | Closed Metrics / Target |
| :--- | :--- | :--- | :---: | :--- | :--- |
| `tt_um_mr4_sky130hd` | `tt_um_mr4` | SkyWater `sky130hd` (130 nm) | `331.66 × 225.76 µm` (`0.0749 mm²`, TT 2×2 tile) | External QSPI PSRAM / Flash XIP + 256×16 synth Boot ROM + 16×16 scratchpad (0 mocked SRAM) | `50 MHz` board clock (`20 ns`), 0 DRC, Post-Route GLS PASS |
| `tt_um_mr4_sg13g2` | `tt_um_mr4` | IHP `ihp-sg13g2` (130 nm) | `629.28 × 313.74 µm` (`0.1974 mm²`, TT 3×2 tile) | External QSPI PSRAM / Flash XIP + 256×16 synth Boot ROM + 16×16 scratchpad (0 mocked SRAM) | `50 MHz` board clock (`20 ns`), 0 DRC, Post-Route GLS PASS |
| `mr4_quad_top_sram_sg13g2` | `mr4_quad_top` | IHP `ihp-sg13g2` (130 nm) | `1850 × 1850 µm` (`3.42 mm²`, 2×2 hierarchical tiles) | 4 cores + 8× real hard `RM_IHPSG13_1P_1024x16_c2_bm_bist` (`16 KB` SRAM) + registered Lean Ring | `100 MHz` target (`10 ns`), 0 DRC, Hierarchical Post-Route GLS PASS |

---

## 2. Pinout Datasheets

### 2.1 Tiny Tapeout QSPI-XIP Core (`tt_um_mr4`)

Matches the standard Tiny Tapeout QSPI PMOD (`uio[7:0]`) and UART demo-board pinout:

| Pin | Direction | Signal | Description |
| :--- | :---: | :--- | :--- |
| `clk` | Input | `clk` | System clock (`50 MHz` nominal, `UART_DIV = 432` → `115,741` baud) |
| `rst_n` | Input | `rst_n` | Active-low synchronous reset (hold low >= 12 clocks on cold boot) |
| `ena` | Input | `ena` | Tiny Tapeout project enable (`1` when selected) |
| `ui_in[0]` | Input | `uart_rxd` | UART RX serial input (8-N-1, idle high) |
| `ui_in[1]` | Input | `boot_from_flash` | `0` = PSRAM `CS1` (`uio[6]`) reads/writes; `1` = Flash `CS0` (`uio[0]`) XIP reads |
| `ui_in[7:2]` | Input | Reserved | Tie low (`0`) |
| `uo_out[0]` | Output | `uart_txd` | UART TX serial output (8-N-1, idle high) |
| `uo_out[1]` | Output | `qspi_active` | High while external QSPI `CS0` or `CS1` is asserted |
| `uo_out[2]` | Output | `uart_rx_valid` | High while an unread UART RX byte is latched |
| `uo_out[3]` | Output | `uart_tx_busy` | High while UART TX is shifting a frame |
| `uo_out[7:4]` | Output | `debug_pc[3:0]` | Live lower 4 bits of CPU PC (visual heartbeat LEDs) |
| `uio[0]` | Output | `qspi_flash_cs_n` | Active-low Chip Select 0 — QSPI Flash (W25Q) |
| `uio[1]` | Bidir | `qspi_sd[0]` / MOSI | QSPI data bit 0 (tristate controlled by `uio_oe[1]`) |
| `uio[2]` | Bidir | `qspi_sd[1]` / MISO | QSPI data bit 1 (tristate controlled by `uio_oe[2]`) |
| `uio[3]` | Output | `qspi_sck` | QSPI serial clock |
| `uio[4]` | Bidir | `qspi_sd[2]` | QSPI data bit 2 (tristate controlled by `uio_oe[4]`) |
| `uio[5]` | Bidir | `qspi_sd[3]` | QSPI data bit 3 (tristate controlled by `uio_oe[5]`) |
| `uio[6]` | Output | `qspi_ram_a_cs_n` | Active-low Chip Select 1 — APS6404L QSPI PSRAM A (`128 KB` / `64K × 16-bit`) |
| `uio[7]` | Output | `qspi_ram_b_cs_n` | Active-low Chip Select 2 — optional PSRAM B |

### 2.2 4-Tile Hard-SRAM Shuttle Chip (`mr4_quad_top`)

| Pin | Direction | Signal | Description |
| :--- | :---: | :--- | :--- |
| `clk` | Input | `clk` | Global chip clock (`100 MHz` nominal, `UART_DIV = 868` → `115,207` baud) |
| `rst_n` | Input | `rst_n` | Active-low global reset |
| `uart_rxd` | Input | `uart_rxd` | Tile 0 UART RX (8-N-1, idle high) |
| `uart_txd` | Output | `uart_txd` | Tile 0 UART TX (8-N-1, idle high) |
| `debug_pc[15:0]` | Output | `debug_pc[15:0]` | Tile 0 live 16-bit Program Counter |

---

## 3. Silicon Bring-Up Protocols

### 3.1 `tt_um_mr4` Boot ROM Protocol (`115200` baud, 8-N-1 @ `50 MHz`)
1. Release `rst_n` (`0 → 1`) with `ena = 1`, `ui_in[1] = 0` (PSRAM boot).
2. Chip immediately prints cold-boot banner: **`MR4 TT\r\n`** (`8` bytes).
3. Interactive binary commands over `ui_in[0]` / `uo_out[0]`:
   - **Ping:** send `'?'` (`0x3F`) → chip replies `'!'` (`0x21`).
   - **Load PSRAM:** send `'L'` (`0x4C`), `addr_lo`, `addr_hi`, `len_lo`, `len_hi`, followed by `len` little-endian 16-bit words (`lo`, `hi`) → chip writes words to QSPI PSRAM and replies `'K'` (`0x4B`).
   - **Peek PSRAM:** send `'P'` (`0x50`), `addr_lo`, `addr_hi` → chip replies 2 bytes (`word_lo`, `word_hi`).
   - **Go (Execute):** send `'G'` (`0x47`), `addr_lo`, `addr_hi` → chip echoes `'G'` and jumps to `addr` directly in QSPI PSRAM XIP.
4. Reference bring-up test payload: [asic/mr4_tiny/tiny_payload.asm](../asic/mr4_tiny/tiny_payload.asm) (writes `0xCAFE` → `[0x0500]`, increments to `0xCAFF` → `[0x0501]`, prints `"OK!"`).
5. Automated host bring-up script:
   ```bash
   # Offline protocol loopback self-test (no hardware required):
   python3 tapeout/scripts/tt_bringup.py --selftest

   # Live Tiny Tapeout demo board bring-up:
   python3 tapeout/scripts/tt_bringup.py --port /dev/tty.usbmodem* --asm asic/mr4_tiny/tiny_payload.asm
   ```

### 3.2 `mr4_quad_top` Boot & Lean Ring Self-Test (`115200` baud, 8-N-1 @ `100 MHz`)
1. Release `rst_n` (`0 → 1`): all 4 tiles boot from unified `mr4src/asm/asic_tile_boot.asm`.
2. Tile 0 prints **`MR4 TILE0 OK\r\n`**.
3. Tile 0 sends a hardware Lean Ring MBOX doorbell across Tiles `1 → 2 → 3 → 0` (Trap 14 ISR + `ERET`), verifying all 4 cores & 8 hard SRAMs, then prints **`RING PASS\r\n`**.
4. Tile 0 enters interactive UART echo loop.

---

## 4. Reproducible Signoff & Release Packaging Workflow

### Step 1 — Preflight & RTL Verification (Host, zero Docker)
```bash
make tapeout-verify
```
Runs:
- `python3 tools/check_orfs_config.py` across all ORFS configs (`0` errors, `0` warnings)
- `python3 tapeout/scripts/package_release.py --verify-only` (scans candidate configs & RTL for zero FPGA primitives, checks any existing ORFS signoff reports)
- `python3 tapeout/scripts/tt_bringup.py --selftest` (verifies exact binary `'?'`/`'L'`/`'P'`/`'G'` wire framing)

### Step 2 — Full P&R, 4-State RTL Sim & Post-Route Gate-Level Simulation (Docker ORFS + Icarus)
- **Tiny Tapeout (`sky130hd` / `ihp-sg13g2`):**
  ```bash
  make tiny-check tiny-sim TINY_PLATFORM=sky130hd
  make tiny-flow tiny-gls  TINY_PLATFORM=sky130hd
  make tiny-flow tiny-gls  TINY_PLATFORM=ihp-sg13g2
  ```
- **4-Tile Hard-SRAM Shuttle (`ihp-sg13g2`):**
  ```bash
  make asic-tile-sram-check asic-quad-sram-sim ASIC_SRAM_PLATFORM=ihp-sg13g2
  make asic-tile-sram-flow  asic-quad-sram-flow asic-quad-sram-gls ASIC_SRAM_PLATFORM=ihp-sg13g2
  ```

### Step 3 — Foundry DRC / LVS / Multi-Corner SDF-STA Signoff & Release Freeze
```bash
# Print exact KLayout DRC, netgen LVS, and multi-corner STA signoff commands:
python3 tapeout/scripts/package_release.py --target tt_um_mr4_sky130hd --print-signoff-cmds

# Freeze release bundle under tapeout/releases/<target>/ with manifest.json + SHA256SUMS.txt:
make tapeout-package TAPEOUT_TARGET=tt_um_mr4_sky130hd
```

---

## 5. Signoff Checklist

| Gate | Tool / Target | Requirement |
| :--- | :--- | :--- |
| ORFS Config & Hierarchy Preflight | `make orfs-preflight` | 0 errors, 0 warnings |
| Zero FPGA Primitives in ASIC RTL | `package_release.py --verify-only` | 0 hits (`EHXPLLL`, `ODDRX1F`, `ram_style`, `$readmemh`) |
| 4-State RTL Simulation | `make tiny-sim` / `make asic-quad-sram-sim` | PASS (`0xDEAD` dirty SRAM, exact UART output) |
| ORFS Route & Final DRC | `6_final_drc.rpt` | `0` DRC violations |
| Logical Equivalence Check (LEC) | `6_final_lec` | Equivalent (`PASS`) |
| Antenna Verification | `grt_antennas.log` / `5_2_route` | `0` unresolved antenna violations |
| Post-Route Gate-Level Simulation | `make tiny-gls` / `make asic-quad-sram-gls` | PASS through exact top-level pins |
| External Foundry DRC & LVS | KLayout DRC + `netgen` LVS (`iic-osic-tools`) | `0` DRC errors, `Circuits match uniquely` |
| Frozen Artifact Integrity | `tapeout/releases/<target>/SHA256SUMS.txt` | All `GDS`/`LEF`/`SPEF`/`V`/`SDC` checksummed |
