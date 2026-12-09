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


def assert_no_pipe_leaks(h: ThinServerSimHarness, pipe_max: int | None = None) -> None:
    rd_addr = h.sim.sym_to_addr["_pipe_rd_open"]
    wr_addr = h.sim.sym_to_addr["_pipe_wr_open"]
    if pipe_max is None:
        pipe_max = wr_addr - rd_addr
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
            assert_no_pipe_leaks(h)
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


# ------------------------------------------------------------------------------
# Shared Tiny Filter Apps for Track T.2 Pipeline Tests (GREP & WC)
# ------------------------------------------------------------------------------
MINI_GREP_SRC = """
import "sys.a4";
u16 pat[32];
u16 line[64];

u16 has_substr(u16 *hay, u16 hlen, u16 *ndl) {
    u16 nlen = 0;
    u16 i    = 0;
    u16 j    = 0;
    while (getbyte(ndl, nlen) != 0) { nlen++; }
    if (nlen == 0) { return 1; }
    if (nlen > hlen) { return 0; }
    while ((i + nlen) <= hlen) {
        j = 0;
        while (j < nlen && getbyte(hay, i + j) == getbyte(ndl, j)) {
            j++;
        }
        if (j == nlen) { return 1; }
        i++;
    }
    return 0;
}

void main(void) {
    u16 ch   = 0;
    u16 llen = 0;
    pat[0] = 0;
    sys_getargs(pat, 32);
    while (sys_getchar(&ch) == 0) {
        if (ch == 13) { continue; }
        if (ch == 10) {
            setbyte(line, llen, 0);
            if (has_substr(line, llen, pat) != 0) {
                sys_puts(line);
                sys_putc(10);
            }
            llen = 0;
        } else if (llen < 120) {
            setbyte(line, llen, ch);
            llen++;
        }
    }
    if (llen > 0) {
        setbyte(line, llen, 0);
        if (has_substr(line, llen, pat) != 0) {
            sys_puts(line);
            sys_putc(10);
        }
    }
    sys_exit(0);
}
"""

MINI_WC_SRC = """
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
    u16 lines = 0;
    u16 bytes = 0;
    while (sys_getchar(&ch) == 0) {
        if (ch == 13) { continue; }
        if (ch == 10) { lines++; }
        bytes++;
    }
    sys_puts("WC:");
    put_dec(lines);
    sys_putc(47);
    put_dec(bytes);
    sys_puts("\\n");
    sys_exit(0);
}
"""


# ------------------------------------------------------------------------------
# Test T.2a: Shell Redirection (<, >, >>) on Built-ins and Apps (FG & BG)
# ------------------------------------------------------------------------------
def test_t2_shell_redirection() -> None:
    kernel = OS_BUILD / "os_main_thin.bin"
    assert kernel.exists()

    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        (root / "BIN").mkdir()
        (root / "WORK").mkdir()
        shutil.copy(OS_BUILD / "cat.prg", root / "BIN" / "CAT.PRG")

        h = ThinServerSimHarness(kernel, root, sd_image=None, workers=3)
        try:
            h.step_until("mr4:/WORK> ")

            # Built-in echo > and >>
            h.run_cmd("echo first line > LOG.TXT", expect_prompt="mr4:/WORK> ")
            h.run_cmd("echo second line >> LOG.TXT", expect_prompt="mr4:/WORK> ")
            log_text = (root / "WORK" / "LOG.TXT").read_text(encoding="utf-8")
            assert "first line" in log_text and "second line" in log_text, f"Bad LOG.TXT: {log_text!r}"

            # Built-in ls > DIR.TXT
            h.run_cmd("ls > DIR.TXT", expect_prompt="mr4:/WORK> ")
            dir_text = (root / "WORK" / "DIR.TXT").read_text(encoding="utf-8")
            assert "LOG.TXT" in dir_text, f"Expected LOG.TXT in DIR.TXT: {dir_text!r}"

            # Foreground app with < and >
            h.run_cmd("! CAT < LOG.TXT > COPY.TXT", expect_prompt="mr4:/WORK> ")
            assert (root / "WORK" / "COPY.TXT").read_text(encoding="utf-8") == log_text

            # Foreground app with >> append
            h.run_cmd("! CAT LOG.TXT >> COPY.TXT", expect_prompt="mr4:/WORK> ")
            assert (root / "WORK" / "COPY.TXT").read_text(encoding="utf-8") == log_text + log_text

            # Background app with < and >
            out_bg = h.run_cmd("& CAT < LOG.TXT > BG.TXT", expect_prompt="mr4:/WORK> ")
            assert "Spawned PID" in out_bg
            h.step_until_pred(
                lambda: (root / "WORK" / "BG.TXT").exists()
                and (root / "WORK" / "BG.TXT").read_text(encoding="utf-8") == log_text,
                "BG.TXT written by background worker",
            )

            assert_no_pipe_leaks(h, pipe_max=2)
            assert not h.bad_writes
        finally:
            h.close()


