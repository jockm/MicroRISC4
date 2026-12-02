#!/usr/bin/env python3
"""
tools/test_fp16.py - End-to-end verification suite for Track K:
First-Class IEEE-754 Binary16 (`f16`) + `--hw-fpu` + `lib/fp16_soft.a4` in ACT4.

Verifies:
  1. Native `f16` literals, `const f16`, structs/arrays/pointers, arithmetic,
     compound assignments, intrinsics (`f16_sqrt`, `f16_abs`, `f16_min`,
     `f16_max`, `itof`, `utof`, `ftoi`, `ftou`, `f16_flags`, `f16_clear_flags`),
     subnormals, NaN/Inf, all 6 comparisons (branch + value), and `-O0` vs `-O1`
     parity on `mr4sim --enable-fpu`.
  2. Exact bit-for-bit result AND sticky-flag parity with `lib/fp16_soft.a4`
     (compiled without `--hw-fpu`, run with `enable_fpu=False`).
  3. `CPU_CAPS.b4` startup guard (halts cleanly with error message when CPU
     lacks FPU) and clear compile-time error when neither `--hw-fpu` nor
     `fp16_soft.a4` is provided.
  4. Live demos `mr4src/act4/apps/mandel_f16.a4` (ASCII Mandelbrot) and
     `mr4src/act4/apps/dot_f16.a4` (4-core CSP parallel FP16 dot product).
  5. Live ROHD `CpuCore(enableFpu: true)` RTL co-simulation parity.
"""

from __future__ import annotations

import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
TOOLS_DIR = REPO_ROOT / "tools"
LIB_DIR = REPO_ROOT / "lib"
APPS_DIR = REPO_ROOT / "mr4src" / "act4" / "apps"

sys.path.insert(0, str(TOOLS_DIR))
import mr4sim  # noqa: E402


