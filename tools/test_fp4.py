#!/usr/bin/env python3
"""
tools/test_fp4.py - Bit-Exact Co-Simulation Verification Suite for OCP MXFP4 (E2M1)
fp4 / fp4x4 Accelerator, Software Fallback & Simulators (Phase 5 Track R.1b)

Verifies 100% bit-for-bit parity across ALL FOUR implementations:
  1. Pure-Python reference oracle (exact double / IEEE-754 RNE)
  2. Python simulator (`tools/mr4sim.py --enable-fp4`) via `lib/fp4.a4`
  3. Native C99 simulator (`tools/mr4sim_fast.c` via `mr4sim_accel.py`) via `lib/fp4.a4`
  4. Pure software fallback (`lib/fp4_soft.a4`, `enable_fp4=False`)
  5. Optional ROHD RTL (`hdl/mr4/test/fp4x4_accelerator_test.dart`, on by default)

Test coverage:
  - Exhaustive 16x16 = 256 pairs for 4-lane ADD, SUB, MUL, MIN, MAX (320 packed ops)
  - Exhaustive 16 codes x 4 lanes for ABS, NEG, EXTRACT, FP4_TO_F16
  - Exact RNE boundary sweep (52 f16 values incl. all 7 midpoints ±1 ULP, subnormals,
    ±0.0, ±Inf, qNaN/sNaN) for F16_TO_FP4 & lane-selective PACK_F16
  - Exact 4-lane fused DOT (corners + cancellation + max ±144.0 + min ±0.25 + mixed)
  - 2-cycle IEEE-754 RNE DOT_ACC (seed, multi-step, RNE ties, subnormals, cancellation,
    overflow to ±Inf, NaN propagation)
  - CPU_CAPS.b11 (0x0800) presence check & MMIO gating when disabled
"""

from __future__ import annotations

import argparse
import math
import os
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))

import mr4sim
import mr4sim_accel

# ==============================================================================
# Independent Pure-Python IEEE-754 / OCP MXFP4 (E2M1) Reference Oracle
# ==============================================================================
E2M1_MAG2 = (0, 1, 2, 3, 4, 6, 8, 12)
E2M1_F16_POS = (0x0000, 0x3800, 0x3C00, 0x3E00, 0x4000, 0x4200, 0x4400, 0x4600)


def decode_e2m1(nib: int) -> float:
    n = nib & 0xF
    mag = E2M1_MAG2[n & 7] * 0.5
    return -mag if (n & 8) else mag


def f16_to_float(h: int) -> float:
    sgn = -1.0 if (h & 0x8000) else 1.0
    exp = (h >> 10) & 0x1F
    frac = h & 0x3FF
    if exp == 0:
        if frac == 0:
            return -0.0 if (h & 0x8000) else 0.0
        return sgn * (frac / 1024.0) * (2.0 ** -14)
    if exp == 31:
        if frac == 0:
            return sgn * math.inf
        return math.nan
    return sgn * (1.0 + frac / 1024.0) * (2.0 ** (exp - 15))


def float_to_f16(x: float) -> int:
    if math.isnan(x):
        return 0x7E00
    neg = math.copysign(1.0, x) < 0.0
    sign_bit = 0x8000 if neg else 0x0000
    ax = abs(x)
    if ax == 0.0:
        return sign_bit
    if math.isinf(ax):
        return sign_bit | 0x7C00
    if ax < 2.0 ** -14:
        scaled = ax / (2.0 ** -24)
        fl = math.floor(scaled)
        rem = scaled - fl
        mant = fl + (1 if (rem > 0.5 or (rem == 0.5 and (fl & 1))) else 0)
        if mant >= 1024:
            return sign_bit | 0x0400
        return sign_bit | mant
    e = math.floor(math.log2(ax))
    while ax < 2.0 ** e:
        e -= 1
    while ax >= 2.0 ** (e + 1):
        e += 1
    sig = (ax / (2.0 ** e) - 1.0) * 1024.0
    fl = math.floor(sig)
    rem = sig - fl
    frac = fl + (1 if (rem > 0.5 or (rem == 0.5 and (fl & 1))) else 0)
    if frac >= 1024:
        frac = 0
        e += 1
    biased = e + 15
    if biased >= 31:
        return sign_bit | 0x7C00
    return sign_bit | (biased << 10) | frac


def ref_float_to_fp4(x: float, neg_zero: bool = False) -> int:
    if math.isnan(x):
        return 0
    neg = neg_zero if x == 0.0 else (math.copysign(1.0, x) < 0.0)
    ax = abs(x)
    if ax <= 0.25:
        code = 0
    elif ax < 0.75:
        code = 1
    elif ax <= 1.25:
        code = 2
    elif ax < 1.75:
        code = 3
    elif ax <= 2.5:
        code = 4
    elif ax < 3.5:
        code = 5
    elif ax <= 5.0:
        code = 6
    else:
        code = 7
    return (8 if neg else 0) | code