# ------------------------------------------------------------------------------
# Test T.2b: Concurrent Multi-Core Shell Pipelines (! / & / Built-in Stage 0)
# ------------------------------------------------------------------------------
def test_t2_concurrent_pipelines() -> None:
    kernel = OS_BUILD / "os_main.bin"
    assert kernel.exists()

    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        (root / "BIN").mkdir()
        (root / "WORK").mkdir()
        shutil.copy(OS_BUILD / "cat.prg", root / "BIN" / "CAT.PRG")
        compile_prg(MINI_GREP_SRC, root / "BIN" / "GREP.PRG")
        compile_prg(MINI_WC_SRC, root / "BIN" / "WC.PRG")

        (root / "WORK" / "DATA.TXT").write_text(
            "alpha ok\nbeta skip\ngamma ok\ndelta skip\nepsilon ok\n",
            encoding="utf-8",
        )
        # Matching lines: "alpha ok\n" (9) + "gamma ok\n" (9) + "epsilon ok\n" (11) = 3 lines, 29 bytes!

        h = ThinServerSimHarness(kernel, root, sd_image=None, workers=3)
        try:
            h.step_until("mr4:/> ")
            out = h.run_cmd("thinsrv connect", expect_prompt="mr4:/> ")
            assert "ThinServer connected" in out
            h.run_cmd("cd /WORK", expect_prompt="mr4:/WORK> ")

            # 1. Foreground 3-stage concurrent pipeline (unified leading '!')
            out = h.run_cmd("! CAT DATA.TXT | GREP ok | WC", expect_prompt="mr4:/WORK> ", max_steps=20_000_000)
            assert "WC:3/29" in out, f"Unexpected 3-stage pipeline output:\n{out}"

            # 2. Foreground 3-stage concurrent pipeline with < and >
            out = h.run_cmd(
                "! CAT < DATA.TXT | GREP ok | WC > RES.TXT",
                expect_prompt="mr4:/WORK> ",
                max_steps=20_000_000,
            )
            assert "WC:3/29" not in out, f"Redirected pipeline leaked to console:\n{out}"
            assert (root / "WORK" / "RES.TXT").read_text(encoding="utf-8").strip() == "WC:3/29"

            # 3. Built-in Stage 0 live streaming into concurrent worker pipeline
            out = h.run_cmd("ls | GREP .TXT | WC", expect_prompt="mr4:/WORK> ", max_steps=16_000_000)
            assert "WC:2/" in out, f"Unexpected built-in ls | GREP | WC output:\n{out}"

            out = h.run_cmd("echo hello world | WC", expect_prompt="mr4:/WORK> ", max_steps=12_000_000)
            assert "WC:1/12" in out, f"Unexpected echo | WC output:\n{out}"

            # 4. Background pipeline (unified leading '&') with > output and muted console
            out_bg = h.run_cmd(
                "& CAT DATA.TXT | GREP ok | WC > BGRES.TXT",
                expect_prompt="mr4:/WORK> ",
                max_steps=16_000_000,
            )
            assert "Spawned pipeline" in out_bg and "WC:3/29" not in out_bg
            h.step_until_pred(
                lambda: (root / "WORK" / "BGRES.TXT").exists()
                and (root / "WORK" / "BGRES.TXT").read_text(encoding="utf-8").strip() == "WC:3/29",
                "Background pipeline BGRES.TXT completion",
                max_steps=20_000_000,
            )

            # Wait for all workers to finish so pipe leak check is clean
            procs_addr = h.sim.sym_to_addr["_procs"]
            h.step_until_pred(
                lambda: all(h.sim.mem[procs_addr + pid * 10] == 0 for pid in (1, 2, 3)),
                "All background pipeline workers exited",
                max_steps=10_000_000,
            )

            # 5. Mixing '&' inside pipeline is rejected cleanly
            out_err = h.run_cmd("! CAT DATA.TXT | & WC", expect_prompt="mr4:/WORK> ")
            assert "cannot mix '&'" in out_err, f"Expected syntax rejection:\n{out_err}"

            assert_no_pipe_leaks(h)
            assert not h.bad_writes
        finally:
            h.close()


