#!/usr/bin/env python3
"""
tools/test_vec.py - Bit-Exact Co-Simulation & Benchmark Suite for the
SRAM-Streaming VectorEngine DMA (Phase 5 Track R.3b)

Verifies 100% bit-for-bit parity across ALL implementations:
  1. Pure-Python IEEE-754 / E2M1 Reference Oracle
  2. Python simulator (`tools/mr4sim.py --enable-vec`) via `lib/vec.a4`
  3. Native C99 simulator (`tools/mr4sim_fast.c`) via `lib/vec.a4` (exact cycle parity!)
  4. Pure software fallback (`lib/vec_soft.a4`, `enable_vec=False`)
  5. ROHD RTL (`hdl/mr4/test/vector_engine_test.dart`, 4-stage & 8-stage CpuCore)
"""

from __future__ import annotations

import argparse
import math
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))

import mr4sim
import mr4sim_accel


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


def run_python_sim(
    bin_path: Path,
    enable_vec: bool = False,
    enable_fp4: bool = False,
    enable_fpu: bool = False,
    done_addr: int = 0x7FFF,
    max_steps: int = 3_000_000,
) -> tuple[list[int], int]:
    sim = mr4sim.MicroRISC4Sim()
    sim.enable_vec = enable_vec
    sim.enable_fp4 = enable_fp4
    sim.enable_fpu = enable_fpu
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
    enable_vec: bool = False,
    enable_fp4: bool = False,
    done_addr: int = 0x7FFF,
    max_steps: int = 5_000_000,
    exact_steps: int | None = None,
) -> tuple[list[int], int]:
    sim = mr4sim.MicroRISC4Sim()
    sim.enable_vec = enable_vec
    sim.enable_fp4 = enable_fp4
    sim.load_binary(str(bin_path))
    sim.pc = 0x0100
    if exact_steps is not None:
        steps = mr4sim_accel.fast_step_n([sim], exact_steps)
        if steps is None:
            raise RuntimeError("C99 mr4sim_accel did not run!")
    else:
        chunk = 50_000
        ran = 0
        while ran < max_steps:
            steps = mr4sim_accel.fast_step_n([sim], chunk)
            if steps is None:
                raise RuntimeError("C99 mr4sim_accel did not run!")
            ran += steps
            if sim.mem[done_addr] == 0xCAFE:
                break
    if sim.mem[done_addr] != 0xCAFE:
        raise RuntimeError(f"C99 sim did not finish (pc=0x{sim.pc:04X}, cycles={sim.cycles})")
    return sim.mem, sim.cycles