def ref_addsub(a: int, b: int, sub: bool) -> int:
    sa = (a >> 3) & 1
    sb = ((b >> 3) & 1) ^ (1 if sub else 0)
    va = decode_e2m1(a)
    vb = -decode_e2m1(b) if sub else decode_e2m1(b)
    neg_z = (va == 0.0 and vb == 0.0 and sa == 1 and sb == 1)
    return ref_float_to_fp4(va + vb, neg_zero=neg_z)


def ref_mul(a: int, b: int) -> int:
    neg = (((a >> 3) ^ (b >> 3)) & 1) != 0
    return ref_float_to_fp4(decode_e2m1(a) * decode_e2m1(b), neg_zero=neg)


def ref_minmax(a: int, b: int, is_max: bool) -> int:
    va = decode_e2m1(a)
    vb = decode_e2m1(b)
    if va == 0.0 and vb == 0.0:
        a_lt = bool((a & 8) and not (b & 8))
    else:
        a_lt = va < vb
    return (b if a_lt else a) if is_max else (a if a_lt else b)


def pack4(l0: int, l1: int, l2: int, l3: int) -> int:
    return (l0 & 0xF) | ((l1 & 0xF) << 4) | ((l2 & 0xF) << 8) | ((l3 & 0xF) << 12)


def compile_act4(src_text: str, tmpdir: Path, name: str, extra_flags: list[str] | None = None) -> Path:
    src = tmpdir / f"{name}.a4"
    asm = tmpdir / f"{name}.asm"
    bin_path = tmpdir / f"{name}.bin"
    src.write_text(src_text, encoding="utf-8")

    cmd = [sys.executable, str(ROOT / "tools" / "act4c.py"), "-I", str(ROOT / "lib")]
    if extra_flags:
        cmd.extend(extra_flags)
    cmd.extend([str(src), "-o", str(asm)])
    c = subprocess.run(cmd, capture_output=True, text=True)
    if c.returncode != 0:
        raise RuntimeError(f"act4c failed on {name}:\n{c.stderr}\n{c.stdout}")

    a = subprocess.run(
        [sys.executable, str(ROOT / "tools" / "mr4asm.py"), "-I", str(ROOT / "lib"), str(asm), "-o", str(bin_path)],
        capture_output=True,
        text=True,
    )
    if a.returncode != 0:
        raise RuntimeError(f"mr4asm failed on {name}:\n{a.stderr}\n{a.stdout}")
    return bin_path


def run_python_sim(bin_path: Path, enable_fp4: bool, done_addr: int, max_steps: int = 2_000_000) -> tuple[list[int], int]:
    sim = mr4sim.MicroRISC4Sim()
    sim.enable_fp4 = enable_fp4
    sim.load_binary(str(bin_path))
    sim.pc = 0x0100
    for _ in range(max_steps):
        sim.step()
        if sim.mem[done_addr] == 0xCAFE:
            break
    if sim.mem[done_addr] != 0xCAFE:
        raise RuntimeError(f"Python sim timed out (pc=0x{sim.pc:04X}, cycles={sim.cycles})")
    return sim.mem, sim.cycles


def run_c99_sim(
    bin_path: Path,
    enable_fp4: bool,
    done_addr: int,
    max_steps: int = 2_000_000,
    exact_steps: int | None = None,
) -> tuple[list[int], int]:
    sim = mr4sim.MicroRISC4Sim()
    sim.enable_fp4 = enable_fp4
    sim.load_binary(str(bin_path))
    sim.pc = 0x0100
    if exact_steps is not None:
        steps = mr4sim_accel.fast_step_n([sim], exact_steps)
        if steps is None:
            raise RuntimeError("mr4sim_accel C99 backend did not run (returned None)!")
    else:
        chunk = 50_000
        ran = 0
        while ran < max_steps:
            steps = mr4sim_accel.fast_step_n([sim], chunk)
            if steps is None:
                raise RuntimeError("mr4sim_accel C99 backend did not run (returned None)!")
            ran += steps
            if sim.mem[done_addr] == 0xCAFE:
                break
    if sim.mem[done_addr] != 0xCAFE:
        raise RuntimeError(f"C99 sim did not finish (pc=0x{sim.pc:04X}, cycles={sim.cycles})")
    return sim.mem, sim.cycles


# ==============================================================================
# Build Parameterized Exhaustive ACT4 Kernel (HW `fp4.a4` vs SW `fp4_soft.a4`)
# ==============================================================================
F16_PROBE = [
    0x0000, 0x8000, 0x0001, 0x03FF,
    0x33FF, 0x3400, 0x3401, 0x3800,
    0x39FF, 0x3A00, 0x3A01, 0x3C00,
    0x3CFF, 0x3D00, 0x3D01, 0x3E00,
    0x3EFF, 0x3F00, 0x3F01, 0x4000,
    0x40FF, 0x4100, 0x4101, 0x4200,
    0x42FF, 0x4300, 0x4301, 0x4400,
    0x44FF, 0x4500, 0x4501, 0x4600,
    0x7BFF, 0x7C00, 0x7E00, 0x7C01,
    0xB3FF, 0xB400, 0xB401, 0xB9FF,
    0xBA00, 0xBCFF, 0xBD00, 0xBEFF,
    0xBF00, 0xC0FF, 0xC100, 0xC2FF,
    0xC300, 0xC4FF, 0xC500, 0xFC00,
]