# ------------------------------------------------------------------------------
# Test T.2c: Automatic Temp-File Fallback on 1-Worker-Core Config (3-Stage Pipe!)
# ------------------------------------------------------------------------------
def test_t2_single_worker_tempfile_fallback() -> None:
    kernel = OS_BUILD / "os_main_thin.bin"
    assert kernel.exists()

    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        (root / "BIN").mkdir()
        (root / "WORK").mkdir()
        shutil.copy(OS_BUILD / "cat.prg", root / "BIN" / "CAT.PRG")
        compile_prg(MINI_GREP_SRC, root / "BIN" / "GREP.PRG")
        compile_prg(MINI_WC_SRC, root / "BIN" / "WC.PRG")
        (root / "WORK" / "DATA.TXT").write_text(
            "one ok\ntwo no\nthree ok\n",
            encoding="utf-8",
        )
        # Matching: "one ok\n" (7) + "three ok\n" (9) = 2 lines, 16 bytes!

        # ONLY 1 worker core -> 3-stage pipeline automatically falls back to /__P0.TMP / /__P1.TMP!
        h = ThinServerSimHarness(kernel, root, sd_image=None, workers=1)
        try:
            h.step_until("mr4:/WORK> ")
            out = h.run_cmd(
                "! CAT DATA.TXT | GREP ok | WC > FALL.TXT",
                expect_prompt="mr4:/WORK> ",
                max_steps=25_000_000,
            )
            assert "WC:2/16" not in out
            assert (root / "WORK" / "FALL.TXT").read_text(encoding="utf-8").strip() == "WC:2/16"
            # Verify temp files were automatically cleaned up
            assert not (root / "__P0.TMP").exists(), "Leaked /__P0.TMP"
            assert not (root / "__P1.TMP").exists(), "Leaked /__P1.TMP"

            # Also verify console output in 1-worker fallback mode
            out = h.run_cmd("! CAT DATA.TXT | GREP ok | WC", expect_prompt="mr4:/WORK> ", max_steps=25_000_000)
            assert "WC:2/16" in out, f"Unexpected 1-worker fallback console output:\n{out}"
            assert not (root / "__P0.TMP").exists()
            assert not (root / "__P1.TMP").exists()
            assert_no_pipe_leaks(h)
            assert not h.bad_writes
        finally:
            h.close()