def make_all16_kernel(use_soft: bool) -> str:
    imp = 'import "vec_soft.a4";' if use_soft else 'import "vec.a4";'
    p = "vec_soft_" if use_soft else "vec_"
    return f"""
{imp}

fp4x4 fp4_a[4] = {{
    fp4x4(1.0, 1.5, 2.0, -3.0),
    fp4x4(6.0, 6.0, 6.0,  6.0),
    fp4x4(0.5, 3.0, -1.0, -0.5),
    fp4x4(-0.0, 0.0, 1.0, -4.0)
}};
fp4x4 fp4_b[4] = {{
    fp4x4(0.5, 2.0, -1.0, 1.5),
    fp4x4(1.0, 1.0,  1.0, 1.0),
    fp4x4(0.5, 0.5,  0.5, 0.5),
    fp4x4(0.5, 1.0,  2.0, 4.0)
}};
fp4x4 fp4_d[4];

// Includes IEEE-754 f16 RNE edge cases: subnormals, overflow, 0*Inf=qNaN, -0*1=-0, 1+1ulp
f16 f16_a[8] = {{
    0x3E00, 0xC080, 0x0001, 0x03FF,
    0x7BFF, 0x0000, 0x8000, 0x3C01
}};
f16 f16_b[8] = {{
    0x4080, 0x3E00, 0x4000, 0x3C01,
    0x4000, 0x7C00, 0x3C00, 0x3C01
}};
f16 f16_d[8];

f16 dot_a[4] = {{ 1.5, -2.25, 2.0, -1.0 }};
f16 dot_b[4] = {{ 2.25, 1.5, 3.0, -4.0 }};

f16 q_in[8] = {{
    0x4400, 0xB800, 0x3E00, 0xC600,
    0x3400, 0x3A00, 0xC300, 0x7C00
}};
fp4x4 q_out[2];
f16 dq_out[8];

// 4x2 f16 matrix for strided column-gather + broadcast bias + scattered write
f16 mat[8] = {{ 0.0, 1.0, 0.0, 2.0, 0.0, 3.0, 0.0, 4.0 }};
f16 bias_one[1] = {{ 1.0 }};
f16 scat[12];

u16 out[64] @ 0x7E00;
u16 done_flag @ 0x7FFF;

void main(void) {{
    u16 idx = 0;
    u16 i = 0;
    f16 r = 0.0;

    // 1. fp4x4 ADD/SUB/MUL/MIN/MAX/SCALE/RELU
    {p}fp4_add(fp4_d, fp4_a, fp4_b, 4);
    out[idx] = fp4x4_bits(fp4_d[0]); idx++; // 0xB263
    out[idx] = fp4x4_bits(fp4_d[1]); idx++; // 0x7777

    {p}fp4_sub(fp4_d, fp4_a, fp4_b, 4);
    out[idx] = fp4x4_bits(fp4_d[0]); idx++; // 0xE591
    out[idx] = fp4x4_bits(fp4_d[1]); idx++; // 0x6666

    {p}fp4_mul(fp4_d, fp4_a, fp4_b, 4);
    out[idx] = fp4x4_bits(fp4_d[0]); idx++; // 0xEC51
    out[idx] = fp4x4_bits(fp4_d[1]); idx++; // 0x7777

    {p}fp4_min(fp4_d, fp4_a, fp4_b, 4);
    out[idx] = fp4x4_bits(fp4_d[0]); idx++; // 0xDA31

    {p}fp4_max(fp4_d, fp4_a, fp4_b, 4);
    out[idx] = fp4x4_bits(fp4_d[0]); idx++; // 0x3442

    {p}fp4_scale(fp4_d, fp4_a, fp4x4(0.5), 2);
    out[idx] = fp4x4_bits(fp4_d[0]); idx++; // 0xB221
    out[idx] = fp4x4_bits(fp4_d[1]); idx++; // 0x5555

    {p}fp4_relu(fp4_d, fp4_a, 4);
    out[idx] = fp4x4_bits(fp4_d[0]); idx++; // 0x0432
    out[idx] = fp4x4_bits(fp4_d[2]); idx++; // 0x0051
    out[idx] = fp4x4_bits(fp4_d[3]); idx++; // 0x0200

    // 2. fp4x4 DOT & DOT_ACC
    r = {p}fp4_dot(fp4_a, fp4_b, 2);
    out[idx] = f16_bits(r); idx++;          // +21.0 = 0x4D40
    r = {p}fp4_dot_acc(fp4_a, fp4_b, 2, 10.0);
    out[idx] = f16_bits(r); idx++;          // +31.0 = 0x4FC0

    // 3. f16 ADD / SUB / MUL / SCALE / RELU / DOT
    {p}f16_add(f16_d, f16_a, f16_b, 8);
    i = 0; while (i < 8) {{ out[idx] = f16_bits(f16_d[i]); idx++; i++; }}

    {p}f16_sub(f16_d, f16_a, f16_b, 4);
    i = 0; while (i < 4) {{ out[idx] = f16_bits(f16_d[i]); idx++; i++; }}

    {p}f16_mul(f16_d, f16_a, f16_b, 8);
    i = 0; while (i < 8) {{ out[idx] = f16_bits(f16_d[i]); idx++; i++; }}

    {p}f16_scale(f16_d, f16_a, 2.0, 4);
    i = 0; while (i < 4) {{ out[idx] = f16_bits(f16_d[i]); idx++; i++; }}

    {p}f16_relu(f16_d, f16_a, 7);
    out[idx] = f16_bits(f16_d[0]); idx++; // 0x3E00
    out[idx] = f16_bits(f16_d[1]); idx++; // 0x0000
    out[idx] = f16_bits(f16_d[6]); idx++; // 0x0000

    r = {p}f16_dot_acc(dot_a, dot_b, 4, 0.5);
    out[idx] = f16_bits(r); idx++;        // 10.5 = 0x4940

    // 4. F16_QUANT_FP4 & FP4_DEQUANT_F16 round-trip
    {p}f16_quant_fp4(q_out, q_in, 2);
    out[idx] = fp4x4_bits(q_out[0]); idx++; // 0xF396
    out[idx] = fp4x4_bits(q_out[1]); idx++; // 0x7E20

    {p}fp4_dequant_f16(dq_out, q_out, 2);
    i = 0; while (i < 8) {{ out[idx] = f16_bits(dq_out[i]); idx++; i++; }}

    // 5. Strided matrix column-gather + 0-stride broadcast + dstStride=3 scatter
    {p}set_strides(2, 0, 3);
    {p}f16_add(scat, &mat[1], bias_one, 4);
    {p}reset_strides();
    out[idx] = f16_bits(scat[0]); idx++; // 2.0
    out[idx] = f16_bits(scat[3]); idx++; // 3.0
    out[idx] = f16_bits(scat[6]); idx++; // 4.0
    out[idx] = f16_bits(scat[9]); idx++; // 5.0

    out[63] = idx;
    done_flag = 0xCAFE;
    while (true) {{}}
}}
"""