DOT_CASES = [
    (0x0000, 0x0000),  # +0.0
    (0x7777, 0x7777),  # +144.0
    (0x7777, 0xFFFF),  # -144.0
    (0x1000, 0x1000),  # +0.25
    (0x1000, 0x9000),  # -0.25
    (0x7777, 0xF7F7),  # exact cancellation -> +0.0
    (0xD432, 0x3A41),  # -3.0
    (0xE531, 0x72C4),  # mixed signs
    (0x1234, 0x5678),  # mixed signs
    (0x9ABC, 0xDEF0),  # mixed negative
    (0x7654, 0x3210),  # positive descending
    (0x0F0F, 0x0F0F),  # +72.0
    (0x5555, 0x5555),  # +36.0
    (0x3333, 0xB3B3),  # exact cancellation
    (0x1111, 0x1111),  # +1.0
    (0x6421, 0xF9A3),  # asymmetric
]

# (acc_seed, word_a, word_b)
DOT_ACC_CASES = [
    (0x3C00, 0x5432, 0x2222),  # 1.0 + 7.5 = 8.5
    (0x4900, 0xD432, 0x3A41),  # 10.0 + (-3.0) = 7.0
    (0x6400, 0x0001, 0x0002),  # RNE tie-even: 1024.0 + 0.5 -> 1024.0 (0x6400)
    (0x6401, 0x0001, 0x0002),  # RNE tie-even: 1025.0 + 0.5 -> 1026.0 (0x6402)
    (0xB800, 0x0001, 0x0002),  # exact cancellation: -0.5 + 0.5 -> +0.0
    (0x0001, 0x0000, 0x0000),  # subnormal + 0.0 -> 0x0001
    (0x8000, 0x0000, 0x0000),  # (-0.0) + (+0.0) -> +0.0
    (0x7BFF, 0x7777, 0x7777),  # overflow: 65504 + 144.0 -> +Inf (0x7C00)
    (0xFBFF, 0x7777, 0xFFFF),  # overflow: -65504 + (-144.0) -> -Inf (0xFC00)
    (0x7C00, 0x7777, 0xFFFF),  # +Inf + (-144.0) -> +Inf
    (0x7C01, 0x7777, 0x7777),  # sNaN + 144.0 -> qNaN (0x7E00)
    (0xC200, 0x1000, 0x1000),  # -3.0 + 0.25 = -2.75
]