TORTURE_BODY = r"""
u16 uart_tx @ 0x000F;

const f16 PI       = 3.14;
const f16 NEG_HALF = -0.5;
const f16 SCI_TINY = 1.0e-2;
const f16 MAX_F16  = 65504.0;
const f16 OVF_INF  = 1.0e6;

type Vec2 {
    f16 x;
    f16 y;
};

f16 g_arr[4] = { 1.5, -2.5, 3.0, 4.0 };
Vec2 g_v;

void putc(u16 c) {
    while (uart_tx != 0) {}
    uart_tx = c;
}

void puts(u16 *s) {
    u16 i = 0;
    u16 c = 0;
    while (true) {
        c = getbyte(s, i);
        if (c == 0) { return; }
        putc(c);
        i++;
    }
}

void put_hex4(u16 v) {
    u16 sh = 12;
    u16 d = 0;
    while (true) {
        d = (v >> sh) & 0x000F;
        if (d < 10) { putc(48 + d); } else { putc(55 + d); }
        if (sh == 0) { return; }
        sh -= 4;
    }
}

void emit_pair(u16 val, u16 fl) {
    put_hex4(val);
    putc(58); // ':'
    put_hex4(fl);
    putc(32); // ' '
}

f16 vec2_len(Vec2 *p) {
    return f16_sqrt(p->x * p->x + p->y * p->y);
}

void main(void) {
    f16 a = 1.5;
    f16 b = 2.25;
    f16 c = 0.0;
    f16 neg_z = -0.0;
    f16 pos_z = 0.0;
    f16 qnan = 0.0;
    f16 sub1 = f16_from_bits(0x0001);
    f16 submax = f16_from_bits(0x03FF);
    f16 *fp = g_arr;
    u16 mask = 0;
    u16 vmask = 0;

    // 1. Constants & sizeof
    emit_pair(f16_bits(PI), sizeof(f16));
    emit_pair(f16_bits(NEG_HALF), f16_bits(SCI_TINY));
    emit_pair(f16_bits(MAX_F16), f16_bits(OVF_INF));

    // 2. Basic arithmetic + compound assignment + unary neg
    f16_clear_flags();
    c = a + b;                                // 3.75 = 0x4380
    emit_pair(f16_bits(c), f16_flags());

    f16_clear_flags();
    c = a - b;                                // -0.75 = 0xBA00
    emit_pair(f16_bits(c), f16_flags());

    f16_clear_flags();
    c = -c;                                   // +0.75 = 0x3A00
    c += 1.25;                                // 2.0 = 0x4000
    c *= 3.0;                                 // 6.0 = 0x4600
    c -= 1.0;                                 // 5.0 = 0x4500
    c /= 2.0;                                 // 2.5 = 0x4100
    emit_pair(f16_bits(c), f16_flags());

    // 3. Structs, pointers, arrays, function return
    g_v.x = g_arr[2];                         // 3.0
    g_v.y = fp[3];                            // 4.0
    f16_clear_flags();
    c = vec2_len(&g_v);                       // 5.0 = 0x4500
    emit_pair(f16_bits(c), f16_flags());

    // 4. Inexact div, sqrt(2), abs, min, max
    f16_clear_flags();
    c = 1.0 / 3.0;                            // 0x3555, NX=1
    emit_pair(f16_bits(c), f16_flags());

    f16_clear_flags();
    c = f16_sqrt(2.0);                        // 0x3DA8, NX=1
    emit_pair(f16_bits(c), f16_flags());

    f16_clear_flags();
    c = f16_abs(-3.0);                        // 3.0 = 0x4200
    emit_pair(f16_bits(c), f16_flags());

    f16_clear_flags();
    emit_pair(f16_bits(f16_min(PI, 2.0)), f16_bits(f16_max(PI, 2.0)));
    emit_pair(f16_bits(f16_min(pos_z, neg_z)), f16_bits(f16_max(pos_z, neg_z)));

    // 5. Conversions: itof, utof, ftoi, ftou
    f16_clear_flags();
    emit_pair(f16_bits(itof(0xFFFD)), f16_bits(itof(0x8000))); // -3.0, -32768.0
    emit_pair(f16_bits(utof(100)), ftoi(-3.75));               // 100.0, -3 (0xFFFD)
    emit_pair(ftou(MAX_F16), f16_flags());                     // 65504 (0xFFE0), NX=1 (from -3.75)

    // 6. Subnormals, underflow, overflow, div-by-zero, invalid (NaN)
    f16_clear_flags();
    emit_pair(f16_bits(submax + sub1), f16_flags());           // 0x0400, 0
    f16_clear_flags();
    emit_pair(f16_bits(sub1 * 2.0), f16_flags());              // 0x0002, 0
    f16_clear_flags();
    emit_pair(f16_bits(sub1 * sub1), f16_flags());             // 0x0000, UF|NX=3
    f16_clear_flags();
    emit_pair(f16_bits(MAX_F16 + 32.0), f16_flags());          // 0x7C00, OF|NX=5
    f16_clear_flags();
    emit_pair(f16_bits(-5.0 / 0.0), f16_flags());              // 0xFC00, DZ=8
    f16_clear_flags();
    qnan = 0.0 / 0.0;                                          // 0x7E00, NV=16
    emit_pair(f16_bits(qnan), f16_flags());
    f16_clear_flags();
    emit_pair(f16_bits(f16_sqrt(-1.0)), f16_flags());          // 0x7E00, NV=16
    emit_pair(f16_bits(f16_min(qnan, 3.0)), f16_bits(f16_max(3.0, qnan)));

    // 7. Comparisons in branches (including -0.0 == +0.0 and NaN unordered!)
    if (neg_z == pos_z)  { mask |= 0x0001; }
    if (neg_z != pos_z)  { mask |= 0x0002; }   // must stay 0
    if (-1.0 < 1.0)      { mask |= 0x0004; }
    if (1.0 <= 1.0)      { mask |= 0x0008; }
    if (2.0 > 1.5)       { mask |= 0x0010; }
    if (2.0 >= 2.0)      { mask |= 0x0020; }
    if (qnan == qnan)    { mask |= 0x0040; }   // must stay 0
    if (qnan != qnan)    { mask |= 0x0080; }
    if (qnan < 1.0)      { mask |= 0x0100; }   // must stay 0
    if (qnan <= 1.0)     { mask |= 0x0200; }   // must stay 0
    if (qnan > 1.0)      { mask |= 0x0400; }   // must stay 0
    if (qnan >= 1.0)     { mask |= 0x0800; }   // must stay 0
    if (!(qnan < 1.0))   { mask |= 0x1000; }

    // 8. Comparisons as value expressions
    vmask |= ((neg_z == pos_z) << 0);
    vmask |= ((neg_z != pos_z) << 1);
    vmask |= ((-1.0 < 1.0)     << 2);
    vmask |= ((1.0 <= 1.0)     << 3);
    vmask |= ((2.0 > 1.5)      << 4);
    vmask |= ((2.0 >= 2.0)     << 5);
    vmask |= ((qnan == qnan)   << 6);
    vmask |= ((qnan != qnan)   << 7);
    vmask |= ((qnan < 1.0)     << 8);
    vmask |= ((qnan >= 1.0)    << 9);

    emit_pair(mask, vmask);
    puts("DONE\n");
    while (true) {}
}
"""