# ------------------------------------------------------------------------------
# Test T.3a: Shell Variables, Expansion ($NAME/${NAME}/$?), expr & [ ... ]
# ------------------------------------------------------------------------------
def test_t3_vars_expr_and_test() -> None:
    kernel = OS_BUILD / "os_main.bin"
    assert kernel.exists()

    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        (root / "BIN").mkdir()
        (root / "WORK").mkdir()
        (root / "WORK" / "SUB").mkdir()
        (root / "WORK" / "NOTE.TXT").write_text("hi\n", encoding="utf-8")

        h = ThinServerSimHarness(kernel, root, sd_image=None, workers=2)
        try:
            h.step_until("mr4:/> ")
            out = h.run_cmd("thinsrv connect", expect_prompt="mr4:/> ")
            assert "ThinServer connected" in out
            h.run_cmd("cd /WORK", expect_prompt="mr4:/WORK> ")

            # set / $NAME / ${NAME} / set listing / unset
            h.run_cmd("set FOO=micro", expect_prompt="mr4:/WORK> ")
            h.run_cmd("set MSG = hello", expect_prompt="mr4:/WORK> ")
            out = h.run_cmd("echo $FOO ${FOO}_risc4 $MSG", expect_prompt="mr4:/WORK> ")
            assert "micro micro_risc4 hello" in out, f"Unexpected var expansion:\n{out}"

            out = h.run_cmd("set", expect_prompt="mr4:/WORK> ")
            assert "FOO=micro" in out and "MSG=hello" in out, f"Unexpected set listing:\n{out}"

            h.run_cmd("unset MSG", expect_prompt="mr4:/WORK> ")
            out = h.run_cmd("echo A${MSG}B", expect_prompt="mr4:/WORK> ")
            assert "AB" in out, f"Unset variable still expanded:\n{out}"

            # Arithmetic: set N = A OP B, set X=expr ..., signed negatives, expr
            h.run_cmd("set N = 10", expect_prompt="mr4:/WORK> ")
            h.run_cmd("set N = $N + 5", expect_prompt="mr4:/WORK> ")
            h.run_cmd("set NEG = 3 - 10", expect_prompt="mr4:/WORK> ")
            h.run_cmd("set PROD = $NEG * 2", expect_prompt="mr4:/WORK> ")
            h.run_cmd("set QUOT = $PROD / 4", expect_prompt="mr4:/WORK> ")
            h.run_cmd("set REM = $PROD % 4", expect_prompt="mr4:/WORK> ")
            h.run_cmd("set ANS=expr 6 * 7", expect_prompt="mr4:/WORK> ")
            out = h.run_cmd(
                "echo $N,$NEG,$PROD,$QUOT,$REM,$ANS",
                expect_prompt="mr4:/WORK> ",
            )
            assert "15,-7,-14,-3,-2,42" in out, f"Arithmetic mismatch:\n{out}"

            out = h.run_cmd("expr 10 == 10", expect_prompt="mr4:/WORK> ")
            assert "\n1\r\n" in out or "1\r\n" in out
            out = h.run_cmd("echo $?", expect_prompt="mr4:/WORK> ")
            assert "\n0\r\n" in out or "\r\n0\r\n" in out

            # [ ... ] condition tests & $? status
            checks = [
                ("[ -e NOTE.TXT ]", "0"),
                ("[ -f NOTE.TXT ]", "0"),
                ("[ -d NOTE.TXT ]", "1"),
                ("[ -d SUB ]", "0"),
                ("[ -f SUB ]", "1"),
                ("[ ! -e MISSING.TXT ]", "0"),
                ("[ -z $UNSET_VAR ]", "0"),
                ("[ -n $UNSET_VAR ]", "1"),
                ('[ -z "" ]', "0"),
                ("[ -n $FOO ]", "0"),
                ("[ $FOO == micro ]", "0"),
                ("[ $FOO != other ]", "0"),
                ("[ $NEG -lt 0 ]", "0"),
                ("[ $NEG -gt 0 ]", "1"),
                ("[ $N -ge 15 ]", "0"),
                ("[ $N -le 14 ]", "1"),
                ("[ $ANS -eq 42 ]", "0"),
                ("[ $ANS -ne 42 ]", "1"),
            ]
            for cond, want in checks:
                h.run_cmd(cond, expect_prompt="mr4:/WORK> ")
                out = h.run_cmd("echo ST=$?", expect_prompt="mr4:/WORK> ")
                assert f"ST={want}" in out, f"Condition {cond!r} expected ST={want}, got:\n{out}"

            assert not h.bad_writes
        finally:
            h.close()


# ------------------------------------------------------------------------------
# Test T.3b: .DO Script Control Flow (if/else/endif, while/endwhile, break/continue, $?)
# ------------------------------------------------------------------------------
def test_t3_do_script_control_flow() -> None:
    kernel = OS_BUILD / "os_main.bin"
    assert kernel.exists()

    exitcode_src = """
import "sys.a4";
u16 abuf[16];
void main(void) {
    u16 i = 0;
    u16 v = 0;
    u16 ch = 0;
    abuf[0] = 0;
    sys_getargs(abuf, 16);
    while (true) {
        ch = getbyte(abuf, i);
        if (ch < 48 || ch > 57) { break; }
        v = (v * 10) + (ch - 48);
        i++;
    }
    sys_exit(v);
}
"""
    do_script = """# Track T.3 control-flow regression script
set TAG=$1
set LIM=$2
if [ $TAG == alpha ]
  echo BRANCH_THEN
  if [ $LIM -gt 3 ]
    echo NESTED_GT3
  else
    echo NESTED_ELSE_BAD
  endif
else
  echo BRANCH_ELSE_BAD
endif

if [ $TAG == beta ]
  echo BAD_BETA
else
  echo ELSE_TAKEN
endif

!EXITC 7
if [ $? -eq 7 ]
  echo EXIT_SEVEN_OK
else
  echo EXIT_SEVEN_FAIL
endif

set I = 0
while [ $I -lt $LIM ]
  set I = $I + 1
  if [ $I -eq 2 ]
    continue
  endif
  echo LOOP_$I >> LOOP.TXT
  if [ $I -eq 4 ]
    break
  endif
endwhile
echo DONE_I=$I
"""

    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        (root / "BIN").mkdir()
        (root / "WORK").mkdir()
        compile_prg(exitcode_src, root / "BIN" / "EXITC.PRG")
        (root / "WORK" / "FLOW.DO").write_text(do_script, encoding="utf-8")

        h = ThinServerSimHarness(kernel, root, sd_image=None, workers=2)
        try:
            h.step_until("mr4:/> ")
            out = h.run_cmd("thinsrv connect", expect_prompt="mr4:/> ")
            assert "ThinServer connected" in out
            h.run_cmd("cd /WORK", expect_prompt="mr4:/WORK> ")

            out = h.run_cmd("@FLOW.DO alpha 6", expect_prompt="mr4:/WORK> ", max_steps=20_000_000)
            assert "BRANCH_THEN" in out, f"Missing BRANCH_THEN:\n{out}"
            assert "NESTED_GT3" in out, f"Missing NESTED_GT3:\n{out}"
            assert "ELSE_TAKEN" in out, f"Missing ELSE_TAKEN:\n{out}"
            assert "EXIT_SEVEN_OK" in out, f"Missing EXIT_SEVEN_OK:\n{out}"
            assert "DONE_I=4" in out, f"Expected break at I=4:\n{out}"
            assert "BAD" not in out and "FAIL" not in out, f"Unexpected branch taken:\n{out}"

            loop_lines = [
                ln.strip()
                for ln in (root / "WORK" / "LOOP.TXT").read_text(encoding="utf-8").splitlines()
                if ln.strip()
            ]
            # I=1 (written), I=2 (continue skipped), I=3 (written), I=4 (written, then break!)
            assert loop_lines == ["LOOP_1", "LOOP_3", "LOOP_4"], f"Bad LOOP.TXT: {loop_lines!r}"
            assert not h.bad_writes
        finally:
            h.close()


