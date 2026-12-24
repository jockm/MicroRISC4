# Track 7.2c — System-Level Power Options, DVFS & 45 nm Ceiling Study

> **Target Envelope:** Passive-cooled **USB-PD 5V/3A–9V/3A (`15–27 W` max, `5–10 W` nominal)** for a **256-core / 1K-core** MicroRISC4 cluster, while preserving existing max-speed build targets untouched (`POWER_PROFILE=perf`).

---

## 1. Grounded Baselines Entering the Model
| Target | Cores | Clock | Measured Power | Notes |
| :--- | ---: | ---: | ---: | :--- |
| **Pano G2 (`XC6SLX100-3`, 45 nm FPGA)** | 48 | 60 MHz (`84.1` Fmax) | **`656.29 mW`** (`xpwr` Prod.) | `40.4%` clock (`265.12 mW`), `17.5%` signals, `15.9%` static, `15.0%` PLL, `8.6%` logic, `2.3%` BRAM (**`13.7 mW/core`**) |
| **ASAP7 7 nm L2 top (`mr4_node256_asap7`)** | 256 | 952 MHz rep. (`≥ 2.0 GHz` true) | **`11.6 mW`** L2 top only | **`98.7%` clock!** Macro internal power awaits live Docker sweep |

> **Biggest single takeaway across *both* FPGA and ASIC:** Clock tree power dominates (`40.4%` on Spartan-6, `98.7%` on L2 ASAP7 top). Core sleep (`Track 7.1` `ClockGate`) and lower clock/voltage curves deliver far more watts saved per line of RTL than datapath micro-tweaks.

---

## 2. DVFS / Voltage–Frequency Scaling Model ($P_{\text{dyn}} \propto C V^2 f$)

Using `0.77 V` (ASAP7 nominal perf corner) as $1.00\times$ reference dynamic energy per cycle:

| Voltage Corner | Relative $V^2$ | Typical Fmax Scale | Dynamic Power @ $0.5\times f$ | Dynamic Power @ $1.0\times f$ | Best Fit |
| :---: | :---: | :---: | :---: | :---: | :--- |
| **`0.77 V`** (`perf`) | `1.00×` | `1.00×` (2.0–2.5 GHz) | `0.50×` | `1.00×` | Max-speed / active burst |
| **`0.65 V`** (`balanced`) | `0.71×` | `~0.75×` (1.5–1.8 GHz) | `0.36×` | *(N/A)* | **Sweet spot** for passive 256–1K core USB-PD |
| **`0.60 V`** (`lowpower`) | `0.61×` | `~0.55×` (1.0–1.2 GHz) | `0.30×` | *(N/A)* | Always-on / thermal-limited **1K-core** |

- **Key scaling implication:** Dropping `0.77 V → 0.65 V` cuts **29% dynamic energy/op** even *before* reducing frequency. Paired with `POWER_PROFILE=lowpower` (clock-gated sleep for idle workers + ALU operand isolation + NoC zero-toggle idle hold), an active **256-core** chip stays comfortably inside **5–10 W nominal**, and **1K-core** fits inside **15–27 W USB-PD** under realistic duty cycles (10–40% active workers).
- **To replace estimates with measured ASAP7 lib numbers (requires Docker):**
  ```sh
  python3 tools/sweep_asap7_pareto.py --level tile --vts rvt,lvt,mixed --freqs-mhz 500,1000,2000,2500 --execute
  ```

---

## 3. Power Gating (MTCMOS) & Body Biasing (Dark-Silicon Leakage)
- **Why it matters at 1K–64K cores:** Even with `ClockGate` (`sleepQ = 1`) cutting dynamic power to near zero, **sub-threshold leakage** scales linearly with total transistor count. At 64K cores on a credit-card die, idle leakage becomes the hard thermal floor.
- **MTCMOS header switches (per-tile or per-supertile):**
  - Gate `VDD` to idle 16-core supertiles (`mr4_supertile_4x4`) while keeping NoC router + `PWR_CTRL` wake logic + SRAM retention rails on `VDD_AON`.
  - Best paired with **coarse task batching** so wake/inrush energy is amortized over >10K cycles.
- **Reverse Body Bias (RBB) / FDSOI:**
  - Applying reverse body bias to sleeping tiles cuts leakage `5–10×` with fast wake (no full rail collapse), making it the strongest complement to `Track 7.1` sleep on future FD-SOI / multi-Vt processes.

---

## 4. 45 nm Nangate Ceiling Notes (Future 45 nm Spins)
Baseline: **`mr4_asic_fakeram` = `1.956 GHz`** (single-Vt ceiling, `sramDiv=4`, `0` DRC).

To push beyond ~2.0 GHz on 45 nm without breaking ISA compatibility:
1. **Multi-Vt cell library:** Swap critical-path cones (decode, Kogge-Stone prefix carry, forwarding mux) to `LVT`/`SLVT` while keeping non-critical regs on `RVT`/`HVT` to cap leakage.
2. **Deeper pipeline (10–12 stages):** Split IF/ID tag/pre-decode and EX1/EX2 further to cut FO4 depth per stage; trade slightly higher branch-mispredict penalty (mitigated by `BTB32`) for higher clock ceiling.
3. **IF / L0 pre-decode:** Pre-decode dual-slot bundle boundaries and immediate fields on refill into the L0 loop buffer so the tight inner loop skips fetch-time decode logic.
4. **Pulsed latches & dual-issue IPC:** Replace edge-triggered pipeline FFs with pulsed latches (smaller clock-to-Q + time borrowing across stage boundaries); evaluate narrow **dual-issue** only after memory/NoC bandwidth proves it won't starve.
