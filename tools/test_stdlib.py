#!/usr/bin/env python3
"""
Phase 5 Track V.2: Modular ACT4 Standard Library Test Suite
===========================================================
Verifies all four zero-bloat ACT4 standard library modules:
  1. lib/std_str.a4  (str_len, str_cmp, str_icmp, str_cpy, str_cat, str_chr,
                      str_find, str_prefix, mem_cpy, mem_set)
  2. lib/std_fmt.a4  (fmt_u16, fmt_i16, fmt_hex, fmt_f16, parse_u16, parse_i16,
                      parse_hex, OutBuf buffered builder)
  3. lib/std_algo.a4 (sort_u16, bsearch_u16, crc16, crc16_update, rng_seed,
                      rng_next, rng_range)
  4. lib/std_mem.a4  (Arena bump/reset/mark/restore allocator, mem_zero, mem_cmp)
  5. Zero-bloat Track V.1 DCE proof on host act4c.py (importing all 4 modules
     adds 0 bytes of dead code/globals/M4R_LIB)
  6. Resident ACT4C.PRG + ASM.PRG on-board compilation, execution & DCE proof
     inside MR4OS (FAT32 8.3 /LIB/STD_*.A4 compatibility)
"""

from __future__ import annotations

import subprocess
import sys
import tempfile
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
TOOLS_DIR = REPO_ROOT / "tools"
LIB_DIR = REPO_ROOT / "lib"
BUILD_DIR = REPO_ROOT / "build"
OS_BUILD = BUILD_DIR / "os"

sys.path.insert(0, str(TOOLS_DIR))
import mr4sim  # noqa: E402
import test_os  # noqa: E402


def compile_and_run(src_code: str, opt: bool = False, max_steps: int = 2_000_000) -> tuple[str, int, str]:
    """Compile standalone ACT4 program with UART PUTC output, assemble, and run in mr4sim."""
    with tempfile.TemporaryDirectory() as td:
        td_path = Path(td)
        a4 = td_path / "prog.a4"
        asm = td_path / "prog.asm"
        bin_f = td_path / "prog.bin"
        a4.write_text(src_code, encoding="utf-8")

        cmd = [sys.executable, str(TOOLS_DIR / "act4c.py"), str(a4), "-o", str(asm), "-I", str(LIB_DIR)]
        if opt:
            cmd.append("-O")
        c = subprocess.run(cmd, capture_output=True, text=True, check=False)
        assert c.returncode == 0, f"act4c.py failed:\n{c.stderr}\n{c.stdout}"

        a = subprocess.run(
            [sys.executable, str(TOOLS_DIR / "mr4asm.py"), "-I", str(LIB_DIR), str(asm), "-o", str(bin_f)],
            capture_output=True,
            text=True,
            check=False,
        )
        assert a.returncode == 0, f"mr4asm.py failed:\n{a.stderr}\n{a.stdout}"

        sim = mr4sim.MicroRISC4Sim(core_id=0)
        sim.load_binary(str(bin_f))
        sim.pc = 0x0100
        uart_out: list[str] = []
        orig_w = sim.write_mem

        def hook_w(addr: int, val: int) -> None:
            if addr == 0x000F:
                b = val & 0xFF
                if b == 4:
                    sim.halted = True
                else:
                    uart_out.append(chr(b))
                return
            orig_w(addr, val)

        sim.write_mem = hook_w
        sim._poll_stdin = lambda: None
        steps = 0
        while not sim.halted and steps < max_steps:
            sim.step()
            steps += 1
        assert sim.halted, f"Program did not halt in {max_steps} steps; out={''.join(uart_out)!r}"
        return "".join(uart_out), bin_f.stat().st_size, asm.read_text(encoding="utf-8")


COMMON_HARNESS = """
void putc_hw(u16 ch) {
    u16 *tx = 0x000F;
    *tx = ch;
}
void puts_hw(u16 *s) {
    u16 i = 0;
    u16 ch = 0;
    while (true) {
        ch = getbyte(s, i);
        if (ch == 0) { break; }
        putc_hw(ch);
        i++;
    }
}
void halt_ok(void) {
    puts_hw("PASS");
    putc_hw(4);
}
void fail_at(u16 code) {
    putc_hw('F');
    putc_hw(48 + (code / 10));
    putc_hw(48 + (code % 10));
    putc_hw(4);
}
void check(u16 cond, u16 code) {
    if (cond == 0) {
        fail_at(code);
    }
}
"""


