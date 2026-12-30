# Road to BigMem (`BankMmu` + Multi-Board SDRAM/DDR Backing)

> **Status:** Planned (not yet started)
> **Goal:** Enable `BankMmu` (`CPU_CAPS2.b2`, `BANK_SEL0..3` at `0x0060`–`0x0063`) across all four FPGA boards so each core can address `512 KB+` (`16+ × 16K-word` banks) backed by onboard SDRAM/DDR, instead of being capped at a single `128 KB` (`64K-word`) unbanked space.

---

## 1. Existing Foundation

Most of the core MMU logic already exists:
- **RTL:** `hdl/mr4/lib/bank_mmu.dart` (`BankMmu`) — parameterized for any power-of-two `bankCount >= 4`, with `bankBits = (bankCount - 1).bitLength` and physical word output `{effBank, addr[13:0]}` (`bankBits + 14` bits).
- **Default Size:** `MicroRISC4Constants.defaultBankCount = 16` (`16 × 16K words = 512 KB/core`) in `hdl/mr4/lib/constants.dart`.
- **MMIO Interface:** `BANK_SEL0..3` at `0x0060`–`0x0063` (reset `0, 1, 2, 3`), capability bit `CPU_CAPS2.b2` (`0x0004` at `0x001D`).
- **Always-Pinned Windows:** Low MMIO & trap table (`0x0000`–`0x01FF`) and Memory Conveyor (`[conveyorBase .. 0xFFFF]`, default `0xFC00`–`0xFFFF` when enabled).
- **Simulator:** `tools/mr4sim.py` already models `self.bank_sel` and `self.bank_count`.
- **Gap:** `CpuConfig.enableBanking` defaults to `false` and `BankMmu.physAddr` is not yet wired into the hardware cache / external RAM controllers on the four board targets.

---

## 2. Target Board Memory Matrix

| Board | FPGA | External / In-Pkg RAM | Example Cores | Max `512 KB` Slots | Suggested Default / Core |
| :--- | :--- | :--- | :---: | :---: | :--- |
| **ULX3S v2.x/v3.x** | ECP5-85F | `IS42S16160G` **32 MB** (`16M × 16` SDRAM) | 4–48 | 64 | `512 KB` (16 banks); up to `1–2 MB` for 4–16 cores |
| **Colorlight 5A-75B rev 8.0/8.2** | ECP5-25F | `ESMT M12L64322A` **8 MB** (`2M × 32` SDRAM) | 4–8 | 16 | `512 KB` (16 banks); `4 MB` used for 8 cores |
| **Pano Logic G2 rev C** | Spartan-6 `XC6SLX100-3-FGG484` | Onboard DDR/LPDDR *(verify rev C schematic part & pins before MCB setup)* | 1–8+ | TBD | `512 KB`–`4 MB` depending on part |
| **Tang Nano 20K** | Gowin `GW2AR-LV18QN88C8/I7` | In-package **8 MB** (`2M × 32` SDRAM) | 6–8 *(est.)* | 16 | `512 KB` (16 banks); `3–4 MB` used for 6–8 cores |

### Scaling Reference (`16K-word` Bank Size)

| `bankCount` | `bankBits` | Physical Word Addr | Memory / Core |
| :---: | :---: | :---: | :---: |
| `4` | 2 bits | 16-bit | `128 KB` (`64K × 16`) |
| `8` | 3 bits | 17-bit | `256 KB` (`128K × 16`) |
| `16` *(default)* | 4 bits | 18-bit | `512 KB` (`256K × 16`) |
| `32` | 5 bits | 19-bit | `1 MB` (`512K × 16`) |
| `64` | 6 bits | 20-bit | `2 MB` (`1M × 16`) |

---

## 3. Roadmap

### Phase BM1: Core, Cache & Physical-Address Plumbing
- [ ] Step BM1.1: Wire `BankMmu` into the CPU/cache address path when `CpuConfig.enableBanking == true` so instruction fetch and data load/store both emit `physAddr` (`bankBits + 14` bits).
- [ ] Step BM1.2: Widen I-Cache / D-Cache tag widths from 16-bit virtual addresses to `(bankBits + 14)`-bit physical addresses so banks never collide in cache (and evaluate VIVT vs. PIPT aliasing if two windows map the same physical bank).
- [ ] Step BM1.3: Parameterize per-core SDRAM/DDR base stride as `bankCount * 16384` words (replacing any hardcoded `65536`-word / `128 KB` stride).
- [ ] Step BM1.4: Ensure local BRAM / pinned low-MMIO (`0x0000`–`0x01FF`) and conveyor (`[conveyorBase .. 0xFFFF]`) bypass bank translation cleanly on every memory path.
- [ ] Step BM1.5: Add a read-only `BANK_INFO` / `BANK_COUNT` discovery register at `0x0064` (free slot in `0x0064`–`0x0067`, before audio at `0x0068`) returning the number of `16K-word` banks available to the core (e.g., `16` = `512 KB`, `32` = `1 MB`; `4` if unbanked). Optionally reserve `0x0065` for local BRAM / unbanked size if needed.
- [ ] Step BM1.6: Add ROHD unit + cosim tests covering bank switching across all 4 windows, `0x0064` discovery readback, cache hits/misses on different banks at the same virtual offset, and pinned-region safety.