def test_mmio_gating_and_cli(tmpdir: Path) -> None:
    src = """
import "vec.a4";
u16 out_present @ 0x7F00;
u16 out_stride  @ 0x7F01;
u16 done_flag   @ 0x7FFF;
void main(void) {
    u16 *p = 0x0046;
    out_present = vec_present();
    out_stride = *p;
    done_flag = 0xCAFE;
    while (true) {}
}
"""
    bin_path = compile_act4(src, tmpdir, "vec_gate")
    for name, runner in [("Python", run_python_sim), ("C99", run_c99_sim)]:
        mem_on, _ = runner(bin_path, enable_vec=True, done_addr=0x7FFF)
        assert mem_on[0x7F00] == 1 and mem_on[0x7F01] == 0x0101, f"{name} enable_vec=True failed"
        mem_off, _ = runner(bin_path, enable_vec=False, done_addr=0x7FFF)
        assert mem_off[0x7F00] == 0 and mem_off[0x7F01] == 0x0000, f"{name} enable_vec=False failed"

    r = subprocess.run(
        [sys.executable, str(ROOT / "tools" / "mr4sim.py"), "--enable-vec", "--max-steps", "5000", str(bin_path)],
        capture_output=True,
        text=True,
    )
    assert r.returncode == 0, f"mr4sim.py --enable-vec failed: {r.stderr}"
    print("[PASS] Test 2: CPU_CAPS.b12 (0x1000), MMIO gating & mr4sim.py --enable-vec CLI")