def test_std_str() -> None:
    prog = (
        'import "std_str.a4";\n'
        + COMMON_HARNESS
        + """
u16 buf[16];
u16 wsrc[4] = {0x1111, 0x2222, 0x3333, 0x4444};
u16 wdst[4];

void main(void) {
    u16 n = 0;
    check(str_len("") == 0, 1);
    check(str_len("A") == 1, 2);
    check(str_len("Hello!") == 6, 3);

    check(str_cmp("abc", "abc") == 0, 4);
    check(str_cmp("abc", "abd") == 0xFFFF, 5);
    check(str_cmp("abd", "abc") == 1, 6);
    check(str_cmp("ab", "abc") == 0xFFFF, 7);

    check(str_icmp("Hello", "hELLo") == 0, 8);
    check(str_icmp("Alpha", "beta") == 0xFFFF, 9);
    check(str_icmp("Zebra", "apple") == 1, 10);

    n = str_cpy(buf, "MicroRISC4", 32);
    check(n == 10 && str_cmp(buf, "MicroRISC4") == 0, 11);
    n = str_cpy(buf, "MicroRISC4", 6);
    check(n == 5 && str_cmp(buf, "Micro") == 0, 12);
    check(str_cpy(buf, "X", 0) == 0, 13);
    check(str_cpy(buf, "X", 1) == 0 && getbyte(buf, 0) == 0, 14);

    str_cpy(buf, "Hi", 8);
    n = str_cat(buf, " there!", 8);
    check(n == 7 && str_cmp(buf, "Hi ther") == 0, 15);
    str_cpy(buf, "AB", 16);
    n = str_cat(buf, "CD", 16);
    check(n == 4 && str_cmp(buf, "ABCD") == 0, 16);

    check(str_chr("banana", 'n') == 2, 17);
    check(str_chr("banana", 'z') == 0xFFFF, 18);
    check(str_chr("abc", 0) == 3, 19);

    check(str_find("hello world", "") == 0, 20);
    check(str_find("hello world", "hello") == 0, 21);
    check(str_find("hello world", "wor") == 6, 22);
    check(str_find("hello world", "ld") == 9, 23);
    check(str_find("hello world", "xyz") == 0xFFFF, 24);
    check(str_find("aaab", "aab") == 1, 25);

    check(str_prefix("MicroRISC4", "Micro") == 1, 26);
    check(str_prefix("MicroRISC4", "") == 1, 27);
    check(str_prefix("Micro", "MicroRISC4") == 0, 28);
    check(str_prefix("Micro", "Macro") == 0, 29);

    mem_set(wdst, 0xAAAA, 4);
    check(wdst[0] == 0xAAAA && wdst[3] == 0xAAAA, 30);
    mem_cpy(wdst, wsrc, 4);
    check(wdst[0] == 0x1111 && wdst[2] == 0x3333 && wdst[3] == 0x4444, 31);
    halt_ok();
}
"""
    )
    for opt in (False, True):
        out, sz, _ = compile_and_run(prog, opt=opt)
        assert out == "PASS", f"std_str (opt={opt}) failed: {out!r}"
    print(f"[PASS] std_str.a4 (-O0 & -O1, {sz} B)")