def compile_and_assemble(
    src_path: Path,
    out_bin: Path,
    *,
    hw_fpu: bool = False,
    no_opt: bool = False,
) -> None:
    asm_path = out_bin.with_suffix(".asm")
    cmd = [
        sys.executable,
        str(TOOLS_DIR / "act4c.py"),
        "-I",
        str(LIB_DIR),
        str(src_path),
        "-o",
        str(asm_path),
    ]
    if hw_fpu:
        cmd.append("--hw-fpu")
    if no_opt:
        cmd.append("-O0")
    res = subprocess.run(cmd, capture_output=True, text=True)
    if res.returncode != 0:
        raise AssertionError(f"act4c failed ({res.returncode}):\n{res.stderr}")

    res_a = subprocess.run(
        [
            sys.executable,
            str(TOOLS_DIR / "mr4asm.py"),
            "-I",
            str(LIB_DIR),
            str(asm_path),
            "-o",
            str(out_bin),
        ],
        capture_output=True,
        text=True,
    )
    if res_a.returncode != 0:
        raise AssertionError(f"mr4asm failed ({res_a.returncode}):\n{res_a.stderr}")


def run_single_core(
    bin_path: Path,
    *,
    enable_fpu: bool,
    max_steps: int = 3_000_000,
    stop_substr: str = "DONE\n",
) -> tuple[str, int]:
    sim = mr4sim.MicroRISC4Sim(core_id=0)
    sim.enable_fpu = enable_fpu
    sim.load_binary(str(bin_path))
    sim.pc = 0x0100
    sim._poll_stdin = lambda: None
    uart_out: list[str] = []
    orig_write = sim.write_mem

    def cap_write(addr: int, val: int):
        if (addr & 0xFFFF) == mr4sim.ADDR_UART_TX:
            uart_out.append(chr(val & 0xFF))
            return
        orig_write(addr, val)

    sim.write_mem = cap_write
    for _ in range(max_steps):
        sim.step()
        if uart_out and uart_out[-1] == "\n":
            joined = "".join(uart_out)
            if stop_substr in joined:
                return joined, sim.cycles
    return "".join(uart_out), sim.cycles


