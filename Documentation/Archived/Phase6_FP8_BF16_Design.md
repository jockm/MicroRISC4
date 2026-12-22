# Phase 6 — Track 6.4a: `FP8x2` / `FP8` & `BF16` Design Specification

> **Status:** Design complete; both accelerators **OFF by default** (`enableFp8 = false`, `enableBf16 = false`) so existing FPGA/ASIC builds are unaffected.

## 1. Number Formats

### 1.1 `FP8` / `FP8x2` (OCP FP8 v1.0, 2 lanes packed per 16-bit word)
- Word packing: `{lane1[15:8], lane0[7:0]}`. Scalar `fp8` occupies `lane0` (`[7:0]`, upper byte `0x00`).
- **Default mode — `E4M3FN`** (`fmt = 0`): 1 sign, 4 exponent (bias 7), 3 mantissa.
  - No infinities; finite saturating range `±448.0`.
  - NaN encoding: `0x7F` / `0xFF` (`s, 1111, 111`).
  - Subnormals: `exp == 0, man != 0`, value `(-1)^s · 2^-6 · (man / 8)`.
- **Optional mode — `E5M2`** (`fmt = 1`, bit 6 of `FP8_CMD_STAT`): 1 sign, 5 exponent (bias 15), 2 mantissa.
  - IEEE-754-like `Inf` (`0x7C` / `0xFC`) and `NaN` (`exp == 31, man != 0`).
  - Finite range `±57,344.0`, subnormals `(-1)^s · 2^-14 · (man / 4)`.

### 1.2 `BF16` (Brain Floating Point, 1 lane per 16-bit word)
- Layout: `{sign[15], exp[14:7], man[6:0]}` (8-bit exponent, bias 127, 7-bit mantissa — exact top 16 bits of IEEE-754 `binary32`).
- Rounding: **Round-to-Nearest-Even (RNE)**.
- Specials: `±0`, `±Inf` (`0x7F80` / `0xFF80`), canonical `qNaN = 0x7FC0`.
- Sticky flags: `{NV[4], DZ[3], OF[2], UF[1], NX[0]}` matching `Fpu16Accelerator`.
- Zero DSPs: iterative 8-bit shift-add multiply / 10-bit restoring divide / digit-by-digit sqrt (or `rohd_hcl` `floating_point` reference verified against Python/Dart golden model).

## 2. MMIO Register Maps & `CPU_CAPS` Bits

| Unit | `CpuConfig` Flag | `CPU_CAPS` (`0x001C`) | MMIO Range |
| --- | --- | --- | --- |
| `Fp8x2Accelerator` | `enableFp8 = false` | `capFp8 = 1 << 14` (`0x4000`) | `0x0050–0x0054` |
| `Bf16Accelerator` | `enableBf16 = false` | `capBf16 = 1 << 15` (`0x8000`) | `0x0058–0x005C` |

### 2.1 `Fp8x2Accelerator` (`0x0050–0x0054`, mirrors `Fp4x4Accelerator`)
- `0x0050 FP8_A` (R/W): Packed `fp8x2` operand A (or `f16`/`bf16` for conversion/pack).
- `0x0051 FP8_B` (R/W): Packed `fp8x2` operand B (or lane selector `[0]`).
- `0x0052 FP8_CMD_STAT` (R/W): W = `{fmt@6, lane@4, cmd[3:0]}` (`fmt: 0=E4M3FN, 1=E5M2`); R = `{15'b0, busy}`.
- `0x0053 FP8_RES` (R): 16-bit result (`fp8x2`, scalar `fp8` in `[7:0]`, or `f16`).
- `0x0054 FP8_ACC` (R/W): Running `f16` accumulator for `DOT_ACC` (cleared by writing `0`).
- Opcodes: `0x0 ADD`, `0x1 SUB`, `0x2 MUL`, `0x3 MIN`, `0x4 MAX`, `0x5 ABS`, `0x6 NEG`, `0x7 DOT` (2-lane → `f16`), `0x8 DOT_ACC` (`ACC += dot(A, B)`), `0x9 F16_TO_FP8`, `0xA FP8_TO_F16`, `0xB PACK_F16`, `0xC EXTRACT`.

### 2.2 `Bf16Accelerator` (`0x0058–0x005C`, mirrors `Fpu16Accelerator`)
- `0x0058 BF16_A` (R/W): Operand A (`bf16` or `int16`/`uint16` for `ITOF`/`UTOF`).
- `0x0059 BF16_B` (R/W): Operand B (`bf16`).
- `0x005A BF16_CMD_STAT` (R/W): W = `{clr_flags@15, cmd[3:0]}`; R = `{10'b0, flags[4:0], busy}`.
- `0x005B BF16_RES` (R): 16-bit result (`bf16`, `int16`/`uint16`, or `FCMP` mask).
- `0x005C BF16_FLAGS` (R/W): Sticky IEEE-754 flags `{11'b0, NV, DZ, OF, UF, NX}`.
- Opcodes: identical `0x0–0xD` table as `Fpu16Accelerator` (`FADD`..`FMAX`), plus `0xE F16_TO_BF16`, `0xF BF16_TO_F16`.

## 3. Vector & Matrix Sizing Decision

- **Decision:** Keep **word-packed register SIMD lanes fixed** (`fp4x4` = 4 lanes, `fp8x2` = 2 lanes, `f16`/`bf16` = 1 lane) because MicroRISC4 is a 16-bit register ISA with no wide vector register file.
- Arbitrary-length vectors and tiled matrices (e.g., `16×16`, `32×32`, `N×K`) are handled cleanly in SRAM via the existing `VectorEngine` DMA (`VEC_LEN`, `VEC_STRIDE`, `VEC_DST_STRIDE`) without complicating ACT4 syntax or bloating `CpuCore` area.
- **No configurable matrix syntax in ACT4** for Phase 6; keep `fp8` / `fp8x2` / `bf16` types crisp and zero-overhead.

## 4. Deferred Research Note: Posits & LNS

- **Posits (`posit16, es=1` / `posit8, es=0`):** Tapered-precision regime decoding adds variable-length barrel-shift logic (extra LUT4s and critical-path depth) with no ecosystem interop advantage over OCP `FP8` / `BF16`. Keep deferred to Phase 7+ research.
- **Logarithmic Number System (LNS16):** Turns multiply/divide into integer add/sub, but add/sub requires large Mitchell/SBDR lookup tables (~10–20 KB or multi-cycle ROM) that rival `Fpu16Accelerator` area while breaking IEEE-754 compatibility. Keep deferred to Phase 7+ research.