def test_std_fmt() -> None:
    prog = (
        'import "std_str.a4";\n'
        'import "std_fmt.a4";\n'
        + COMMON_HARNESS
        + """
u16 buf[16];
u16 ob_mem[32];
OutBuf ob;

void main(void) {
    u16 v = 0;
    u16 n = 0;

    // fmt_u16
    n = fmt_u16(0, buf, 16);
    check(n == 1 && str_cmp(buf, "0") == 0, 1);
    n = fmt_u16(42, buf, 16);
    check(n == 2 && str_cmp(buf, "42") == 0, 2);
    n = fmt_u16(65535, buf, 16);
    check(n == 5 && str_cmp(buf, "65535") == 0, 3);
    n = fmt_u16(65535, buf, 4);
    check(n == 3 && str_cmp(buf, "655") == 0, 4);

    // fmt_i16
    check(fmt_i16(0, buf, 16) == 1 && str_cmp(buf, "0") == 0, 5);
    check(fmt_i16(32767, buf, 16) == 5 && str_cmp(buf, "32767") == 0, 6);
    check(fmt_i16(0xFFFF, buf, 16) == 2 && str_cmp(buf, "-1") == 0, 7);
    check(fmt_i16(0x8000, buf, 16) == 6 && str_cmp(buf, "-32768") == 0, 8);

    // fmt_hex
    check(fmt_hex(0, buf, 0, 16) == 1 && str_cmp(buf, "0") == 0, 9);
    check(fmt_hex(0x2A, buf, 0, 16) == 2 && str_cmp(buf, "2A") == 0, 10);
    check(fmt_hex(0x2A, buf, 4, 16) == 4 && str_cmp(buf, "002A") == 0, 11);
    check(fmt_hex(0xBEEF, buf, 4, 16) == 4 && str_cmp(buf, "BEEF") == 0, 12);

    // fmt_f16 (IEEE-754 binary16 bit patterns)
    fmt_f16(0x0000, buf, 16); check(str_cmp(buf, "0.000") == 0, 13);
    fmt_f16(0x8000, buf, 16); check(str_cmp(buf, "-0.000") == 0, 14);
    fmt_f16(0x3E00, buf, 16); check(str_cmp(buf, "1.500") == 0, 15);
    fmt_f16(0xC280, buf, 16); check(str_cmp(buf, "-3.250") == 0, 16);
    fmt_f16(0x3000, buf, 16); check(str_cmp(buf, "0.125") == 0, 17);
    fmt_f16(0x7BFF, buf, 16); check(str_cmp(buf, "65504.000") == 0, 18);
    fmt_f16(0x7C00, buf, 16); check(str_cmp(buf, "Inf") == 0, 19);
    fmt_f16(0xFC00, buf, 16); check(str_cmp(buf, "-Inf") == 0, 20);
    fmt_f16(0x7E00, buf, 16); check(str_cmp(buf, "NaN") == 0, 21);
    // 0.99951171875 (0x3BFF) rounds up across decimal carry to 1.000!
    fmt_f16(0x3BFF, buf, 16); check(str_cmp(buf, "1.000") == 0, 22);

    // parse_u16
    check(parse_u16("  65535", &v) == 1 && v == 65535, 23);
    check(parse_u16("0", &v) == 1 && v == 0, 24);
    check(parse_u16("65536", &v) == 0, 25);
    check(parse_u16("", &v) == 0, 26);
    check(parse_u16("12a", &v) == 0, 27);

    // parse_i16
    check(parse_i16("+32767", &v) == 1 && v == 32767, 28);
    check(parse_i16(" -32768", &v) == 1 && v == 0x8000, 29);
    check(parse_i16("-42", &v) == 1 && v == 0xFFD6, 30);
    check(parse_i16("32768", &v) == 0, 31);
    check(parse_i16("-32769", &v) == 0, 32);
    check(parse_i16("-", &v) == 0, 33);

    // parse_hex
    check(parse_hex("0xBEEF", &v) == 1 && v == 0xBEEF, 34);
    check(parse_hex(" 0X002a", &v) == 1 && v == 0x002A, 35);
    check(parse_hex("dead", &v) == 1 && v == 0xDEAD, 36);
    check(parse_hex("12345", &v) == 0, 37);
    check(parse_hex("0x", &v) == 0, 38);

    // OutBuf builder
    out_init(&ob, ob_mem, 64);
    out_puts(&ob, "v=");
    out_put_u16(&ob, 123);
    out_putc(&ob, ',');
    out_put_i16(&ob, 0xFFF9);
    out_puts(&ob, ",0x");
    out_put_hex(&ob, 0x0A, 4);
    out_putc(&ob, ',');
    out_put_f16(&ob, 0x3E00);
    check(str_cmp(ob_mem, "v=123,-7,0x000A,1.500") == 0, 39);
    check(ob.len == 21, 40);

    // OutBuf reset & capacity clipping
    out_init(&ob, ob_mem, 6);
    out_puts(&ob, "ABCDEFGH");
    check(ob.len == 5 && str_cmp(ob_mem, "ABCDE") == 0, 41);
    out_reset(&ob);
    check(ob.len == 0 && getbyte(ob_mem, 0) == 0, 42);
    halt_ok();
}
"""
    )
    for opt in (False, True):
        out, sz, _ = compile_and_run(prog, opt=opt)
        assert out == "PASS", f"std_fmt (opt={opt}) failed: {out!r}"
    print(f"[PASS] std_fmt.a4 (-O0 & -O1, {sz} B)")