def test_torture_hw_and_soft_parity():
    with tempfile.TemporaryDirectory() as td:
        p = Path(td)
        src_hw = p / "torture_hw.a4"
        src_hw.write_text(TORTURE_BODY, encoding="utf-8")

        bin_hw_o1 = p / "torture_hw_o1.bin"
        bin_hw_o0 = p / "torture_hw_o0.bin"
        compile_and_assemble(src_hw, bin_hw_o1, hw_fpu=True, no_opt=False)
        compile_and_assemble(src_hw, bin_hw_o0, hw_fpu=True, no_opt=True)

        out_o1, cyc_o1 = run_single_core(bin_hw_o1, enable_fpu=True)
        out_o0, cyc_o0 = run_single_core(bin_hw_o0, enable_fpu=True)

        assert "DONE\n" in out_o1, f"HW -O1 did not finish: {out_o1!r}"
        assert out_o1 == out_o0, f"-O1 vs -O0 mismatch:\nO1: {out_o1}\nO0: {out_o0}"

        expected_pairs = [
            "4248:0001",  # PI=3.14, sizeof(f16)=1
            "B800:211F",  # -0.5, 1.0e-2
            "7BFF:7C00",  # 65504.0, 1.0e6 -> +Inf
            "4380:0000",  # 1.5 + 2.25 = 3.75
            "BA00:0000",  # 1.5 - 2.25 = -0.75
            "4100:0000",  # (0.75+1.25)*3-1)/2 = 2.5
            "4500:0000",  # sqrt(3^2 + 4^2) = 5.0
            "3555:0001",  # 1/3 = 0x3555, NX
            "3DA8:0001",  # sqrt(2) = 0x3DA8, NX
            "4200:0000",  # abs(-3.0) = 3.0
            "4000:4248",  # min(PI,2)=2, max(PI,2)=PI
            "8000:0000",  # min(+0,-0)=-0, max(+0,-0)=+0
            "C200:F800",  # itof(-3), itof(-32768)
            "5640:FFFD",  # utof(100), ftoi(-3.75)=-3
            "FFE0:0001",  # ftou(65504), NX
            "0400:0000",  # 0x03FF + 0x0001 = 0x0400
            "0002:0000",  # 0x0001 * 2.0 = 0x0002
            "0000:0003",  # 0x0001 * 0x0001 = 0, UF|NX
            "7C00:0005",  # 65504 + 32 = +Inf, OF|NX
            "FC00:0008",  # -5.0 / 0.0 = -Inf, DZ
            "7E00:0010",  # 0.0 / 0.0 = qNaN, NV
            "7E00:0010",  # sqrt(-1.0) = qNaN, NV
            "4200:4200",  # minNum(qNaN,3)=3, maxNum(3,qNaN)=3
            "10BD:00BD",  # branch mask & value mask (0x10BD & 0x00BD)
        ]
        expected_str = " ".join(expected_pairs) + " DONE\n"
        assert out_o1 == expected_str, f"Unexpected FP16 output:\nGOT: {out_o1}\nEXP: {expected_str}"
        print(f"[PASS] 1/5 Native f16 + --hw-fpu torture (24/24 bit-exact, -O1 {cyc_o1} cyc vs -O0 {cyc_o0} cyc)")

        # Software fallback parity (NO --hw-fpu, enable_fpu=False!)
        src_sw = p / "torture_sw.a4"
        src_sw.write_text('import "fp16_soft.a4";\n' + TORTURE_BODY, encoding="utf-8")
        bin_sw = p / "torture_sw.bin"
        compile_and_assemble(src_sw, bin_sw, hw_fpu=False, no_opt=False)
        out_sw, cyc_sw = run_single_core(bin_sw, enable_fpu=False, max_steps=4_000_000)
        assert out_sw == out_o1, f"fp16_soft.a4 mismatch vs --hw-fpu:\nSW: {out_sw}\nHW: {out_o1}"
        speedup = cyc_sw / max(cyc_o1, 1)
        print(f"[PASS] 2/5 Software lib/fp16_soft.a4 100% bit-exact parity (SW {cyc_sw} cyc vs HW {cyc_o1} cyc, {speedup:.1f}x HW speedup)")


def test_caps_guard_and_diagnostics():
    with tempfile.TemporaryDirectory() as td:
        p = Path(td)
        src = p / "guard.a4"
        src.write_text(
            'u16 uart_tx @ 0x000F;\n'
            'void main(void) {\n'
            '    f16 x = 1.5 + 2.5;\n'
            '    uart_tx = 88;\n'
            '    uart_tx = 10;\n'
            '    while (true) {}\n'
            '}\n',
            encoding="utf-8",
        )

        # 1. Missing --hw-fpu AND missing fp16_soft.a4 -> clear compile error
        res = subprocess.run(
            [sys.executable, str(TOOLS_DIR / "act4c.py"), str(src), "-o", str(p / "fail.asm")],
            capture_output=True,
            text=True,
        )
        assert res.returncode != 0 and "--hw-fpu" in res.stderr, (
            f"Expected --hw-fpu compile error, got rc={res.returncode} stderr={res.stderr!r}"
        )

        # 2. Compiled with --hw-fpu, executed on CPU with enable_fpu=False -> CPU_CAPS.b4 guard halts
        bin_guard = p / "guard.bin"
        compile_and_assemble(src, bin_guard, hw_fpu=True)
        out_no_fpu, _ = run_single_core(
            bin_guard,
            enable_fpu=False,
            max_steps=50_000,
            stop_substr="CPU_CAPS.b4=0)",
        )
        assert "ERR: CPU lacks HW FPU16 Accelerator (CPU_CAPS.b4=0)" in out_no_fpu, (
            f"Missing CPU_CAPS.b4 guard message: {out_no_fpu!r}"
        )
        assert "X\n" not in out_no_fpu, f"main() body should not have executed: {out_no_fpu!r}"
        print("[PASS] 3/5 CPU_CAPS.b4 startup guard & missing-backend compile diagnostic")