def make_kernel(use_soft: bool) -> tuple[str, int, list[int]]:
    """Generates an ACT4 exhaustive verification program and its exact oracle output."""
    imp = 'import "fp4_soft.a4";' if use_soft else 'import "fp4.a4";'
    p = "fp4x4_soft_" if use_soft else "fp4x4_"
    ps = "fp4_soft_" if use_soft else "fp4_"

    expected: list[int] = []
    # 1. Exhaustive 16x16 = 256 pairs for ADD/SUB/MUL/MIN/MAX (64 words each = 320 words)
    for a in range(16):
        for b_base in range(0, 16, 4):
            expected.append(pack4(*(ref_addsub(a, b_base + k, False) for k in range(4))))
            expected.append(pack4(*(ref_addsub(a, b_base + k, True) for k in range(4))))
            expected.append(pack4(*(ref_mul(a, b_base + k) for k in range(4))))
            expected.append(pack4(*(ref_minmax(a, b_base + k, False) for k in range(4))))
            expected.append(pack4(*(ref_minmax(a, b_base + k, True) for k in range(4))))

    # 2. ABS, NEG, EXTRACT, FP4_TO_F16 across all 16 codes (4 words -> 4*(2 + 8) = 40 words)
    for base in range(0, 16, 4):
        expected.append(pack4(*((base + k) & 7 for k in range(4))))
        expected.append(pack4(*((base + k) ^ 8 for k in range(4))))
        for lane in range(4):
            code = base + lane
            expected.append(code)
            expected.append(((code & 8) << 12) | E2M1_F16_POS[code & 7])

    # 3. F16_TO_FP4 boundary sweep (52 words)
    for h in F16_PROBE:
        d = f16_to_float(h)
        expected.append(0 if math.isnan(d) else ref_float_to_fp4(d, neg_zero=bool(h & 0x8000)))

    # 4. PACK_F16 (1 word: pack(+4.0, -0.5, +1.5, -6.0) = 0xF396)
    expected.append(pack4(0x6, 0x9, 0x3, 0xF))

    # 5. DOT (16 words)
    for wa, wb in DOT_CASES:
        exact = sum(
            decode_e2m1((wa >> (k * 4)) & 0xF) * decode_e2m1((wb >> (k * 4)) & 0xF)
            for k in range(4)
        )
        expected.append(0x0000 if exact == 0.0 else float_to_f16(exact))

    # 6. DOT_ACC (12 words)
    for seed, wa, wb in DOT_ACC_CASES:
        exact = sum(
            decode_e2m1((wa >> (k * 4)) & 0xF) * decode_e2m1((wb >> (k * 4)) & 0xF)
            for k in range(4)
        )
        dot_f = 0.0 if exact == 0.0 else exact
        seed_f = f16_to_float(seed)
        if math.isnan(seed_f):
            expected.append(0x7E00)
        else:
            s = seed_f + dot_f
            if s == 0.0:
                expected.append(0x0000)
            else:
                expected.append(float_to_f16(s))

    # Build compact ACT4 source writing outputs starting at 0x8000, sentinel at 0x7FFF
    f16_probe_lines = "\n".join(
        f"    *out = {ps}from_f16(0x{h:04X}); out++;" for h in F16_PROBE
    )
    dot_lines = "\n".join(
        f"    *out = {p}dot(0x{wa:04X}, 0x{wb:04X}); out++;" for wa, wb in DOT_CASES
    )
    dot_acc_lines = "\n".join(
        f"    *out = {p}dot_acc(0x{wa:04X}, 0x{wb:04X}, 0x{seed:04X}); out++;"
        for seed, wa, wb in DOT_ACC_CASES
    )

    src = f"""
{imp}

u16 done_flag @ 0x7FFF;

void main(void) {{
    u16 *out = 0x8000;
    u16 a = 0;
    u16 b_base = 0;
    u16 wa = 0;
    u16 wb = 0;
    u16 base = 0;
    u16 w = 0;
    u16 lane = 0;

    // 1. Exhaustive 16x16 = 256 pairs for ADD/SUB/MUL/MIN/MAX
    while (a < 16) {{
        wa = a | (a << 4) | (a << 8) | (a << 12);
        b_base = 0;
        while (b_base < 16) {{
            wb = b_base | ((b_base + 1) << 4) | ((b_base + 2) << 8) | ((b_base + 3) << 12);
            *out = {p}add(wa, wb); out++;
            *out = {p}sub(wa, wb); out++;
            *out = {p}mul(wa, wb); out++;
            *out = {p}min(wa, wb); out++;
            *out = {p}max(wa, wb); out++;
            b_base = b_base + 4;
        }}
        a++;
    }}

    // 2. Exhaustive ABS, NEG, EXTRACT, FP4_TO_F16 across all 16 codes & 4 lanes
    while (base < 16) {{
        w = base | ((base + 1) << 4) | ((base + 2) << 8) | ((base + 3) << 12);
        *out = {p}abs(w); out++;
        *out = {p}neg(w); out++;
        lane = 0;
        while (lane < 4) {{
            *out = {p}extract(w, lane); out++;
            *out = {ps}to_f16(w, lane); out++;
            lane++;
        }}
        base = base + 4;
    }}

    // 3. Exact RNE F16_TO_FP4 boundary sweep
{f16_probe_lines}

    // 4. PACK_F16 (+4.0, -0.5, +1.5, -6.0)
    *out = {p}pack(0x4400, 0xB800, 0x3E00, 0xC600); out++;

    // 5. Exact 4-lane fused DOT
{dot_lines}

    // 6. IEEE-754 RNE DOT_ACC
{dot_acc_lines}

    done_flag = 0xCAFE;
    while (true) {{
    }}
}}
"""
    return src, 0x7FFF, expected


def test_mmio_gating(tmpdir: Path) -> None:
    src = """
import "fp4.a4";
u16 out_present @ 0x7F00;
u16 out_ram     @ 0x7F01;
u16 done_flag   @ 0x7FFF;

void main(void) {
    u16 *p = 0x0038;
    out_present = fp4_present();
    *p = 0xBEEF;
    out_ram = *p;
    done_flag = 0xCAFE;
    while (true) {}
}
"""
    bin_path = compile_act4(src, tmpdir, "fp4_gate")

    for name, runner in [("Python", run_python_sim), ("C99", run_c99_sim)]:
        mem_on, _ = runner(bin_path, True, 0x7FFF)
        assert mem_on[0x7F00] == 1, f"{name} enable_fp4=True: expected fp4_present()==1"
        assert mem_on[0x7F01] == 0xBEEF, f"{name} enable_fp4=True: FP4_A R/W failed"

        mem_off, _ = runner(bin_path, False, 0x7FFF)
        assert mem_off[0x7F00] == 0, f"{name} enable_fp4=False: expected fp4_present()==0"
        assert mem_off[0x7F01] == 0xBEEF, f"{name} enable_fp4=False: 0x0038 RAM fallback failed"
    print("[PASS] Test 2: CPU_CAPS.b11 (0x0800) & MMIO gating (Python + C99)")


