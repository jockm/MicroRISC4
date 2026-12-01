#!/usr/bin/env python3
"""
tools/test_act4c_opt.py - Track H.2 ACT4 Optimizing Backend Regression Suite.

Verifies semantic equivalence (-O0 vs -O1 default), pointer/MMIO/ISR/inline-asm
soundness, binary size shrink, and dynamic cycle reduction in `tools/act4c.py`.
"""

import subprocess
import sys
import tempfile
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
TOOLS_DIR = REPO_ROOT / "tools"
LIB_DIR = REPO_ROOT / "lib"

sys.path.insert(0, str(TOOLS_DIR))
import mr4sim  # noqa: E402


TORTURE_SRC = r'''
const u16 MASK_LO = 0x00FF;
const u16 BASE_VAL = 10;

u16 g_acc = 0;
u16 g_arr[8];
u16 g_isr_flag = 0;
u16 g_cpuid @ 0x000D;
u16 g_uart_tx @ 0x000F;

void isr_bump(void) @ trap(2) {
    g_isr_flag = g_isr_flag + 7;
}

void putc(u16 ch) {
    g_uart_tx = ch;
}

void put_hex_nib(u16 n) {
    n = n & 15;
    if (n < 10) {
        putc(48 + n);
    } else {
        putc(55 + n);
    }
}

void put_u16_hex(u16 v) {
    put_hex_nib(v >> 12);
    put_hex_nib(v >> 8);
    put_hex_nib(v >> 4);
    put_hex_nib(v);
}

void check(u16 cond, u16 tag) {
    if (cond) {
        putc(tag);
    } else {
        putc('!');
        putc(tag);
    }
}

// Exercises constant folding, VN register/memory caching, small-imm ALU, APUSH->R3 spill
u16 test_arith_and_spills(u16 a, u16 b) {
    u16 x = 0;
    u16 y = 0;
    u16 z = 0;
    u16 c = (BASE_VAL + 5) * 2 + (1 << 4) - (MASK_LO & 0x000F); // 30 + 16 - 15 = 31
    x = a + 0;
    y = x * 1;
    z = (1 + b) + (2 * a);
    g_arr[y - 1] = (a | b) ^ c;
    g_arr[y] = (a & b) + (a - 2) + (b + 3);
    return g_arr[y - 1] + g_arr[y] + z;
}

// Exercises pointer aliasing (&var, *p write invalidating cached var, array store)
u16 test_aliasing(void) {
    u16 local_x = 11;
    u16 *p = 0;
    u16 before = 0;
    u16 after = 0;
    u16 via_ptr = 0;
    p = &local_x;
    before = local_x;
    *p = 99;
    after = local_x;
    local_x = 42;
    via_ptr = *p;
    return before + after + via_ptr; // 11 + 99 + 42 = 152
}

// Exercises all 6 unsigned relational ops across 0, 1, 0x7FFF, 0x8000, 0xFFFF
u16 test_unsigned_cmp(void) {
    u16 ok = 0;
    u16 z = 0;
    u16 one = 1;
    u16 mid0 = 0x7FFF;
    u16 mid1 = 0x8000;
    u16 top = 0xFFFF;

    if (z < one) { ok++; }
    if (one > z) { ok++; }
    if (z <= z) { ok++; }
    if (z >= z) { ok++; }
    if (one >= 1) { ok++; }
    if (z < 1) { ok++; }
    if (mid0 < mid1) { ok++; }
    if (mid1 > mid0) { ok++; }
    if (mid1 < top) { ok++; }
    if (top > mid1) { ok++; }
    if (top >= mid1) { ok++; }
    if (mid0 <= mid1) { ok++; }
    if (0 < one) { ok++; }
    if (0 >= z) { ok++; }
    if (!(top < mid1)) { ok++; }
    if (!(z > 0)) { ok++; }
    return ok; // 16
}

// Exercises @trap(2) ISR mutation + inline asm barrier + MMIO reads
u16 test_isr_mmio_inline(void) {
    u16 r0 = 0;
    u16 r1 = 0;
    u16 after_isr = 0;
    r0 = g_cpuid;
    r1 = g_cpuid;
    g_isr_flag = 5;
    trap(2, 0x00);
    after_isr = g_isr_flag; // must reload 12 (not cached 5!)

    g_acc = 100;
    asm {
        LOAD16  R0, _g_acc
        LD      R1, (R0)
        INC     R1
        INC     R1
        LD      (R0), R1
    }
    return after_isr + g_acc + (r0 - r1); // 12 + 102 + 0 = 114
}

// Exercises setbyte (live R3!), getbyte, while(true) break, and void-fn dead R1
void fill_pattern(u16 *buf, u16 n) {
    u16 i = 0;
    while (true) {
        if (i >= n) {
            break;
        }
        setbyte(buf, i, 65 + i);
        i++;
    }
}

void main(void) {
    u16 r1 = 0;
    u16 r2 = 0;
    u16 r3 = 0;
    u16 r4 = 0;
    u16 r5 = 0;
    r1 = test_arith_and_spills(3, 5);   // arr[2]=(7^31)=24, arr[3]=1+1+8=10, z=6+6=12 => 46
    r2 = test_aliasing();               // 152
    r3 = test_unsigned_cmp();           // 16
    r4 = test_isr_mmio_inline();        // 114
    fill_pattern(g_arr, 4);
    r5 = getbyte(g_arr, 0) + getbyte(g_arr, 3); // 65 + 68 = 133

    check(r1 == 46, 'A');
    check(r2 == 152, 'B');
    check(r3 == 16, 'C');
    check(r4 == 114, 'D');
    check(r5 == 133, 'E');
    putc(':');
    put_u16_hex(r1 + r2 + r3 + r4 + r5);    // 461 = 0x01CD
    putc('\n');
    while (true) {}
}
'''