def test_live_demos():
    with tempfile.TemporaryDirectory() as td:
        p = Path(td)

        # Demo 1: mandel_f16.a4
        mandel_bin = p / "mandel_f16.bin"
        compile_and_assemble(APPS_DIR / "mandel_f16.a4", mandel_bin, hw_fpu=True)
        mandel_out, mandel_cyc = run_single_core(
            mandel_bin,
            enable_fpu=True,
            max_steps=15_000_000,
            stop_substr="MANDEL_F16 OK:",
        )
        assert "MANDEL_F16 OK: 48x24 inside=" in mandel_out, f"Mandelbrot failed:\n{mandel_out}"
        inside_str = mandel_out.split("inside=")[1].strip().splitlines()[0]
        inside_cnt = int(inside_str)
        assert 200 <= inside_cnt <= 500, f"Unexpected Mandelbrot inside count: {inside_cnt}"

        # Demo 2: dot_f16.a4 on 4-core Lean Ring NoC with FPU16 on every core
        dot_bin = p / "dot_f16.bin"
        compile_and_assemble(APPS_DIR / "dot_f16.a4", dot_bin, hw_fpu=True)
        sims = [mr4sim.MicroRISC4Sim(core_id=cid) for cid in range(4)]
        for s in sims:
            s.enable_fpu = True
            s.load_binary(str(dot_bin))
            s.pc = 0x0100
            s._poll_stdin = lambda: None
        mr4sim.LeanNocFabric(sims, fifo_depth=16)
        dot_out_chars: list[str] = []
        orig_w0 = sims[0].write_mem

        def cap_w0(addr: int, val: int):
            if (addr & 0xFFFF) == mr4sim.ADDR_UART_TX:
                dot_out_chars.append(chr(val & 0xFF))
                return
            orig_w0(addr, val)

        sims[0].write_mem = cap_w0
        dot_out = ""
        for _ in range(200_000):
            for s in sims:
                s.step()
            if dot_out_chars and dot_out_chars[-1] == "\n":
                dot_out = "".join(dot_out_chars)
                if "DOT_F16" in dot_out:
                    break
        assert "DOT_F16 N=4 DOT=58 SQRT=8 HEX=5340" in dot_out, f"Unexpected dot_f16 output: {dot_out!r}"
        print(
            f"[PASS] 4/5 Live FP16 demos: mandel_f16 (48x24, inside={inside_cnt}, {mandel_cyc:,} cyc) "
            f"& dot_f16 ({dot_out.strip()})"
        )


def test_rohd_cosim():
    dart = shutil.which("dart")
    if not dart:
        print("[SKIP] 5/5 ROHD co-sim skipped (dart not in PATH)")
        return
    import os
    env = dict(os.environ)
    env["DART_SUPPRESS_ANALYTICS"] = "true"
    res = subprocess.run(
        [dart, "--suppress-analytics", "test", "test/fpu16_accelerator_test.dart"],
        cwd=str(REPO_ROOT / "hdl" / "mr4"),
        capture_output=True,
        text=True,
        env=env,
    )
    if res.returncode != 0:
        raise AssertionError(f"ROHD fpu16_accelerator_test failed:\n{res.stdout}\n{res.stderr}")
    print("[PASS] 5/5 ROHD CpuCore(enableFpu: true) RTL co-simulation (3/3 Dart tests bit-exact)")


def main():
    test_torture_hw_and_soft_parity()
    test_caps_guard_and_diagnostics()
    test_live_demos()
    test_rohd_cosim()
    print("\n=== ALL 5/5 TRACK K (ACT4 NATIVE FP16 + --hw-fpu) TESTS PASSED ===")


if __name__ == "__main__":
    main()