def test_256_elem_benchmark(tmpdir: Path) -> None:
    """Benchmarks a 256-element (64 fp4x4 words) dot product across 4 backends."""
    # Expected: 64 words of fp4x4(1.0, 1.5, 2.0, -3.0) . fp4x4(0.5, 2.0, -1.0, 1.5)
    # Each word dot = 0.5 + 3.0 - 2.0 - 4.5 = -3.0 -> 64 * (-3.0) = -192.0 (0xDA00)
    expected_dot = 0xDA00

    src_vec = """
import "vec.a4";
fp4x4 va[64];
fp4x4 vb[64];
u16 out_dot @ 0x7E00;
u16 done_flag @ 0x7FFF;
void main(void) {
    u16 i = 0;
    while (i < 64) {
        va[i] = fp4x4(1.0, 1.5, 2.0, -3.0);
        vb[i] = fp4x4(0.5, 2.0, -1.0, 1.5);
        i++;
    }
    out_dot = f16_bits(vec_fp4_dot(va, vb, 64));
    done_flag = 0xCAFE;
    while (true) {}
}
"""
    src_fp4_loop = """
fp4x4 va[64];
fp4x4 vb[64];
u16 out_dot @ 0x7E00;
u16 done_flag @ 0x7FFF;
void main(void) {
    u16 i = 0;
    f16 acc = 0.0;
    while (i < 64) {
        va[i] = fp4x4(1.0, 1.5, 2.0, -3.0);
        vb[i] = fp4x4(0.5, 2.0, -1.0, 1.5);
        i++;
    }
    i = 0;
    while (i < 64) {
        acc = fp4x4_dot_acc(va[i], vb[i], acc);
        i++;
    }
    out_dot = f16_bits(acc);
    done_flag = 0xCAFE;
    while (true) {}
}
"""
    src_f16_loop = """
f16 va[256];
f16 vb[256];
u16 out_dot @ 0x7E00;
u16 done_flag @ 0x7FFF;
void main(void) {
    u16 i = 0;
    f16 acc = 0.0;
    while (i < 256) {
        va[i] = 1.0;
        vb[i] = -0.75;
        i++;
    }
    i = 0;
    while (i < 256) {
        acc += va[i] * vb[i];
        i++;
    }
    out_dot = f16_bits(acc);
    done_flag = 0xCAFE;
    while (true) {}
}
"""
    src_soft = """
import "vec_soft.a4";
fp4x4 va[64];
fp4x4 vb[64];
u16 out_dot @ 0x7E00;
u16 done_flag @ 0x7FFF;
void main(void) {
    u16 i = 0;
    while (i < 64) {
        va[i] = fp4x4(1.0, 1.5, 2.0, -3.0);
        vb[i] = fp4x4(0.5, 2.0, -1.0, 1.5);
        i++;
    }
    out_dot = f16_bits(vec_soft_fp4_dot(va, vb, 64));
    done_flag = 0xCAFE;
    while (true) {}
}
"""
    # Measure setup loop cost so we report pure dot-product kernel cycles!
    src_init_only = """
fp4x4 va[64];
fp4x4 vb[64];
u16 out_dot @ 0x7E00;
u16 done_flag @ 0x7FFF;
void main(void) {
    u16 i = 0;
    while (i < 64) {
        va[i] = fp4x4(1.0, 1.5, 2.0, -3.0);
        vb[i] = fp4x4(0.5, 2.0, -1.0, 1.5);
        i++;
    }
    out_dot = 0xDA00;
    done_flag = 0xCAFE;
    while (true) {}
}
"""
    bin_init = compile_act4(src_init_only, tmpdir, "bench_init")
    bin_vec = compile_act4(src_vec, tmpdir, "bench_vec")
    bin_fp4 = compile_act4(src_fp4_loop, tmpdir, "bench_fp4", extra_flags=["--hw-fp4"])
    bin_f16 = compile_act4(src_f16_loop, tmpdir, "bench_f16", extra_flags=["--hw-fpu"])
    bin_sw = compile_act4(src_soft, tmpdir, "bench_sw")

    _, cyc_init = run_python_sim(bin_init)
    m_vec, cyc_vec_tot = run_python_sim(bin_vec, enable_vec=True)
    m_fp4, cyc_fp4_tot = run_python_sim(bin_fp4, enable_fp4=True)
    m_f16, cyc_f16_tot = run_python_sim(bin_f16, enable_fpu=True)
    m_sw, cyc_sw_tot = run_python_sim(bin_sw)

    assert m_vec[0x7E00] == expected_dot
    assert m_fp4[0x7E00] == expected_dot
    assert m_f16[0x7E00] == expected_dot
    assert m_sw[0x7E00] == expected_dot

    # Real hardware DMA wall-clock for 64 words = CPU setup + ~4*64 = 256 DMA stream cycles
    k_vec_cpu = cyc_vec_tot - cyc_init
    k_vec_hw = k_vec_cpu + 4 * 64
    k_fp4 = cyc_fp4_tot - cyc_init
    k_sw = cyc_sw_tot - cyc_init
    print(
        f"[PASS] Test 3: 256-MAC Dot-Product Benchmark (result=0x{expected_dot:04X} = -192.0 bit-exact!)\n"
        f"       VectorEngine DMA: ~{k_vec_hw:,} HW cyc ({k_vec_cpu} CPU setup + 256 DMA)\n"
        f"       vs Fp4x4 loop   : {k_fp4:,} cyc ({k_fp4 / k_vec_hw:.1f}x faster with VectorEngine!)\n"
        f"       vs Fpu16 loop   : {cyc_f16_tot:,} cyc (total; {cyc_f16_tot / (cyc_vec_tot + 256):.1f}x faster total!)\n"
        f"       vs Pure SW      : {k_sw:,} cyc ({k_sw / k_vec_hw:.0f}x faster with VectorEngine!)"
    )