def test_multicore_cli_flag(tmpdir: Path) -> None:
    src = """
import "fp4.a4";
u16 out_cap @ 0x7F00;
u16 out_dot @ 0x7F01;
u16 done_flag @ 0x7FFF;
void main(void) {
    out_cap = fp4_present();
    out_dot = fp4x4_dot(0x7777, 0x7777);
    done_flag = 0xCAFE;
    while (true) {}
}
"""
    bin_path = compile_act4(src, tmpdir, "fp4_cli")
    res = subprocess.run(
        [sys.executable, str(ROOT / "tools" / "mr4sim.py"), "--enable-fp4", "--max-steps", "5000", str(bin_path)],
        capture_output=True,
        text=True,
    )
    if res.returncode != 0:
        raise RuntimeError(f"mr4sim.py --enable-fp4 failed:\n{res.stderr}\n{res.stdout}")
    print("[PASS] Test 3: mr4sim.py --enable-fp4 CLI flag")


def test_first_class_act4_language(tmpdir: Path) -> None:
    """Tests native fp4/fp4x4 types, literals, operators, intrinsics, --hw-fp4 vs fp4_soft.a4."""
    base_body = """
const fp4  C_HALF = fp4(0.5);
const fp4  C_NEG3 = -3.0;
const fp4x4 C_VA  = fp4x4(1.0, 1.5, 2.0, -3.0);
const fp4x4 C_VB  = fp4x4(0.5, 2.0, -1.0, 1.5);

fp4x4 g_weights[2] = {
    fp4x4(1.0, -0.5, 2.0, -3.0),
    fp4x4(0.5)
};

u16 out[20] @ 0x7E00;
u16 done_flag @ 0x7FFF;

fp4x4 add_vecs(fp4x4 x, fp4x4 y) {
    return x + y;
}

void main(void) {
    fp4x4 a = C_VA;
    fp4x4 b = C_VB;
    fp4x4 c = add_vecs(a, b);
    fp4x4 d = a - b;
    fp4x4 m = a * b;
    fp4x4 t = a;
    fp4 s1 = fp4(1.5);
    fp4 s2 = C_NEG3;
    fp4 s3 = s1 + C_HALF;
    fp4 s4 = -s1;
    f16 h0 = 4.0;
    f16 h1 = -0.5;
    f16 h2 = 1.5;
    f16 h3 = -6.0;
    fp4x4 pk_f16 = fp4x4(h0, h1, h2, h3);
    fp4x4 pk_nib = fp4x4(s1, s2, s3, s4);
    fp4x4 spl = fp4x4_splat(s1);
    f16 dot_v = fp4x4_dot(a, b);
    f16 acc_v = fp4x4_dot_acc(a, b, 10.0);
    f16 acc2  = fp4x4_dot_acc(a, b, acc_v);
    f16 lane3 = fp4_to_f16(a, 3);
    f16 scal_h = fp4_to_f16(s1);
    fp4 q_rt = fp4(-3.5);
    fp4 q_f16 = f16_to_fp4(h3);

    t += b;
    out[0]  = sizeof(fp4) + (sizeof(fp4x4) << 8);  // 0x0101
    out[1]  = fp4x4_bits(c);                       // 0xB263
    out[2]  = fp4x4_bits(t);                       // 0xB263 (+= matches +)
    out[3]  = fp4x4_bits(d);                       // 0xE591
    out[4]  = fp4x4_bits(m);                       // 0xEC51
    out[5]  = fp4x4_bits(-a);                      // 0x5CBA
    out[6]  = fp4x4_bits(fp4x4_abs(a));            // 0x5432
    out[7]  = fp4x4_bits(fp4x4_min(a, b));         // 0xDA31
    out[8]  = fp4x4_bits(fp4x4_max(a, b));         // 0x3442
    out[9]  = fp4_bits(s3);                        // 0x0004 (+2.0, upper 12b=0)
    out[10] = fp4_bits(s4);                        // 0x000B (-1.5, upper 12b=0)
    out[11] = fp4x4_bits(pk_f16);                  // 0xF396
    out[12] = fp4x4_bits(pk_nib);                  // 0xB4D3
    out[13] = fp4x4_bits(spl);                     // 0x3333
    out[14] = f16_bits(dot_v);                     // 0xC200 (-3.0)
    out[15] = f16_bits(acc2);                      // 0x4400 (+4.0)
    out[16] = f16_bits(lane3);                     // 0xC200 (-3.0)
    out[17] = f16_bits(scal_h);                    // 0x3E00 (+1.5)
    out[18] = (fp4_bits(q_rt) << 8) | fp4_bits(q_f16); // 0x0E0F
    out[19] = fp4x4_bits(g_weights[0]) ^ fp4x4_bits(g_weights[1]); // 0xD492 ^ 0x1111 = 0xC583
    done_flag = 0xCAFE;
    while (true) {}
}
"""
    expected = [
        0x0101, 0xB263, 0xB263, 0xE591, 0xEC51,
        0x5CBA, 0x5432, 0xDA31, 0x3442, 0x0004,
        0x000B, 0xF396, 0xB4D3, 0x3333, 0xC200,
        0x4400, 0xC200, 0x3E00, 0x0E0F, 0xC583,
    ]

    bin_hw_o1 = compile_act4(base_body, tmpdir, "fp4_lang_hw_o1", extra_flags=["--hw-fp4"])
    bin_hw_o0 = compile_act4(base_body, tmpdir, "fp4_lang_hw_o0", extra_flags=["--hw-fp4", "-O0"])
    bin_sw = compile_act4('import "fp4_soft.a4";\n' + base_body, tmpdir, "fp4_lang_sw")

    mem_py, cyc_py = run_python_sim(bin_hw_o1, True, 0x7FFF)
    mem_c1, cyc_c1 = run_c99_sim(bin_hw_o1, True, 0x7FFF, exact_steps=cyc_py)
    mem_c0, cyc_c0 = run_python_sim(bin_hw_o0, True, 0x7FFF)
    mem_sw, cyc_sw = run_python_sim(bin_sw, False, 0x7FFF)

    for label, mem in [
        ("HW -O1 (Python)", mem_py),
        ("HW -O1 (C99)", mem_c1),
        ("HW -O0 (C99)", mem_c0),
        ("SW fp4_soft.a4", mem_sw),
    ]:
        got = mem[0x7E00 : 0x7E00 + len(expected)]
        for i, (g, e) in enumerate(zip(got, expected)):
            assert g == e, f"{label} mismatch at out[{i}]: got 0x{g:04X}, expected 0x{e:04X}"

    print(
        f"[PASS] Test 4: First-class ACT4 fp4/fp4x4 language ({len(expected)}/{len(expected)} bit-exact, "
        f"HW -O1 {cyc_c1} cyc vs -O0 {cyc_c0} cyc vs SW {cyc_sw} cyc)"
    )

    # Test 5: Startup CPU_CAPS.b11 guard + missing-backend compile error
    # 5a. Running --hw-fp4 binary on CPU with enable_fp4=False must print error & halt before done_flag
    sim = mr4sim.MicroRISC4Sim()
    sim.enable_fp4 = False
    sim.load_binary(str(bin_hw_o1))
    sim.pc = 0x0100
    import io
    buf = io.StringIO()
    old_stdout = sys.stdout
    sys.stdout = buf
    try:
        for _ in range(5000):
            sim.step()
    finally:
        sys.stdout = old_stdout
    out_text = buf.getvalue()
    assert "CPU lacks HW FP4x4 Accelerator" in out_text, f"Missing guard message: {out_text!r}"
    assert sim.mem[0x7FFF] != 0xCAFE, "Guard failed to halt execution on CPU without CAP_FP4!"

    # 5b. Compiling fp4x4 arithmetic without --hw-fp4 and without importing fp4_soft.a4 must error cleanly
    bad_src = tmpdir / "fp4_missing_backend.a4"
    bad_asm = tmpdir / "fp4_missing_backend.asm"
    bad_src.write_text(
        "void main(void) { fp4x4 a = fp4x4(1.0, 2.0, 3.0, 4.0); fp4x4 b = a + a; }\n",
        encoding="utf-8",
    )
    bad = subprocess.run(
        [sys.executable, str(ROOT / "tools" / "act4c.py"), str(bad_src), "-o", str(bad_asm)],
        capture_output=True,
        text=True,
    )
    assert bad.returncode != 0 and "fp4_soft.a4" in (bad.stderr + bad.stdout), (
        f"Expected clear missing-backend error, got rc={bad.returncode}: {bad.stderr}"
    )
    print("[PASS] Test 5: --hw-fp4 CPU_CAPS.b11 startup guard & missing-backend diagnostic")