### Phase BM2: Software, Compiler & OS Conventions
- [ ] Step BM2.1: Add named manifest constants for `BANK_SEL0..3` (`0x0060`–`0x0063`), `BANK_INFO` (`0x0064`), and `CPU_CAPS2_BANKING` (`0x0004`) to ACT4 stdlib and assembler `.inc` headers.
- [ ] Step BM2.2: Define a safe bank-switch trampoline pattern (switching a window from code residing in a different/pinned window) and document it in `Documentation/microrisc4_memory_map_software_conventions.md`.
- [ ] Step BM2.3: Verify `tools/mr4sim.py` matches RTL behavior bit-exact for `bankCount` values of `4`, `16`, `32`, and `64` (including `0x0064` readback, pinned ranges, and out-of-range bank masking).
- [ ] Step BM2.4: Add optional Mr OS / loader awareness so apps can probe `CPU_CAPS2.b2` + `BANK_INFO` (`0x0064`) and map extra banks for buffers, assets, audio tables, or overlay code.

### Phase BM3: ULX3S-85F (`IS42S16160G`, 32 MB SDRAM)
- [ ] Step BM3.1: Add `enableBanking` / `bankCount` build knob to `ulx3s_top.dart` and `Makefile` (default `16` banks = `512 KB/core`).
- [ ] Step BM3.2: Wire widened physical addresses through the ULX3S SDRAM cache cluster and verify `addr` width covers `32 MB` (`16M` 16-bit words = `24`-bit word address).
- [ ] Step BM3.3: Synthesize, report `LUT4`/`TRELLIS_FF`/`DP16KD`/`Fmax`, and run a multi-bank write/readback stress test (all 16 banks per core, plus multi-core isolation check).

### Phase BM4: Colorlight 5A-75B (`ESMT M12L64322A`, 8 MB 32-bit SDRAM)
- [ ] Step BM4.1: Add `enableBanking` / `bankCount` build knob to `cl5_top.dart` and `Makefile`.
- [ ] Step BM4.2: Verify 32-bit SDRAM controller mapping covers the full `8 MB` (`4M` 16-bit words = `22`-bit word address) and size `bankCount` to fit the active core count (e.g., 8 cores × `512 KB` = `4 MB`, leaving `4 MB` for Ethernet/DMA/shared pool).
- [ ] Step BM4.3: Synthesize, report `LUT4`/`TRELLIS_FF`/`DP16KD`/`Fmax` (confirming `nextpnr-ecp5` fits alongside the Ethernet MAC), and run multi-bank hardware verification.

### Phase BM5: Pano Logic G2 rev C (`XC6SLX100`, ISE 14.7)
- [ ] Step BM5.1: Verify exact onboard DDR/LPDDR part, capacity, and package pins from the Pano G2 rev C schematic (do not guess pins).
- [ ] Step BM5.2: Add UCF constraints and a Spartan-6 memory controller (Xilinx MCB / MIG wrapper or lightweight controller) in `fpga/panog2/` exposing a simple word/burst interface matching MR4's cache cluster.
- [ ] Step BM5.3: Wire the `BankMmu`-enabled exported MR4 core to the DDR/LPDDR cache adapter, build in ISE 14.7, report slice/BRAM/`Fmax`, and pass multi-bank read/write + Ethernet co-existence tests.

### Phase BM6: Tang Nano 20K (`GW2AR-LV18QN88C8/I7`, 8 MB In-Package 32-bit SDRAM)
- [ ] Step BM6.1: Bring up Gowin board top + in-package 32-bit SDRAM controller (adapted from the existing `SdramCacheCluster` pattern) with `yosys` + `nextpnr-himbaechel` (or Gowin EDA).
- [ ] Step BM6.2: Wire `BankMmu` (`bankCount = 16` = `512 KB/core`, `3–4 MB` total for 6–8 cores, leaving `4–5 MB` free for shared pool / RAM disk).
- [ ] Step BM6.3: Synthesize, report `LUT4`/`FF`/`BSRAM`/`Fmax`, and verify multi-bank persistence across all cores on hardware.

---

## 4. Key Design Decisions to Resolve Before Starting

1. **Aliasing Policy:** Should hardware forbid mapping the same physical bank into two virtual windows simultaneously, or rely on PIPT tags + explicit cache flush on remap? (PIPT tags alone already avoid false hits; D-cache coherence still matters if two windows write the same physical bank.)
2. **Shared vs. Private Bank Pool:** Start with strictly **private per-core partitions** (`coreId * bankCount * 16K`), then decide later whether a subset of banks should be reserved as a shared global pool.
3. **Cache Flush on `BANK_SEL` Write:** Decide whether writing `BANK_SEL0..3` should auto-flush the affected window or rely on physical tags (physical tags are faster and avoid stalls during rapid bank switching).
4. **Power-of-Two vs. Non-Power-of-Two Total RAM:** Keep per-core `bankCount` a power of two (`BankMmu` assertion) while letting any leftover SDRAM (e.g., on 8 MB / 32 MB boards) serve as shared/RAM-disk space.

---

## 5. Verification Criteria (Done Means)

- Writing unique patterns to every bank `0..(bankCount-1)` on every core and reading them back via rotated windows `BANK_SEL0..3` passes with zero cross-bank or cross-core corruption.
- Pinned regions (`0x0000`–`0x01FF` and optional conveyor window) remain reachable regardless of `BANK_SEL0..3` values.
- `CPU_CAPS2.b2` accurately reports banking availability (1 when wired, 0 when disabled), and `BANK_INFO` (`0x0064`) returns the exact `bankCount` in `16K-word` units.
- Each board reports exact resource utilization and `Fmax` in its build summary.
