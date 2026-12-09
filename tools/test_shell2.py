#!/usr/bin/env python3
"""
tools/test_shell2.py - Automated regression test suite for Track T
(MR4OS Shell 2.0: Per-PID Stdio, Concurrent Multi-Core Pipes, Redirection,
Variables, Expressions & Control Flow).
"""

from __future__ import annotations

import argparse
import shutil
import subprocess
import sys
import tempfile
import traceback
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
TOOLS_DIR = REPO_ROOT / "tools"
LIB_DIR = REPO_ROOT / "lib"
BUILD_DIR = REPO_ROOT / "build"
OS_BUILD = BUILD_DIR / "os"

sys.path.insert(0, str(TOOLS_DIR))
import mr4sim  # noqa: E402
import thinsrv_proto as tp  # noqa: E402
from test_thinsrv import ThinServerSimHarness  # noqa: E402


def compile_prg(src_code: str, out_prg: Path) -> None:
    src_path = out_prg.with_suffix(".a4")
    asm_path = out_prg.with_suffix(".asm")
    src_path.write_text(src_code, encoding="utf-8")
    subprocess.run(
        [
            sys.executable,
            str(TOOLS_DIR / "act4c.py"),
            str(src_path),
            "-o",
            str(asm_path),
            "-I",
            str(LIB_DIR),
            "--org",
            "0x0400",
            "--nopreamble",
        ],
        check=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    subprocess.run(
        [
            sys.executable,
            str(TOOLS_DIR / "mr4asm.py"),
            "-I",
            str(LIB_DIR),
            "--sparsebin",
            str(asm_path),
            "-o",
            str(out_prg),
        ],
        check=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )


def assert_no_pipe_leaks(h: ThinServerSimHarness, pipe_max: int = 4) -> None:
    rd_addr = h.sim.sym_to_addr["_pipe_rd_open"]
    wr_addr = h.sim.sym_to_addr["_pipe_wr_open"]
    for i in range(pipe_max):
        assert h.sim.mem[rd_addr + i] == 0, f"Leaked pipe_rd_open[{i}]"
        assert h.sim.mem[wr_addr + i] == 0, f"Leaked pipe_wr_open[{i}]"


# ------------------------------------------------------------------------------
# Test T.1a: Per-PID File Stdin/Stdout Redirection via SYS_DUP2 + Pipe-Ready CAT
# ------------------------------------------------------------------------------
def test_t1_file_stdio_dup2() -> None:
    kernel = OS_BUILD / "os_main_thin.bin"
    assert kernel.exists()

    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        (root / "BIN").mkdir()
        (root / "WORK").mkdir()
        shutil.copy(OS_BUILD / "cat.prg", root / "BIN" / "CAT.PRG")
        (root / "WORK" / "IN.TXT").write_text("alpha\nbeta\ngamma\n", encoding="utf-8")

        # Launcher spawns CAT.PRG with stdin=IN.TXT, stdout=OUT.TXT via SYS_DUP2
        launcher_src = """
import "sys.a4";

void wait_pid_done(u16 pid) {
    ProcEntry pe;
    while (true) {
        if (sys_ps(pid, &pe) != 0 || pe.state == 0) {
            return;
        }
    }
}

void main(void) {
    u16 f_in  = 0;
    u16 f_out = 0;
    u16 pid   = 0;

    if (sys_open("IN.TXT", O_RDONLY, &f_in) != 0) {
        sys_puts("ERR_OPEN_IN\\r\\n");
        sys_exit(1);
    }
    if (sys_open("OUT.TXT", O_WRONLY, &f_out) != 0) {
        sys_puts("ERR_OPEN_OUT\\r\\n");
        sys_exit(2);
    }
    sys_dup2(f_in, DUP2_SPAWN_IN);
    sys_dup2(f_out, DUP2_SPAWN_OUT);
    if (sys_spawn("/BIN/CAT.PRG", &pid) != 0) {
        sys_puts("ERR_SPAWN\\r\\n");
        sys_exit(3);
    }
    wait_pid_done(pid);

    // Append second pass with O_APPEND
    if (sys_open("IN.TXT", O_RDONLY, &f_in) != 0) { sys_exit(4); }
    if (sys_open("OUT.TXT", O_APPEND, &f_out) != 0) { sys_exit(5); }
    sys_dup2(f_in, DUP2_SPAWN_IN);
    sys_dup2(f_out, DUP2_SPAWN_OUT);
    if (sys_spawn("/BIN/CAT.PRG", &pid) != 0) { sys_exit(6); }
    wait_pid_done(pid);

    sys_puts("T1_FILE_STDIO_OK\\r\\n");
    sys_exit(0);
}
"""
        compile_prg(launcher_src, root / "BIN" / "T1FILE.PRG")

        h = ThinServerSimHarness(kernel, root, sd_image=None, workers=3)
        try:
            h.step_until("mr4:/WORK> ")
            out = h.run_cmd("!T1FILE", expect_prompt="mr4:/WORK> ", max_steps=16_000_000)
            assert "T1_FILE_STDIO_OK" in out, f"Unexpected T1FILE output:\n{out}"
            got = (root / "WORK" / "OUT.TXT").read_text(encoding="utf-8")
            expected = "alpha\nbeta\ngamma\n" * 2
            assert got == expected, f"OUT.TXT mismatch: {got!r} != {expected!r}"
            assert_no_pipe_leaks(h, pipe_max=2)
            assert not h.bad_writes
        finally:
            h.close()


# ------------------------------------------------------------------------------
# Test T.1b: Concurrent 3-Core Multi-Stage Kernel Ring-Buffer Pipeline
#   Core 1 (PROD) --[64B pipe 0]--> Core 2 (UPPER) --[64B pipe 1]--> Core 3 (COUNT)
#   Streams 240 bytes (>3.7x pipe capacity) testing ERR_BUSY backpressure & EOF!
# ------------------------------------------------------------------------------
def test_t1_concurrent_3core_pipe() -> None:
    kernel = OS_BUILD / "os_main.bin"
    assert kernel.exists()

    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        (root / "BIN").mkdir()
        (root / "WORK").mkdir()

        prod_src = """
import "sys.a4";
void main(void) {
    u16 i = 0;
    // Emit 12 lines x 20 bytes = 240 bytes (> 3.7x 64-byte pipe buffer!)
    while (i < 12) {
        sys_puts("hello micro risc4!\\n\\n");
        i++;
    }
    sys_exit(0);
}
"""
        upper_src = """
import "sys.a4";
void main(void) {
    u16 ch = 0;
    while (sys_getchar(&ch) == 0) {
        if (ch >= 97 && ch <= 122) {
            ch = ch - 32;
        }
        sys_putc(ch);
    }
    sys_exit(0);
}
"""
        count_src = """
import "sys.a4";
void put_dec(u16 v) {
    u16 d[5];
    u16 n = 0;
    if (v == 0) { sys_putc(48); return; }
    while (v > 0) { d[n] = (v % 10) + 48; v = v / 10; n++; }
    while (n > 0) { n--; sys_putc(d[n]); }
}
void main(void) {
    u16 ch    = 0;
    u16 total = 0;
    u16 lines = 0;
    u16 first = 0;
    u16 last  = 0;
    while (sys_getchar(&ch) == 0) {
        if (total == 0) {
            first = ch;
        }
        last = ch;
        if (ch == 10) {
            lines++;
        }
        total++;
    }
    sys_puts("PIPE3_OK:BYTES=");
    put_dec(total);
    sys_puts(":LINES=");
    put_dec(lines);
    sys_puts(":FIRST=");
    sys_putc(first);
    sys_puts("\\r\\n");
    sys_exit(0);
}
"""
        # Core 1 spawns Core 2 (PROD), Core 3 (UPPER), Core 4 (COUNT) in parallel!
        driver_src = """
import "sys.a4";
void wait_pid(u16 pid) {
    ProcEntry pe;
    while (true) {
        if (sys_ps(pid, &pe) != 0 || pe.state == 0) {
            return;
        }
    }
}
void main(void) {
    u16 r0 = 0; u16 w0 = 0;
    u16 r1 = 0; u16 w1 = 0;
    u16 p1 = 0; u16 p2 = 0; u16 p3 = 0;

    if (sys_pipe(&r0, &w0) != 0) { sys_puts("ERR_P0\\r\\n"); sys_exit(1); }
    if (sys_pipe(&r1, &w1) != 0) { sys_puts("ERR_P1\\r\\n"); sys_exit(2); }

    // Stage 0: PROD (stdout -> w0)
    sys_dup2(STDIO_CON, DUP2_SPAWN_IN);
    sys_dup2(w0, DUP2_SPAWN_OUT);
    if (sys_spawn("/BIN/PROD.PRG", &p1) != 0) { sys_puts("ERR_S1\\r\\n"); sys_exit(3); }

    // Stage 1: UPPER (stdin <- r0, stdout -> w1)
    sys_dup2(r0, DUP2_SPAWN_IN);
    sys_dup2(w1, DUP2_SPAWN_OUT);
    if (sys_spawn("/BIN/UPPER.PRG", &p2) != 0) { sys_puts("ERR_S2\\r\\n"); sys_exit(4); }

    // Stage 2: COUNT (stdin <- r1, stdout -> console)
    sys_dup2(r1, DUP2_SPAWN_IN);
    sys_dup2(STDIO_CON, DUP2_SPAWN_OUT);
    if (sys_spawn("/BIN/COUNT.PRG", &p3) != 0) { sys_puts("ERR_S3\\r\\n"); sys_exit(5); }

    wait_pid(p1);
    wait_pid(p2);
    wait_pid(p3);
    sys_exit(0);
}
"""
        compile_prg(prod_src, root / "BIN" / "PROD.PRG")
        compile_prg(upper_src, root / "BIN" / "UPPER.PRG")
        compile_prg(count_src, root / "BIN" / "COUNT.PRG")
        compile_prg(driver_src, root / "BIN" / "T1PIPE.PRG")

        # 5 cores total: Core 0 = OS, Core 1 = T1PIPE, Cores 2..4 = PROD | UPPER | COUNT!
        h = ThinServerSimHarness(kernel, root, sd_image=None, workers=4)
        try:
            h.step_until("mr4:/> ")
            out = h.run_cmd("thinsrv connect", expect_prompt="mr4:/> ")
            assert "ThinServer connected" in out
            out = h.run_cmd("!T1PIPE", expect_prompt="mr4:/> ", max_steps=20_000_000)
            assert "PIPE3_OK:BYTES=240:LINES=24:FIRST=H" in out, f"Unexpected 3-core pipe output:\n{out}"
            assert_no_pipe_leaks(h, pipe_max=4)
            assert not h.bad_writes
        finally:
            h.close()


# ------------------------------------------------------------------------------
# Test T.1c: Broken Pipe (Early Reader Exit) Exits Cleanly With Zero Leaks
# ------------------------------------------------------------------------------
def test_t1_broken_pipe_cleanup() -> None:
    kernel = OS_BUILD / "os_main_thin.bin"
    assert kernel.exists()

    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        (root / "BIN").mkdir()
        (root / "WORK").mkdir()

        # Writer tries to push 500 bytes; reader only reads 5 bytes then exits!
        wr_src = """
import "sys.a4";
void main(void) {
    u16 i = 0;
    while (i < 50) {
        if (sys_puts("0123456789") != 0) {
            sys_exit(0);
        }
        i++;
    }
    sys_exit(0);
}
"""
        rd_src = """
import "sys.a4";
void main(void) {
    u16 ch = 0;
    u16 n  = 0;
    while (n < 5) {
        if (sys_getchar(&ch) != 0) {
            break;
        }
        n++;
    }
    sys_puts("EARLY_RD_DONE\\r\\n");
    sys_exit(0);
}
"""
        drv_src = """
import "sys.a4";
void wait_pid(u16 pid) {
    ProcEntry pe;
    while (true) {
        if (sys_ps(pid, &pe) != 0 || pe.state == 0) { return; }
    }
}
void main(void) {
    u16 r0 = 0; u16 w0 = 0;
    u16 p1 = 0; u16 p2 = 0;
    if (sys_pipe(&r0, &w0) != 0) { sys_exit(1); }
    sys_dup2(STDIO_CON, DUP2_SPAWN_IN);
    sys_dup2(w0, DUP2_SPAWN_OUT);
    if (sys_spawn("/BIN/BWR.PRG", &p1) != 0) { sys_exit(2); }
    sys_dup2(r0, DUP2_SPAWN_IN);
    sys_dup2(STDIO_CON, DUP2_SPAWN_OUT);
    if (sys_spawn("/BIN/BRD.PRG", &p2) != 0) { sys_exit(3); }
    wait_pid(p2);
    wait_pid(p1);
    sys_puts("BROKEN_PIPE_OK\\r\\n");
    sys_exit(0);
}
"""
        compile_prg(wr_src, root / "BIN" / "BWR.PRG")
        compile_prg(rd_src, root / "BIN" / "BRD.PRG")
        compile_prg(drv_src, root / "BIN" / "T1BRK.PRG")

        h = ThinServerSimHarness(kernel, root, sd_image=None, workers=3)
        try:
            h.step_until("mr4:/WORK> ")
            out = h.run_cmd("!T1BRK", expect_prompt="mr4:/WORK> ", max_steps=16_000_000)
            assert "EARLY_RD_DONE" in out and "BROKEN_PIPE_OK" in out, f"Unexpected output:\n{out}"
            assert_no_pipe_leaks(h, pipe_max=2)
            assert not h.bad_writes
        finally:
            h.close()


def main() -> int:
    ap = argparse.ArgumentParser(description="MR4OS Shell 2.0 (Track T) regression suite")
    ap.add_argument(
        "--sd-image",
        default="/tmp/mr4_sd.img",
        help="Path to FAT32 SD image",
    )
    _args = ap.parse_args()

    tests = [
        ("t1_file_stdio_dup2", test_t1_file_stdio_dup2),
        ("t1_concurrent_3core_pipe", test_t1_concurrent_3core_pipe),
        ("t1_broken_pipe_cleanup", test_t1_broken_pipe_cleanup),
    ]

    passed = 0
    for name, fn in tests:
        try:
            fn()
            print(f"[PASS] {name}")
            passed += 1
        except Exception:
            print(f"[FAIL] {name}")
            traceback.print_exc()

    print(f"\nShell 2.0 test summary: {passed}/{len(tests)} passed")
    return 0 if passed == len(tests) else 1


if __name__ == "__main__":
    raise SystemExit(main())