def run_multicore_mlp(
    bin_path: Path,
    num_cores: int,
    enable_fp4: bool,
    enable_fpu: bool = False,
    mesh_w: int = 0,
    mesh_h: int = 0,
    max_steps: int = 2_000_000,
) -> tuple[list[int], int, str]:
    import io

    sim0 = mr4sim.MicroRISC4Sim(core_id=0)
    sim0.enable_fp4 = enable_fp4
    sim0.enable_fpu = enable_fpu
    sim0.load_binary(str(bin_path))
    sim0.pc = 0x0100

    workers: list[mr4sim.MicroRISC4Sim] = []
    if num_cores > 1:
        for cid in range(1, num_cores):
            ws = mr4sim.MicroRISC4Sim(core_id=cid)
            ws.enable_fp4 = enable_fp4
            ws.enable_fpu = enable_fpu
            ws.load_binary(str(bin_path))
            ws.pc = 0x0100
            workers.append(ws)
        mr4sim.connect_os_workers(sim0, workers, mesh_w=mesh_w, mesh_h=mesh_h)

    sims = [sim0] + workers
    buf = io.StringIO()
    old_stdout = sys.stdout
    sys.stdout = buf
    try:
        for _ in range(max_steps):
            for s in sims:
                s.step()
            if sim0.mem[0x7FFF] == 0xCAFE:
                break
    finally:
        sys.stdout = old_stdout
    if sim0.mem[0x7FFF] != 0xCAFE:
        raise RuntimeError(f"MLP sim (N={num_cores}) timed out at cycles={sim0.cycles}")
    return sim0.mem, sim0.cycles, buf.getvalue().strip()