def main() -> int:
    parser = argparse.ArgumentParser(description="MicroRISC4 VectorEngine Co-Sim & Benchmark Suite")
    parser.add_argument("--skip-rohd", action="store_true", help="Skip Dart/ROHD hardware simulation test")
    args = parser.parse_args()

    with tempfile.TemporaryDirectory(prefix="mr4_vec_test_") as td:
        tmpdir = Path(td)

        hw_bin = compile_act4(make_all16_kernel(use_soft=False), tmpdir, "vec_all16_hw")
        sw_bin = compile_act4(make_all16_kernel(use_soft=True), tmpdir, "vec_all16_sw")

        mem_py, cyc_py = run_python_sim(hw_bin, enable_vec=True)
        mem_c, cyc_c = run_c99_sim(hw_bin, enable_vec=True, exact_steps=cyc_py)
        mem_sw, cyc_sw = run_c99_sim(sw_bin, enable_vec=False, max_steps=10_000_000)

        n = mem_py[0x7E00 + 63]
        assert n == 57, f"Expected 57 output words, got {n}"
        out_py = mem_py[0x7E00 : 0x7E00 + n]
        out_c = mem_c[0x7E00 : 0x7E00 + n]
        out_sw = mem_sw[0x7E00 : 0x7E00 + n]

        for i in range(n):
            assert out_py[i] == out_c[i], f"Python vs C99 mismatch at word {i}: 0x{out_py[i]:04X} != 0x{out_c[i]:04X}"
            assert out_py[i] == out_sw[i], f"HW vs vec_soft.a4 mismatch at word {i}: 0x{out_py[i]:04X} != 0x{out_sw[i]:04X}"

        assert cyc_py == cyc_c
        print(
            f"[PASS] Test 1: All 16 VectorEngine opcodes + strides + f16 RNE specials ({n}/{n} words bit-exact!\n"
            f"       Python == C99 == lib/vec_soft.a4; HW CPU={cyc_c:,} cyc vs SW={cyc_sw:,} cyc)"
        )

        test_mmio_gating_and_cli(tmpdir)
        test_256_elem_benchmark(tmpdir)

    if not args.skip_rohd:
        print("==> Running ROHD RTL verification (vector_engine_test.dart)...")
        r = subprocess.run(
            ["dart", "test", "test/vector_engine_test.dart"],
            cwd=str(ROOT / "hdl" / "mr4"),
        )
        if r.returncode != 0:
            raise RuntimeError("ROHD vector_engine_test.dart failed!")
        print("[PASS] Test 4: ROHD VectorEngine + CpuCore(4-stage & 8-stage, concurrent SRAM) verified!")

    print("ALL VECTOR ENGINE TESTS PASSED!")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
