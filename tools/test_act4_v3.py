#!/usr/bin/env python3
"""
Phase 5 Track V.3: ACT4 Language Ergonomics (Host + Resident Parity) Suite
==========================================================================
Verifies:
  1. `for (init; cond; step)` loops (optional clauses, `continue` runs step, `break`, nesting)
  2. `switch (expr)` with NO automatic fallthrough, explicit `continue;` fallthrough,
     `break;` early exit, comma-separated `case K1, K2:`, braced/bare arms, `default:`,
     nested `switch` & `switch`-in-`for` / `for`-in-`switch`
  3. `enum` (anonymous & named types, auto-increment, explicit values, trailing comma)
  4. `type Alias = Target;` (primitive, pointer, struct, chained aliases, `sizeof`)
  5. `const` ROM lookup tables (`const u16 LUT[N] = { ... };` -> .rodata / 0 BSS, DCE pruned)
  6. Short-circuit `&&` / `||` side-effect guarantees at -O0, -O1, and resident
  7. Sharper diagnostics (const write, duplicate case, case-after-default, arity mismatch,
     break/continue outside loop/switch)
  8. Full on-board resident `ACT4C.PRG` + `ASM.PRG` compile & execution parity in MR4OS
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


def compile_host(src_code: str, opt: bool = False) -> tuple[int, str, str, str]:
    with tempfile.TemporaryDirectory() as td:
        a4 = Path(td) / "prog.a4"
        asm = Path(td) / "prog.asm"
        a4.write_text(src_code, encoding="utf-8")
        cmd = [sys.executable, str(TOOLS_DIR / "act4c.py"), str(a4), "-o", str(asm), "-I", str(LIB_DIR)]
        if not opt:
            cmd.append("--no-opt")
        res = subprocess.run(cmd, capture_output=True, text=True, check=False)
        asm_text = asm.read_text(encoding="utf-8") if res.returncode == 0 and asm.exists() else ""
        return res.returncode, res.stdout, res.stderr, asm_text


def compile_and_run(src_code: str, opt: bool = False, max_steps: int = 2_000_000) -> tuple[str, str]:
    with tempfile.TemporaryDirectory() as td:
        td_path = Path(td)
        a4 = td_path / "prog.a4"
        asm = td_path / "prog.asm"
        bin_f = td_path / "prog.bin"
        a4.write_text(src_code, encoding="utf-8")
        cmd = [sys.executable, str(TOOLS_DIR / "act4c.py"), str(a4), "-o", str(asm), "-I", str(LIB_DIR)]
        if not opt:
            cmd.append("--no-opt")
        c = subprocess.run(cmd, capture_output=True, text=True, check=False)
        assert c.returncode == 0, f"act4c.py (opt={opt}) failed:\n{c.stderr}\n{c.stdout}"

        a = subprocess.run(
            [sys.executable, str(TOOLS_DIR / "mr4asm.py"), "-I", str(LIB_DIR), str(asm), "-o", str(bin_f)],
            capture_output=True,
            text=True,
            check=False,
        )
        assert a.returncode == 0, f"mr4asm.py (opt={opt}) failed:\n{a.stderr}\n{a.stdout}"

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
        assert sim.halted, f"Did not halt (opt={opt}); out={''.join(uart_out)!r}"
        return "".join(uart_out), asm.read_text(encoding="utf-8")


HARNESS = """
void putc_hw(u16 ch) {
    u16 *tx = 0x000F;
    *tx = ch;
}
void halt_ok(void) {
    putc_hw('P'); putc_hw('A'); putc_hw('S'); putc_hw('S');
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


V3_FEATURE_BODY = """
enum { E_ZERO, E_ONE, E_TEN = 10, E_ELEVEN, };
enum Mode { M_IDLE = 1, M_RUN, M_DONE = 9 };

type Word = u16;
type WordPtr = u16*;
type Pair {
    Word x;
    Word y;
};
type Vec2 = Pair;
type Word2 = Word;

const u16 SQUARES[5] = { 0, 1, 4, 9, 16 };
const u16 LUT[] = { 10, 20, 30 };
const u16 PAD_LUT[4] = { 7 };
const u16 DEAD_LUT[8] = { 99, 98, 97, 96, 95, 94, 93, 92 };

u16 sc_hits = 0;

u16 bump_and_ret(u16 v) {
    sc_hits++;
    return v;
}

Word eval_switch(Word x) {
    Word acc = 0;
    switch (x) {
        case 1:
            acc = 10;
            // NO automatic fallthrough -> returns 10!
        case 2:
            acc += 20;
            continue; // Explicit fallthrough into case 3 body!
        case 3:
            acc += 3;
        case 4:
            acc = 40;
            if (x == 4) {
                break; // Early exit before acc += 99
            }
            acc += 99;
        case 10, 11, 12: {
            acc = 100 + x;
        }
        case 20:
            acc = 200;
            continue; // Explicit fallthrough into default!
        default:
            acc += 5;
    }
    return acc;
}

Word nested_switch_and_for(Word outer) {
    Word total = 0;
    Word i = 0;
    switch (outer) {
        case M_IDLE:
            for (i = 0; i < 6; i++) {
                if ((i & 1) != 0) {
                    continue; // Continues inner `for`, NOT outer `switch`!
                }
                if (i == 4) {
                    break; // Breaks inner `for`, NOT outer `switch`!
                }
                total += i; // 0 + 2 = 2
            }
            total += 100; // Must still run after inner `for` break!
        case M_RUN:
            switch (outer + 1) {
                case 3:
                    total = 77;
                    continue;
                default:
                    total += 1; // 78
            }
        default:
            total = 999;
    }
    return total;
}
"""


def test_host_v3_semantics_and_rodata() -> None:
    prog = (
        HARNESS
        + V3_FEATURE_BODY
        + """
Vec2 v;
Word2 wval = 0;

void main(void) {
    Word i = 0;
    Word j = 0;
    Word sum = 0;
    WordPtr wp = &wval;
    Mode m = M_RUN;

    // 1. enum values & named enum type
    check(E_ZERO == 0 && E_ONE == 1 && E_TEN == 10 && E_ELEVEN == 11, 1);
    check(M_IDLE == 1 && M_RUN == 2 && M_DONE == 9 && m == 2, 2);

    // 2. type Alias = Target; + sizeof
    *wp = 55;
    v.x = wval;
    v.y = 66;
    check(v.x == 55 && v.y == 66 && sizeof(Vec2) == 2 && sizeof(Word2) == 1, 3);

    // 3. const ROM lookup tables
    check(SQUARES[0] == 0 && SQUARES[3] == 9 && SQUARES[4] == 16, 4);
    check(LUT[0] == 10 && LUT[2] == 30, 5);
    check(PAD_LUT[0] == 7 && PAD_LUT[1] == 0 && PAD_LUT[3] == 0, 6);

    // 4. for loops: standard, continue-runs-step, break, optional clauses, nested
    sum = 0;
    for (i = 0; i < 10; i++) {
        if ((i & 1) != 0) {
            continue;
        }
        sum += i; // 0+2+4+6+8 = 20
    }
    check(sum == 20 && i == 10, 7);

    sum = 0;
    for (i = 0; ; i++) {
        if (i == 5) {
            break;
        }
        sum += i; // 0+1+2+3+4 = 10
    }
    check(sum == 10 && i == 5, 8);

    // Nested for loops
    sum = 0;
    for (i = 1; i <= 3; i++) {
        for (j = 1; j <= 4; j++) {
            if (j == 3) {
                break;
            }
            sum += i * j; // (1+2) + (2+4) + (3+6) = 18
        }
    }
    check(sum == 18, 9);

    // 5. switch semantics: NO auto-fallthrough, `continue` fallthrough, `break`, comma cases, default
    check(eval_switch(1) == 10, 10);
    check(eval_switch(2) == 23, 11);   // 20 + continue -> +3
    check(eval_switch(3) == 3, 12);    // does NOT fall through into case 4
    check(eval_switch(4) == 40, 13);   // early break skips +99
    check(eval_switch(10) == 110, 14);
    check(eval_switch(12) == 112, 15);
    check(eval_switch(20) == 205, 16); // 200 + continue -> default (+5)
    check(eval_switch(99) == 5, 17);   // unmatched -> default

    // 6. Nested switch + for-in-switch + switch-in-for
    check(nested_switch_and_for(M_IDLE) == 102, 18);
    check(nested_switch_and_for(M_RUN) == 78, 19);
    check(nested_switch_and_for(M_DONE) == 999, 20);

    sum = 0;
    for (i = 0; i < 4; i++) {
        switch (i) {
            case 1:
                break; // exits switch only, NOT outer for!
            case 2:
                sum += 20;
            default:
                sum += 1;
        }
    }
    check(sum == 22, 21); // i=0:+1, i=1:0, i=2:+20, i=3:+1 -> 22

    // 7. Strict short-circuit && and ||
    sc_hits = 0;
    if (0 && bump_and_ret(1)) { check(0, 22); }
    check(sc_hits == 0, 23);
    if (1 || bump_and_ret(0)) { sum = 1; } else { check(0, 24); }
    check(sc_hits == 0, 25);
    if (1 && bump_and_ret(1)) { sum = 2; }
    check(sc_hits == 1, 26);
    if (0 || bump_and_ret(1)) { sum = 3; }
    check(sc_hits == 2, 27);

    halt_ok();
}
"""
    )
    for opt in (False, True):
        out, asm = compile_and_run(prog, opt=opt)
        assert out == "PASS", f"Host V.3 (opt={opt}) failed: {out!r}"
        # Verify const arrays live BEFORE _act4_bss_start (0 BSS) and DEAD_LUT is pruned!
        bss_idx = asm.index("_act4_bss_start:")
        for tbl in ("_SQUARES:", "_LUT:", "_PAD_LUT:"):
            assert tbl in asm, f"Missing {tbl}"
            assert asm.index(tbl) < bss_idx, f"const array {tbl} placed in BSS instead of .rodata!"
        assert "_DEAD_LUT:" not in asm, "Unused const array DEAD_LUT was not pruned by V.1 DCE!"
        assert "_act4_sw_0:" in asm and "_act4_sw_1:" in asm
    print("[PASS] Host V.3 semantics, const ROM placement & short-circuit (-O0 & -O1)")


def test_host_v3_diagnostics() -> None:
    cases = [
        (
            "const array write",
            "const u16 LUT[2] = {1, 2};\nvoid main(void) { LUT[0] = 5; }\n",
            "Cannot modify const",
        ),
        (
            "const array inc",
            "const u16 LUT[2] = {1, 2};\nvoid main(void) { LUT[0]++; }\n",
            "Cannot modify const",
        ),
        (
            "duplicate switch case",
            "void main(void) { u16 x = 1; switch (x) { case 1: x = 2; case 1: x = 3; } }\n",
            "Duplicate case value",
        ),
        (
            "case after default",
            "void main(void) { u16 x = 1; switch (x) { default: x = 2; case 1: x = 3; } }\n",
            "default arm must be last",
        ),
        (
            "break outside loop/switch",
            "void main(void) { break; }\n",
            "outside of loop or switch",
        ),
        (
            "arity mismatch",
            "u16 add(u16 a, u16 b) { return a + b; }\nvoid main(void) { u16 r = add(1); }\n",
            "expects 2 argument(s), got 1",
        ),
    ]
    for label, src, expected in cases:
        rc, _, err, _ = compile_host(src, opt=True)
        assert rc != 0, f"Diagnostic case '{label}' unexpectedly succeeded!"
        assert expected in err, f"Diagnostic case '{label}': expected {expected!r} in {err!r}"
    print(f"[PASS] Host V.3 diagnostics ({len(cases)}/{len(cases)} rejected cleanly)")


def test_resident_v3_parity() -> None:
    """Compile, assemble, and run ALL V.3 features natively inside MR4OS with ACT4C.PRG + ASM.PRG."""
    sd_image = Path("/tmp/mr4_sd.img")
    assert sd_image.exists() and (OS_BUILD / "os_main.bin").exists()

    app_src = (
        'import "sys.a4";\n'
        + V3_FEATURE_BODY
        + """
Vec2 v;
Word2 wval = 0;

void main(void) {
    Word i = 0;
    Word j = 0;
    Word sum = 0;
    WordPtr wp = &wval;
    Mode m = M_RUN;
    u16 ok = 1;

    if (E_ZERO != 0 || E_ONE != 1 || E_TEN != 10 || E_ELEVEN != 11) { ok = 0; }
    if (M_IDLE != 1 || M_RUN != 2 || M_DONE != 9 || m != 2) { ok = 0; }
    *wp = 55; v.x = wval; v.y = 66;
    if (v.x != 55 || v.y != 66 || sizeof(Vec2) != 2 || sizeof(Word2) != 1) { ok = 0; }
    if (SQUARES[0] != 0 || SQUARES[4] != 16 || LUT[2] != 30 || PAD_LUT[0] != 7 || PAD_LUT[3] != 0) { ok = 0; }

    sum = 0;
    for (i = 0; i < 10; i++) {
        if ((i & 1) != 0) { continue; }
        sum += i;
    }
    if (sum != 20 || i != 10) { ok = 0; }

    sum = 0;
    for (i = 0; ; i++) {
        if (i == 5) { break; }
        sum += i;
    }
    if (sum != 10 || i != 5) { ok = 0; }

    sum = 0;
    for (i = 1; i <= 3; i++) {
        for (j = 1; j <= 4; j++) {
            if (j == 3) { break; }
            sum += i * j;
        }
    }
    if (sum != 18) { ok = 0; }

    if (eval_switch(1) != 10 || eval_switch(2) != 23 || eval_switch(3) != 3) { ok = 0; }
    if (eval_switch(4) != 40 || eval_switch(10) != 110 || eval_switch(12) != 112) { ok = 0; }
    if (eval_switch(20) != 205 || eval_switch(99) != 5) { ok = 0; }
    if (nested_switch_and_for(M_IDLE) != 102 || nested_switch_and_for(M_RUN) != 78 || nested_switch_and_for(M_DONE) != 999) { ok = 0; }

    sum = 0;
    for (i = 0; i < 4; i++) {
        switch (i) {
            case 1: break;
            case 2: sum += 20;
            default: sum += 1;
        }
    }
    if (sum != 22) { ok = 0; }

    sc_hits = 0;
    if (0 && bump_and_ret(1)) { ok = 0; }
    if (sc_hits != 0) { ok = 0; }
    if (1 || bump_and_ret(0)) { sum = 1; } else { ok = 0; }
    if (sc_hits != 0) { ok = 0; }
    if (1 && bump_and_ret(1)) { sum = 2; }
    if (sc_hits != 1) { ok = 0; }

    if (ok != 0) {
        sys_puts("V3_RESIDENT_OK\\r\\n");
        sys_exit(0);
    }
    sys_puts("V3_RESIDENT_FAIL\\r\\n");
    sys_exit(1);
}
"""
    )

    bad_const = "const u16 T[2] = {1, 2};\nvoid main(void) { T[0] = 3; }\n"
    bad_dup = "void main(void) { u16 x = 1; switch (x) { case 2: x = 3; case 2: x = 4; } }\n"

    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        sd_root = root / "sd_root"
        subprocess.run(["cp", "-R", str(BUILD_DIR / "sd_root"), str(sd_root)], check=True)
        work = sd_root / "WORK"
        work.mkdir(exist_ok=True)
        (work / "V3APP.A4").write_text(app_src, encoding="ascii")
        (work / "BADCST.A4").write_text(bad_const, encoding="ascii")
        (work / "BADDUP.A4").write_text(bad_dup, encoding="ascii")

        img = root / "v3_res.img"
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

        def run_cmd(cmd: str, max_steps: int = 1_500_000_000) -> str:
            start = len(uart_out)
            for ch in cmd + "\r":
                sim.rx_queue.append(ord(ch))
            ok = test_os.run_until_prompt(sim, uart_out, max_steps, worker=worker)
            out = "".join(uart_out[start:])
            assert ok, f"{cmd} timed out; out={out!r}"
            return out

        out_c = run_cmd("! ACT4C.PRG V3APP.A4 V3APP.ASM")
        assert "act4c: wrote" in out_c, out_c
        asm_text = test_os.read_fat32_file(sim.sd_card.image, "WORK/V3APP.ASM").decode("ascii")
        bss_idx = asm_text.index("_act4_bss_start:")
        for tbl in ("_SQUARES:", "_LUT:", "_PAD_LUT:"):
            assert tbl in asm_text and asm_text.index(tbl) < bss_idx, f"Resident {tbl} not in .rodata!"
        assert "_DEAD_LUT:" not in asm_text, "Resident ACT4C.PRG failed to prune DEAD_LUT!"

        out_a = run_cmd("! ASM.PRG V3APP.ASM V3APP.PRG")
        assert "asm: wrote V3APP.PRG" in out_a, out_a

        out_r = run_cmd("! V3APP.PRG")
        assert "V3_RESIDENT_OK" in out_r, out_r

        # Resident diagnostics
        out_bad1 = run_cmd("! ACT4C.PRG BADCST.A4 BADCST.ASM")
        assert "cannot modify const" in out_bad1, out_bad1
        out_bad2 = run_cmd("! ACT4C.PRG BADDUP.A4 BADDUP.ASM")
        assert "duplicate case value" in out_bad2, out_bad2
        assert not bad_writes, f"Bad low-memory writes: {bad_writes}"
    print("[PASS] Resident ACT4C.PRG + ASM.PRG full Track V.3 compile, DCE, diagnostics & execution")


def test_host_v4_conditional_imports() -> None:
    """Verify V.4 `import[COND]` / `import[!COND]` and `-D NAME[=VAL]` on host act4c.py."""
    with tempfile.TemporaryDirectory() as td:
        d = Path(td)
        (d / "norm_sh.a4").write_text("u16 shell_tag(void) { return 'N'; }\n", encoding="utf-8")
        (d / "alt_sh.a4").write_text("u16 shell_tag(void) { return 'X'; }\n", encoding="utf-8")

        def run_case(src: str, extra_flags: list[str], expect_out: str) -> None:
            a4 = d / "main.a4"
            asm = d / "main.asm"
            bin_f = d / "main.bin"
            a4.write_text(HARNESS + src, encoding="utf-8")
            c = subprocess.run(
                [sys.executable, str(TOOLS_DIR / "act4c.py"), str(a4), "-o", str(asm), "-I", str(LIB_DIR), *extra_flags],
                capture_output=True, text=True, check=False,
            )
            assert c.returncode == 0, f"V.4 host compile failed ({extra_flags}):\n{c.stderr}"
            a = subprocess.run(
                [sys.executable, str(TOOLS_DIR / "mr4asm.py"), "-I", str(LIB_DIR), str(asm), "-o", str(bin_f)],
                capture_output=True, text=True, check=False,
            )
            assert a.returncode == 0, f"V.4 host asm failed:\n{a.stderr}"
            sim = mr4sim.MicroRISC4Sim(core_id=0)
            sim.load_binary(str(bin_f))
            sim.pc = 0x0100
            out_chars: list[str] = []
            orig_w = sim.write_mem
            def hook_w(addr: int, val: int) -> None:
                if addr == 0x000F:
                    b = val & 0xFF
                    if b == 4:
                        sim.halted = True
                    else:
                        out_chars.append(chr(b))
                    return
                orig_w(addr, val)
            sim.write_mem = hook_w
            sim._poll_stdin = lambda: None
            for _ in range(500_000):
                if sim.halted:
                    break
                sim.step()
            assert sim.halted and "".join(out_chars) == expect_out, (
                f"Expected {expect_out!r}, got {''.join(out_chars)!r} (flags={extra_flags})"
            )

        cond_src = (
            'import[NORMAL_SHELL] "norm_sh.a4";\n'
            'import[!NORMAL_SHELL] "alt_sh.a4";\n'
            'import[NEVER_EXIST] "does_not_exist.a4";\n'
            "void main(void) {\n"
            "    putc_hw(shell_tag());\n"
            "    putc_hw(4);\n"
            "}\n"
        )
        # 1. Undefined -> alt_sh.a4 ('X'), does_not_exist.a4 skipped cleanly
        run_case(cond_src, [], "X")
        # 2. -D NORMAL_SHELL=0 -> alt_sh.a4 ('X')
        run_case(cond_src, ["-D", "NORMAL_SHELL=0"], "X")
        # 3. -D NORMAL_SHELL -> defaults to 1 -> norm_sh.a4 ('N')
        run_case(cond_src, ["-D", "NORMAL_SHELL"], "N")
        # 4. -D NORMAL_SHELL=2 -> non-zero + usable in expressions
        val_src = (
            'import[NORMAL_SHELL] "norm_sh.a4";\n'
            'import[!NORMAL_SHELL] "alt_sh.a4";\n'
            "void main(void) {\n"
            "    putc_hw(shell_tag());\n"
            "    putc_hw(48 + NORMAL_SHELL);\n"
            "    putc_hw(4);\n"
            "}\n"
        )
        run_case(val_src, ["-DNORMAL_SHELL=3"], "N3")
        # 5. In-file `const u16 NORMAL_SHELL = 1;` drives conditional import with no -D
        const_src = "const u16 NORMAL_SHELL = 1;\n" + cond_src
        run_case(const_src, [], "N")
    print("[PASS] Host V.4 conditional imports (import[COND] / import[!COND] + -D NAME[=VAL])")


def test_resident_v4_conditional_imports() -> None:
    """Verify V.4 `import[COND]` / `import[!COND]` and `-D` on resident ACT4C.PRG in MR4OS."""
    sd_image = Path("/tmp/mr4_sd.img")
    assert sd_image.exists() and (OS_BUILD / "os_main.bin").exists()

    cond_src = (
        'import "sys.a4";\n'
        'import[NORMAL_SHELL] "NORMSH.A4";\n'
        'import[!NORMAL_SHELL] "ALTSH.A4";\n'
        'import[MISSING_FLAG] "NOFILE.A4";\n'
        "void main(void) {\n"
        "    sys_putc(shell_tag());\n"
        "    sys_putc(10);\n"
        "    sys_exit(0);\n"
        "}\n"
    )
    const_src = "const u16 NORMAL_SHELL = 1;\n" + cond_src

    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        sd_root = root / "sd_root"
        subprocess.run(["cp", "-R", str(BUILD_DIR / "sd_root"), str(sd_root)], check=True)
        work = sd_root / "WORK"
        work.mkdir(exist_ok=True)
        (work / "NORMSH.A4").write_text("u16 shell_tag(void) { return 'N'; }\n", encoding="ascii")
        (work / "ALTSH.A4").write_text("u16 shell_tag(void) { return 'X'; }\n", encoding="ascii")
        (work / "COND.A4").write_text(cond_src, encoding="ascii")
        (work / "CONSTI.A4").write_text(const_src, encoding="ascii")

        img = root / "v4_res.img"
        subprocess.run(
            [sys.executable, str(TOOLS_DIR / "mksdimage.py"), str(sd_root), "-o", str(img), "--size-mb", "16", "--spc", "1"],
            check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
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

        def run_cmd(cmd: str, max_steps: int = 300_000_000) -> str:
            start = len(uart_out)
            for ch in cmd + "\r":
                sim.rx_queue.append(ord(ch))
            ok = test_os.run_until_prompt(sim, uart_out, max_steps, worker=worker)
            out = "".join(uart_out[start:])
            assert ok, f"{cmd} timed out; out={out!r}"
            return out

        # 1. Undefined NORMAL_SHELL -> ALTSH.A4 ('X')
        out = run_cmd("! ACT4C.PRG COND.A4 C1.ASM")
        assert "act4c: wrote" in out, out
        out = run_cmd("! ASM.PRG C1.ASM C1.PRG")
        assert "asm: wrote C1.PRG" in out, out
        out = run_cmd("! C1.PRG")
        assert "\nX\n" in out or "\r\nX\n" in out, out

        # 2. -D NORMAL_SHELL -> NORMSH.A4 ('N')
        out = run_cmd("! ACT4C.PRG COND.A4 C2.ASM -D NORMAL_SHELL")
        assert "act4c: wrote" in out, out
        out = run_cmd("! ASM.PRG C2.ASM C2.PRG")
        assert "asm: wrote C2.PRG" in out, out
        out = run_cmd("! C2.PRG")
        assert "\nN\n" in out or "\r\nN\n" in out, out

        # 3. In-file `const u16 NORMAL_SHELL = 1;` -> NORMSH.A4 ('N')
        out = run_cmd("! ACT4C.PRG CONSTI.A4 C3.ASM")
        assert "act4c: wrote" in out, out
        out = run_cmd("! ASM.PRG C3.ASM C3.PRG")
        assert "asm: wrote C3.PRG" in out, out
        out = run_cmd("! C3.PRG")
        assert "\nN\n" in out or "\r\nN\n" in out, out
        assert not bad_writes, f"Bad low-memory writes: {bad_writes}"
    print("[PASS] Resident ACT4C.PRG + ASM.PRG V.4 conditional imports (undef, -D, in-file const)")


def main() -> int:
    print("==> Running Phase 5 Track V.3 + V.4 ACT4 Language Ergonomics & Conditional Import Suite...")
    test_host_v3_semantics_and_rodata()
    test_host_v3_diagnostics()
    test_resident_v3_parity()
    test_host_v4_conditional_imports()
    test_resident_v4_conditional_imports()
    print("\n=== ALL 5/5 TRACK V.3 + V.4 TESTS PASSED ===")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