def test_std_algo() -> None:
    prog = (
        'import "std_algo.a4";\n'
        + COMMON_HARNESS
        + """
u16 arr[32];

void main(void) {
    u16 i = 0;
    u16 sum_before = 0;
    u16 xor_before = 0;
    u16 sum_after = 0;
    u16 xor_after = 0;
    u16 r1 = 0;
    u16 r2 = 0;
    u16 c = 0;

    // Edge cases for sort & bsearch
    sort_u16(arr, 0);
    arr[0] = 99;
    sort_u16(arr, 1);
    check(arr[0] == 99, 1);
    check(bsearch_u16(arr, 0, 99) == 0xFFFF, 2);
    check(bsearch_u16(arr, 1, 99) == 0, 3);
    check(bsearch_u16(arr, 1, 100) == 0xFFFF, 4);

    // Seed PRNG (0 remaps safely to non-zero), fill 32 words, sort & verify
    rng_seed(0);
    r1 = rng_next();
    check(r1 != 0, 5);
    rng_seed(0);
    check(rng_next() == r1, 6);

    rng_seed(0x1234);
    i = 0;
    while (i < 32) {
        arr[i] = rng_next();
        if (i == 10 || i == 20) {
            arr[i] = 0x5555; // duplicate element check
        }
        sum_before += arr[i];
        xor_before = xor_before ^ arr[i];
        i++;
    }
    sort_u16(arr, 32);
    i = 0;
    while (i < 32) {
        sum_after += arr[i];
        xor_after = xor_after ^ arr[i];
        if (i > 0) {
            check(arr[i - 1] <= arr[i], 7);
        }
        i++;
    }
    check(sum_before == sum_after && xor_before == xor_after, 8);

    // Verify bsearch finds first, last, duplicate, and misses absent key
    check(bsearch_u16(arr, 32, arr[0]) != 0xFFFF, 9);
    check(bsearch_u16(arr, 32, arr[31]) != 0xFFFF, 10);
    check(bsearch_u16(arr, 32, 0x5555) != 0xFFFF, 11);
    check(bsearch_u16(arr, 32, 0) == 0xFFFF, 12);

    // rng_range bounds
    check(rng_range(0) == 0, 13);
    i = 0;
    while (i < 20) {
        r2 = rng_range(7);
        check(r2 < 7, 14);
        i++;
    }

    // Standard CRC-16/CCITT-FALSE check vector: "123456789" -> 0x29B1
    check(crc16("123456789", 9) == 0x29B1, 15);
    c = 0xFFFF;
    i = 0;
    while (i < 9) {
        c = crc16_update(c, getbyte("123456789", i));
        i++;
    }
    check(c == 0x29B1, 16);
    check(crc16("", 0) == 0xFFFF, 17);
    halt_ok();
}
"""
    )
    for opt in (False, True):
        out, sz, _ = compile_and_run(prog, opt=opt)
        assert out == "PASS", f"std_algo (opt={opt}) failed: {out!r}"
    print(f"[PASS] std_algo.a4 (-O0 & -O1, {sz} B)")