def build_and_run(src_path: Path, tmp: Path, tag: str, extra_flags: list[str]) -> tuple[int, int, str, str]:
    asm_path = tmp / f"{tag}.asm"
    bin_path = tmp / f"{tag}.bin"
    res_c = subprocess.run(
        [sys.executable, str(TOOLS_DIR / "act4c.py"), str(src_path), "-o", str(asm_path), "-I", str(LIB_DIR), *extra_flags],
        capture_output=True,
        text=True,
    )
    assert res_c.returncode == 0, f"act4c ({tag}) failed:\n{res_c.stderr}"
    res_a = subprocess.run(
        [sys.executable, str(TOOLS_DIR / "mr4asm.py"), "-I", str(LIB_DIR), str(asm_path), "-o", str(bin_path)],
        capture_output=True,
        text=True,
    )
    assert res_a.returncode == 0, f"mr4asm ({tag}) failed:\n{res_a.stderr}"

    sim = mr4sim.MicroRISC4Sim(core_id=0)
    sim.load_binary(str(bin_path))
    sim.pc = 0x0100
    sim._poll_stdin = lambda: None
    uart: list[str] = []
    orig_write = sim.write_mem

    def cap(addr: int, val: int):
        if (addr & 0xFFFF) == mr4sim.ADDR_UART_TX:
            uart.append(chr(val & 0xFF))
            return
        orig_write(addr, val)

    sim.write_mem = cap
    for _ in range(200000):
        sim.step()
        if "\n" in uart:
            break
    return bin_path.stat().st_size, sim.cycles, "".join(uart), asm_path.read_text(encoding="utf-8")


def main() -> int:
    with tempfile.TemporaryDirectory(prefix="mr4_opt_test_") as d:
        tmp = Path(d)
        src = tmp / "torture.a4"
        src.write_text(TORTURE_SRC, encoding="utf-8")

        sz0, cyc0, out0, asm0 = build_and_run(src, tmp, "o0", ["-O0"])
        sz1, cyc1, out1, asm1 = build_and_run(src, tmp, "o1", [])

        assert out0 == "ABCDE:01CD\n", f"-O0 unexpected output: {out0!r}"
        assert out1 == out0, f"-O1 mismatch vs -O0: {out1!r} != {out0!r}"
        assert sz1 < sz0, f"-O1 did not shrink torture binary ({sz1} >= {sz0})"
        assert cyc1 < cyc0, f"-O1 did not reduce dynamic cycles ({cyc1} >= {cyc0})"
        # Verify inline asm block was preserved verbatim
        assert "LOAD16  R0, _g_acc" in asm1 and "INC     R1" in asm1
        # Verify R3 spill promotion replaced APUSH/APOP in test_arith_and_spills
        assert asm1.count("RCALL   _ACT4_APUSH_R1") < asm0.count("RCALL   _ACT4_APUSH_R1")
        # Verify single-level _CMP_LT lowering avoided _CMP_GE calls in torture
        assert "_CMP_GE" not in asm1
        print(
            f"[PASS] 1/2 Torture semantics (-O0 vs -O1 identical: {out1.strip()!r}, "
            f"size {sz0}B -> {sz1}B [{100*(sz0-sz1)/sz0:.1f}% shrink], "
            f"cycles {cyc0} -> {cyc1} [{100*(cyc0-cyc1)/cyc0:.1f}% faster])",
            flush=True,
        )

        # Verify real-world app shrink on xi.a4
        xi_sizes = []
        for tag, flags in [("xi_o0", ["-O0"]), ("xi_o1", [])]:
            asm_p = tmp / f"{tag}.asm"
            bin_p = tmp / f"{tag}.prg"
            subprocess.run(
                [sys.executable, str(TOOLS_DIR / "act4c.py"), str(REPO_ROOT / "mr4src/act4/apps/xi.a4"),
                 "-o", str(asm_p), "-I", str(LIB_DIR), "--org", "0x0400", "--nopreamble", *flags],
                check=True, capture_output=True,
            )
            subprocess.run(
                [sys.executable, str(TOOLS_DIR / "mr4asm.py"), "-I", str(LIB_DIR),
                 "--sparsebin", str(asm_p), "-o", str(bin_p)],
                check=True, capture_output=True,
            )
            xi_sizes.append(bin_p.stat().st_size)
        xi_shrink = 100.0 * (xi_sizes[0] - xi_sizes[1]) / xi_sizes[0]
        assert xi_shrink >= 5.0, f"Expected >= 5% shrink on xi.a4, got {xi_shrink:.2f}%"
        print(
            f"[PASS] 2/2 Real-world XI.PRG shrink verified ({xi_sizes[0]}B -> {xi_sizes[1]}B, -{xi_shrink:.2f}%)",
            flush=True,
        )

    print("\n=== ALL 2/2 TRACK H.2 (ACT4 OPTIMIZING BACKEND) TESTS PASSED ===", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