def test_multicore_mlp_demo(tmpdir: Path) -> None:
    """Runs mr4src/act4/apps/mlp_fp4.a4 across 1, 4, and 16 cores (4x4 Mesh) + SW + f16 comparison."""
    mlp_src_path = ROOT / "mr4src" / "act4" / "apps" / "mlp_fp4.a4"
    mlp_src = mlp_src_path.read_text(encoding="utf-8")

    # 1. Compile HW (`--hw-fp4`) and SW (`import "fp4_soft.a4";`) binaries
    bin_hw = compile_act4(mlp_src, tmpdir, "mlp_fp4_hw", extra_flags=["--hw-fp4"])
    bin_sw = compile_act4('import "fp4_soft.a4";\n' + mlp_src, tmpdir, "mlp_fp4_sw")

    # 2. Run on 1 core, 4 cores (Ring), 16 cores (4x4 2D Mesh), and 1-core pure SW
    mem_1, cyc_1, txt_1 = run_multicore_mlp(bin_hw, num_cores=1, enable_fp4=True)
    mem_4, cyc_4, txt_4 = run_multicore_mlp(bin_hw, num_cores=4, enable_fp4=True)
    mem_16, cyc_16, txt_16 = run_multicore_mlp(
        bin_hw, num_cores=16, enable_fp4=True, mesh_w=4, mesh_h=4
    )
    mem_sw, cyc_sw, txt_sw = run_multicore_mlp(bin_sw, num_cores=1, enable_fp4=False, max_steps=5_000_000)

    def extract_mlp(mem: list[int]) -> tuple[list[int], list[int]]:
        return [mem[0x7E01 + i] for i in range(4)], [mem[0x7E05 + i] for i in range(4)]

    cls_1, log_1 = extract_mlp(mem_1)
    cls_4, log_4 = extract_mlp(mem_4)
    cls_16, log_16 = extract_mlp(mem_16)
    cls_sw, log_sw = extract_mlp(mem_sw)

    # All 4 quadrant signatures must classify cleanly as [0, 1, 2, 3]!
    assert cls_1 == [0, 1, 2, 3], f"Expected CLASSES=[0,1,2,3], got {cls_1} ({txt_1})"
    assert (cls_4, log_4) == (cls_1, log_1), f"4-core mismatch: {(cls_4, log_4)} vs {(cls_1, log_1)}"
    assert (cls_16, log_16) == (cls_1, log_1), f"16-core mismatch: {(cls_16, log_16)} vs {(cls_1, log_1)}"
    assert (cls_sw, log_sw) == (cls_1, log_1), f"SW mismatch: {(cls_sw, log_sw)} vs {(cls_1, log_1)}"
    assert mem_1[0x7E00] == 1 and mem_4[0x7E00] == 4 and mem_16[0x7E00] == 16
    assert "MLP_FP4 N=16 CLASSES=0,1,2,3 LOGITS2=" in txt_16, f"Unexpected UART output: {txt_16!r}"

    # 3. Apples-to-apples 1-core f16 (`--hw-fpu`) baseline on the exact same 4-sample 16->16->4 MLP (1,280 MACs)
    f16_bench_src = """
f16 x_f16[64];
f16 w1_f16[256];
f16 b1_f16[16];
f16 h_f16[16];
f16 w2_f16[64];
f16 b2_f16[4];
f16 y_f16[4];
u16 out_done @ 0x7FFF;

void main(void) {
    u16 s = 0;
    u16 n = 0;
    u16 j = 0;
    u16 base = 0;
    u16 xbase = 0;
    f16 acc = 0.0;

    while (s < 4) {
        xbase = s << 4;
        n = 0;
        while (n < 16) {
            acc = b1_f16[n];
            base = n << 4;
            j = 0;
            while (j < 16) {
                acc += w1_f16[base + j] * x_f16[xbase + j];
                j++;
            }
            if ((f16_bits(acc) & 0x8000) != 0) {
                h_f16[n] = 0.0;
            } else {
                h_f16[n] = acc;
            }
            n++;
        }
        n = 0;
        while (n < 4) {
            acc = b2_f16[n];
            base = n << 4;
            j = 0;
            while (j < 16) {
                acc += w2_f16[base + j] * h_f16[j];
                j++;
            }
            y_f16[n] = acc;
            n++;
        }
        s++;
    }
    out_done = 0xCAFE;
    while (true) {}
}
"""
    bin_f16 = compile_act4(f16_bench_src, tmpdir, "mlp_f16_bench", extra_flags=["--hw-fpu"])
    _, cyc_f16, _ = run_multicore_mlp(bin_f16, num_cores=1, enable_fp4=False, enable_fpu=True)

    sp_vs_f16 = cyc_f16 / cyc_1
    sp_vs_sw = cyc_sw / cyc_1
    sp_16c = cyc_1 / cyc_16
    logits_f = [round(f16_to_float(h), 2) for h in log_1]
    print(
        f"[PASS] Test 6: Multi-core 4-sample 16->16->4 MLP (`mlp_fp4.a4`, 1,280 MACs, weights 80w vs 320w = 4.0x denser!)\n"
        f"       CLASSES={cls_1} LOGITS2={logits_f} ({txt_16})\n"
        f"       1-core fp4x4={cyc_1:,} cyc vs 1-core f16={cyc_f16:,} cyc ({sp_vs_f16:.2f}x faster!) "
        f"vs SW={cyc_sw:,} cyc ({sp_vs_sw:.1f}x faster!)\n"
        f"       Multi-core scaling: 1c={cyc_1:,} -> 4c={cyc_4:,} -> 16c(4x4 Mesh)={cyc_16:,} cyc "
        f"({sp_16c:.2f}x parallel speedup, {cyc_f16 / cyc_16:.1f}x vs 1c f16!)"
    )