def test_std_mem() -> None:
    prog = (
        'import "std_mem.a4";\n'
        + COMMON_HARNESS
        + """
u16 pool[64];
Arena arena;

void main(void) {
    u16 *a = 0;
    u16 *b = 0;
    u16 *c = 0;
    u16 mark = 0;
    u16 i = 0;

    // Pre-dirty backing pool so arena_alloc_zero proves zeroing
    i = 0;
    while (i < 64) {
        pool[i] = 0xDEAD;
        i++;
    }

    arena_init(&arena, pool, 64);
    check(arena_used(&arena) == 0 && arena_avail(&arena) == 64, 1);
    check(arena_alloc(&arena, 0) == 0, 2);
    check(arena_alloc_bytes(&arena, 0) == 0, 3);

    a = arena_alloc(&arena, 10);
    check(a == pool && arena_used(&arena) == 10 && arena_avail(&arena) == 54, 4);
    b = arena_alloc_zero(&arena, 8);
    check(b == (pool + 10) && b[0] == 0 && b[7] == 0 && arena_used(&arena) == 18, 5);

    mark = arena_mark(&arena);
    check(mark == 18, 6);
    c = arena_alloc_bytes(&arena, 13); // 7 words
    check(c == (pool + 18) && arena_used(&arena) == 25, 7);

    // OOM must return 0 without mutating watermark
    check(arena_alloc(&arena, 40) == 0, 8);
    check(arena_used(&arena) == 25, 9);

    // Scoped restore reclaims `c`, preserves `a` and `b`
    arena_restore(&arena, mark);
    check(arena_used(&arena) == 18 && arena_avail(&arena) == 46, 10);

    // mem_zero & mem_cmp
    a[0] = 1; a[1] = 2; a[2] = 3;
    b[0] = 1; b[1] = 2; b[2] = 3;
    check(mem_cmp(a, b, 3) == 0, 11);
    b[2] = 4;
    check(mem_cmp(a, b, 3) == 0xFFFF, 12);
    check(mem_cmp(b, a, 3) == 1, 13);
    mem_zero(a, 3);
    check(a[0] == 0 && a[1] == 0 && a[2] == 0, 14);

    arena_reset(&arena);
    check(arena_used(&arena) == 0 && arena_avail(&arena) == 64, 15);
    halt_ok();
}
"""
    )
    for opt in (False, True):
        out, sz, _ = compile_and_run(prog, opt=opt)
        assert out == "PASS", f"std_mem (opt={opt}) failed: {out!r}"
    print(f"[PASS] std_mem.a4 (-O0 & -O1, {sz} B)")


def test_zero_bloat_dce() -> None:
    """Importing ALL 4 std_*.a4 modules while calling only str_len() adds 0 dead code/globals."""
    with_imports = """
import "std_str.a4";
import "std_fmt.a4";
import "std_algo.a4";
import "std_mem.a4";
u16 uart_tx @ 0x000F;
void main(void) {
    u16 n = str_len("hello");
    uart_tx = 48 + n;
    uart_tx = 4;
}
"""
    minimal_inline = """
u16 str_len(u16 *s) {
    u16 n = 0;
    while (getbyte(s, n) != 0) {
        n++;
    }
    return n;
}
u16 uart_tx @ 0x000F;
void main(void) {
    u16 n = str_len("hello");
    uart_tx = 48 + n;
    uart_tx = 4;
}
"""
    _, sz_imp, asm_imp = compile_and_run(with_imports, opt=False)
    _, sz_min, _ = compile_and_run(minimal_inline, opt=False)
    assert sz_imp == sz_min, f"Zero-bloat DCE failed: with 4 std imports={sz_imp}B vs minimal={sz_min}B"
    for dead_sym in (
        "_str_cmp:",
        "_fmt_u16:",
        "_fmt_f16:",
        "_sort_u16:",
        "_crc16:",
        "_rng_next:",
        "_std_rng_state:",
        "_arena_alloc:",
        "; @SEC MULT",
        "; @SEC DIVMOD_CORE",
        "; @SEC _CMP_LT",
    ):
        assert dead_sym not in asm_imp, f"Dead symbol leaked despite V.1 DCE: {dead_sym}"
    print(f"[PASS] Zero-bloat DCE (all 4 std_*.a4 imported: {sz_imp} B == minimal {sz_min} B, 0 dead routines)")