# ------------------------------------------------------------------------------
# Test T.3c: Interactive Multi-Line if/endif, while/endwhile & Ctrl-C Cancel
# ------------------------------------------------------------------------------
def test_t3_interactive_blocks() -> None:
    kernel = OS_BUILD / "os_main_thin.bin"
    assert kernel.exists()

    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        (root / "BIN").mkdir()
        (root / "WORK").mkdir()

        h = ThinServerSimHarness(kernel, root, sd_image=None, workers=2)
        try:
            h.step_until("mr4:/WORK> ")

            # 1. Interactive multi-line if / else / endif
            h.run_cmd("set X=ok", expect_prompt="mr4:/WORK> ")
            h.run_cmd("if [ $X == ok ]", expect_prompt="> ")
            h.run_cmd("echo INTER_IF_OK", expect_prompt="> ")
            h.run_cmd("else", expect_prompt="> ")
            h.run_cmd("echo INTER_IF_BAD", expect_prompt="> ")
            out = h.run_cmd("endif", expect_prompt="mr4:/WORK> ")
            assert "INTER_IF_OK" in out and "INTER_IF_BAD" not in out, f"Interactive if failed:\n{out}"

            # 2. Interactive multi-line while / endwhile
            h.run_cmd("set K = 1", expect_prompt="mr4:/WORK> ")
            h.run_cmd("while [ $K -le 3 ]", expect_prompt="> ")
            h.run_cmd("echo CNT=$K", expect_prompt="> ")
            h.run_cmd("set K = $K + 1", expect_prompt="> ")
            out = h.run_cmd("endwhile", expect_prompt="mr4:/WORK> ")
            assert "CNT=1" in out and "CNT=2" in out and "CNT=3" in out, f"Interactive while failed:\n{out}"

            # 3. Ctrl-C cancels a partially entered block cleanly
            h.run_cmd("if [ 1 -eq 1 ]", expect_prompt="> ")
            h.send_keys("\x03")
            out = h.step_until("mr4:/WORK> ")
            assert "Block cancelled" in out, f"Ctrl-C cancel failed:\n{out}"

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
    ap.add_argument(
        "--filter",
        default="",
        help="Only run tests whose name contains this substring",
    )
    args = ap.parse_args()

    tests = [
        ("t1_file_stdio_dup2", test_t1_file_stdio_dup2),
        ("t1_concurrent_3core_pipe", test_t1_concurrent_3core_pipe),
        ("t1_broken_pipe_cleanup", test_t1_broken_pipe_cleanup),
        ("t2_shell_redirection", test_t2_shell_redirection),
        ("t2_concurrent_pipelines", test_t2_concurrent_pipelines),
        ("t2_single_worker_tempfile_fallback", test_t2_single_worker_tempfile_fallback),
        ("t3_vars_expr_and_test", test_t3_vars_expr_and_test),
        ("t3_do_script_control_flow", test_t3_do_script_control_flow),
        ("t3_interactive_blocks", test_t3_interactive_blocks),
    ]
    if args.filter:
        tests = [(n, fn) for (n, fn) in tests if args.filter in n]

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