def main() -> int:
    parser = argparse.ArgumentParser(description="MicroRISC4 FP4x4 Co-Sim Verification Suite")
    parser.add_argument("--skip-rohd", action="store_true", help="Skip Dart/ROHD hardware simulation test")
    args = parser.parse_args()

    with tempfile.TemporaryDirectory(prefix="mr4_fp4_test_") as td:
        tmpdir = Path(td)

        # Build HW (`lib/fp4.a4`) and SW (`lib/fp4_soft.a4`) exhaustive kernels
        hw_src, done_addr, expected = make_kernel(use_soft=False)
        sw_src, _, expected_sw = make_kernel(use_soft=True)
        assert expected == expected_sw

        hw_bin = compile_act4(hw_src, tmpdir, "fp4_hw_kernel")
        sw_bin = compile_act4(sw_src, tmpdir, "fp4_sw_kernel")

        mem_py, cyc_py = run_python_sim(hw_bin, True, done_addr)
        mem_c, cyc_c = run_c99_sim(hw_bin, True, done_addr, exact_steps=cyc_py)
        mem_sw, cyc_sw = run_c99_sim(sw_bin, False, done_addr, max_steps=10_000_000)

        n = len(expected)
        out_py = mem_py[0x8000 : 0x8000 + n]
        out_c = mem_c[0x8000 : 0x8000 + n]
        out_sw = mem_sw[0x8000 : 0x8000 + n]

        for idx, exp in enumerate(expected):
            if out_py[idx] != exp:
                raise AssertionError(f"Python sim mismatch at word {idx}: got 0x{out_py[idx]:04X}, expected 0x{exp:04X}")
            if out_c[idx] != exp:
                raise AssertionError(f"C99 sim mismatch at word {idx}: got 0x{out_c[idx]:04X}, expected 0x{exp:04X}")
            if out_sw[idx] != exp:
                raise AssertionError(f"lib/fp4_soft.a4 mismatch at word {idx}: got 0x{out_sw[idx]:04X}, expected 0x{exp:04X}")

        assert cyc_py == cyc_c, f"Python ({cyc_py}) vs C99 ({cyc_c}) cycle count mismatch!"
        speedup = cyc_sw / cyc_c
        print(
            f"[PASS] Test 1: Exhaustive {n}-word bit-exact parity "
            f"(Oracle == Python sim == C99 sim == lib/fp4_soft.a4)! "
            f"HW={cyc_c:,} cyc vs SW={cyc_sw:,} cyc ({speedup:.1f}x HW speedup)"
        )

        test_mmio_gating(tmpdir)
        test_multicore_cli_flag(tmpdir)
        test_first_class_act4_language(tmpdir)
        test_multicore_mlp_demo(tmpdir)

    if not args.skip_rohd:
        print("==> Running ROHD RTL verification (fp4x4_accelerator_test.dart)...")
        r = subprocess.run(
            ["dart", "test", "test/fp4x4_accelerator_test.dart"],
            cwd=str(ROOT / "hdl" / "mr4"),
        )
        if r.returncode != 0:
            raise RuntimeError("ROHD fp4x4_accelerator_test.dart failed!")
        print("[PASS] Test 7: ROHD Fp4x4Accelerator + CpuCore(4-stage & 8-stage) RTL verified!")

    print("ALL FP4x4 CO-SIM TESTS PASSED!")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