def test_resident_act4c_stdlib() -> None:
    """Compile, assemble, and run a std_*.a4 program natively inside MR4OS with ACT4C.PRG + ASM.PRG."""
    sd_image = Path("/tmp/mr4_sd.img")
    assert sd_image.exists(), f"Missing {sd_image}; run 'make os-build sd-img' first"
    assert (OS_BUILD / "os_main.bin").exists()

    app_src = (
        'import "sys.a4";\n'
        'import "std_str.a4";\n'
        'import "std_algo.a4";\n'
        'import "std_mem.a4";\n'
        "u16 pool[16];\n"
        "Arena ar;\n"
        "void main(void) {\n"
        "    u16 *p = 0;\n"
        "    u16 c = 0;\n"
        "    arena_init(&ar, pool, 16);\n"
        "    p = arena_alloc_zero(&ar, 4);\n"
        "    p[0] = 30; p[1] = 10; p[2] = 40; p[3] = 20;\n"
        "    sort_u16(p, 4);\n"
        '    c = crc16("123456789", 9);\n'
        '    if (str_len("MR4") == 3 && p[0] == 10 && p[3] == 40 && c == 0x29B1) {\n'
        '        sys_puts("STDLIB_RESIDENT_OK\\r\\n");\n'
        "        sys_exit(0);\n"
        "    }\n"
        '    sys_puts("STDLIB_RESIDENT_FAIL\\r\\n");\n'
        "    sys_exit(1);\n"
        "}\n"
    )

    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        sd_root = root / "sd_root"
        # Copy built sd_root so /BIN and /LIB (with STD_*.A4) match production SD image
        subprocess.run(["cp", "-R", str(BUILD_DIR / "sd_root"), str(sd_root)], check=True)
        work = sd_root / "WORK"
        work.mkdir(exist_ok=True)
        (work / "STDTEST.A4").write_text(app_src, encoding="ascii")

        img = root / "stdlib_res.img"
        subprocess.run(
            [sys.executable, str(TOOLS_DIR / "mksdimage.py"), str(sd_root), "-o", str(img), "--size-mb", "16", "--spc", "1"],
            check=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )

        sim = mr4sim.MicroRISC4Sim(core_id=0)
        sim.sd_card = mr4sim.SpiSdCard(img.read_bytes())
        sim.load_binary(str(OS_BUILD / "os_main.bin"))
        sim.load_symbols(str(OS_BUILD / "os_main.lst"))
        sim.pc = 0x0100
        uart_out, bad_writes = test_os.attach_uart_and_watch(sim)

        worker = mr4sim.MicroRISC4Sim(core_id=1)
        worker.load_binary(str(BUILD_DIR / "worker_stub.bin"))
        worker.pc = 0x0100
        worker._poll_stdin = lambda: None
        mr4sim.connect_os_worker(sim, worker)
        assert test_os.run_until_prompt(sim, uart_out, 2_000_000, worker=worker), "OS boot timed out"

        def run_cmd(cmd: str, max_steps: int = 600_000_000) -> str:
            start = len(uart_out)
            for ch in cmd + "\r":
                sim.rx_queue.append(ord(ch))
            ok = test_os.run_until_prompt(sim, uart_out, max_steps, worker=worker)
            out = "".join(uart_out[start:])
            assert ok, f"{cmd} timed out; out={out!r}"
            return out

        out_c = run_cmd("! ACT4C.PRG STDTEST.A4 STDTEST.ASM")
        assert "act4c: wrote" in out_c, out_c
        asm_text = test_os.read_fat32_file(sim.sd_card.image, "WORK/STDTEST.ASM").decode("ascii")
        # Verify resident ACT4C.PRG pruned unreferenced library functions & _std_rng_state!
        for dead in ("_str_find:", "_str_icmp:", "_rng_next:", "_std_rng_state:", "_mem_cmp:", "_sys_opendir:"):
            assert dead not in asm_text, f"Resident ACT4C.PRG failed to prune {dead}"

        out_a = run_cmd("! ASM.PRG STDTEST.ASM STDTEST.PRG")
        assert "asm: wrote STDTEST.PRG" in out_a, out_a

        out_r = run_cmd("! STDTEST.PRG")
        assert "STDLIB_RESIDENT_OK" in out_r, out_r
        assert not bad_writes, f"Bad low-memory writes: {bad_writes}"
    print("[PASS] Resident ACT4C.PRG + ASM.PRG std_*.a4 compile, DCE & execution")


def main() -> int:
    print("==> Running Phase 5 Track V.2 ACT4 Standard Library Suite...")
    test_std_str()
    test_std_fmt()
    test_std_algo()
    test_std_mem()
    test_zero_bloat_dce()
    test_resident_act4c_stdlib()
    print("\n=== ALL 6/6 TRACK V.2 (ACT4 STANDARD LIBRARY) TESTS PASSED ===")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
