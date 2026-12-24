#!/usr/bin/env python3
"""
tools/test_awk.py - Regression suite for build/os/awk.prg (Track 8.4: chawk port)

Executes the compiled build/os/awk.prg binary directly in mr4sim using a
lightweight Mr OS trap harness (covering sys_exit, sys_getc, sys_puts,
sys_open, sys_read, sys_close, sys_getargs, sys_dup2/stdio_is_redir).

Tests mirror golden cases from third_party/chawk/test/:
  1. BEGIN / END + { print $1 } (temperature.txt)
  2. Regex pattern filter /C$/ { print $1 }
  3. Regex character class /\d/ (chawk README example)
  4. Sum & arithmetic in END ({ sum += $1 } END { print sum })
  5. NR built-in variable & expression pattern (NR > 2)
  6. String concatenation by juxtaposition
  7. Conditionals (if / else) and loops (while / for with local)
  8. User-defined function with parameters and return (function.awk)
  9. Program loaded from file (-f prog.awk) and piped stdin
 10. Regex match / not match (~ and !~)
"""

from __future__ import annotations

import struct
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO_ROOT / "tools"))

import mr4sim  # noqa: E402

APP_ORG = 0x0400
PRG_PATH = REPO_ROOT / "build" / "os" / "awk.prg"
MAX_CYCLES = 2_000_000

# Mr OS trap vectors used by lib/sys.a4
VEC_EXIT = 0x01
VEC_PUTC = 0x02
VEC_GETC = 0x03
VEC_CLOSE = 0x05
VEC_PUTS = 0x10
VEC_OPEN = 0x12
VEC_READ = 0x20
VEC_GETARGS = 0x23
VEC_DUP2 = 0x0A

ERR_OK = 0
ERR_EOF = 3
ERR_NOENT = 4

TEMP_DATA = (
    "temp\tunit\n"
    "26\tC\n"
    "78\tF\n"
    "23\tC\n"
    "25\tC\n"
    "76\tF\n"
    "77\tF\n"
    "24\tC\n"
)


def read_cstr(mem: list[int], addr: int, max_bytes: int = 256) -> str:
    out = bytearray()
    for i in range(max_bytes):
        w = mem[(addr + (i >> 1)) & 0xFFFF]
        b = (w & 0xFF) if (i & 1) == 0 else ((w >> 8) & 0xFF)
        if b == 0:
            break
        out.append(b)
    return out.decode("ascii", errors="replace")


def write_bytes_to_mem(mem: list[int], addr: int, data: bytes) -> int:
    padded = data if (len(data) % 2 == 0) else (data + b"\x00")
    wlen = len(padded) >> 1
    for i in range(wlen):
        mem[(addr + i) & 0xFFFF] = padded[2 * i] | (padded[2 * i + 1] << 8)
    return wlen


def run_awk(
    args: str,
    stdin_text: str = "",
    files: dict[str, str] | None = None,
    max_cycles: int = MAX_CYCLES,
) -> tuple[int, str]:
    files = files or {}
    prg_bytes = PRG_PATH.read_bytes()
    words = [
        struct.unpack_from("<H", prg_bytes, i)[0]
        for i in range(0, len(prg_bytes), 2)
    ]

    sim = mr4sim.MicroRISC4Sim(mem_words=65536)
    sim.pc = APP_ORG
    sim.dsp = 0xFE00
    sim.rsp = 0xF800
    sim.mem[4] = 0xF800  # RSP software stack pointer (common.inc)
    sim.mem[5] = 0xFE00  # ASTK / DSP software stack pointer (common.inc)
    for i, w in enumerate(words):
        sim.mem[APP_ORG + i] = w

    # Place a single HALT trap stub at 0x00F0? Better: detect PC entering 0x0100 + vec*16
    # directly inside the run loop by installing HALT/RRET? Actually just intercept when
    # executing the TRAP instruction via sim.pc check right after step!
    stdout = bytearray()
    stdin_bytes = stdin_text.encode("ascii")
    stdin_pos = 0
    open_files: dict[int, tuple[bytes, int]] = {}
    next_fd = 3
    exit_code: int | None = None

    def handle_trap(vec: int) -> None:
        nonlocal stdin_pos, next_fd, exit_code
        if vec == VEC_EXIT:
            exit_code = sim.r[1]
            sim.halted = True
            return
        if vec == VEC_PUTC:
            stdout.append(sim.r[1] & 0xFF)
            sim.r[1] = ERR_OK
        elif vec == VEC_GETC:
            if stdin_pos < len(stdin_bytes):
                sim.r[2] = stdin_bytes[stdin_pos]
                stdin_pos += 1
                sim.r[1] = ERR_OK
            else:
                sim.r[2] = 0
                sim.r[1] = ERR_EOF
        elif vec == VEC_PUTS:
            ptr = sim.r[1]
            wlen = sim.r[2]
            raw = bytearray()
            for i in range(wlen):
                w = sim.mem[(ptr + i) & 0xFFFF]
                lo = w & 0xFF
                hi = (w >> 8) & 0xFF
                if lo == 0:
                    break
                raw.append(lo)
                if hi == 0:
                    break
                raw.append(hi)
            stdout.extend(raw)
            sim.r[1] = ERR_OK
        elif vec == VEC_GETARGS:
            ptr = sim.r[1]
            max_w = sim.r[2]
            data = args.encode("ascii") + b"\x00"
            data = data[: max_w * 2]
            wlen = write_bytes_to_mem(sim.mem, ptr, data)
            sim.r[1] = ERR_OK
            sim.r[2] = wlen
        elif vec == VEC_OPEN:
            fname = read_cstr(sim.mem, sim.r[1])
            if fname in files:
                fd = next_fd
                next_fd += 1
                open_files[fd] = (files[fname].encode("ascii"), 0)
                sim.r[1] = ERR_OK
                sim.r[2] = fd
            else:
                sim.r[1] = ERR_NOENT
                sim.r[2] = 0
        elif vec == VEC_READ:
            dst = sim.r[1]
            max_w = sim.r[2]
            fd = sim.r[3]
            if fd not in open_files:
                sim.r[1] = ERR_NOENT
                sim.r[2] = 0
            else:
                content, pos = open_files[fd]
                chunk = content[pos : pos + max_w * 2]
                pos += len(chunk)
                open_files[fd] = (content, pos)
                wlen = write_bytes_to_mem(sim.mem, dst, chunk)
                sim.r[1] = ERR_OK
                sim.r[2] = wlen
        elif vec == VEC_CLOSE:
            open_files.pop(sim.r[1], None)
            sim.r[1] = ERR_OK
        elif vec == VEC_DUP2:
            # Pretend stdout is redirected so awk emits clean LF ('\n')
            sim.r[1] = ERR_OK
            sim.r[2] = 1
        else:
            sim.r[1] = ERR_OK
            sim.r[2] = 1

    # Return from TRAP: mr4sim saves (current_pc + 1) in R0 and jumps to
    # trap_base + (vec << 4) = 0x0110 (vec=1 for all Mr OS syscalls).
    # The syscall number is the low byte of the TRAP instruction word at R0-1.
    trap_base = 0x0100
    trap_end = 0x0100 + 0x10 * 16

    for _ in range(max_cycles):
        if sim.halted:
            break
        sim.step()
        if trap_base <= sim.pc < trap_end and ((sim.pc - trap_base) % 16) == 0:
            ret_pc = sim.r[0]
            trap_word = sim.mem[(ret_pc - 1) & 0xFFFF]
            sysno = (trap_word >> 8) & 0xFF
            handle_trap(sysno)
            if sim.halted:
                break
            sim.pc = ret_pc

    if exit_code is None:
        raise RuntimeError(f"awk.prg did not exit within {max_cycles} cycles (pc=0x{sim.pc:04X})")
    return exit_code, stdout.decode("ascii", errors="replace")


def main() -> int:
    if not PRG_PATH.exists():
        print(f"ERROR: {PRG_PATH} not found. Build with ./mbuild first.")
        return 1

    tests: list[tuple[str, str, str, dict[str, str], int, str]] = [
        (
            "begin_end_col1",
            """'BEGIN { print "START" } { print $1 } END { print "END" }' temp.txt""",
            "",
            {"temp.txt": TEMP_DATA},
            0,
            "START\ntemp\n26\n78\n23\n25\n76\n77\n24\nEND\n",
        ),
        (
            "regex_celsius",
            """'/C$/ { print $1 }' temp.txt""",
            "",
            {"temp.txt": TEMP_DATA},
            0,
            "26\n23\n25\n24\n",
        ),
        (
            "regex_digit",
            """'/\\d/ { print $1 }'""",
            TEMP_DATA,
            {},
            0,
            "26\n78\n23\n25\n76\n77\n24\n",
        ),
        (
            "sum_temp",
            """'{ sum += $1 } END { print sum }' temp.txt""",
            "",
            {"temp.txt": TEMP_DATA},
            0,
            "329\n",
        ),
        (
            "nr_expr_pattern",
            """'NR > 5 { print NR ":" $1 }' temp.txt""",
            "",
            {"temp.txt": TEMP_DATA},
            0,
            "6:76\n7:77\n8:24\n",
        ),
        (
            "if_else_and_concat",
            """'NR > 1 { if ($2 == "C") print $1 "C"; else print $1 "F" }' temp.txt""",
            "",
            {"temp.txt": TEMP_DATA},
            0,
            "26C\n78F\n23C\n25C\n76F\n77F\n24C\n",
        ),
        (
            "while_and_for_local",
            """'BEGIN { s = 0; for (local i = 1; i <= 5; i += 1) { s += i } print s; j = 3; while (j > 0) { print j; j = j - 1 } }'""",
            "",
            {},
            0,
            "15\n3\n2\n1\n",
        ),
        (
            "function_call",
            """'function greet(name) { print "Hello, " name "!" } END { greet("Chris") }' short.txt""",
            "",
            {"short.txt": "a\n"},
            0,
            "Hello, Chris!\n",
        ),
        (
            "prog_file_and_stdin",
            """-f prog.awk""",
            "alpha 10\nbeta 20\n",
            {"prog.awk": "{ t += $2 }\nEND { print t }\n"},
            0,
            "30\n",
        ),
        (
            "regex_match_op",
            """'$2 ~ /C/ { c += 1 } $2 !~ /C/ && NR > 1 { f += 1 } END { print c " " f }' temp.txt""",
            "",
            {"temp.txt": TEMP_DATA},
            0,
            "4 3\n",
        ),
    ]

    passed = 0
    failed = 0
    for name, args, stdin_text, files, exp_rc, exp_out in tests:
        try:
            rc, out = run_awk(args, stdin_text=stdin_text, files=files)
            if rc == exp_rc and out == exp_out:
                print(f"  PASS  {name}")
                passed += 1
            else:
                print(f"  FAIL  {name}: rc={rc} (exp {exp_rc})")
                print(f"        got: {out!r}")
                print(f"        exp: {exp_out!r}")
                failed += 1
        except Exception as exc:
            print(f"  FAIL  {name}: {exc}")
            failed += 1

    print(f"\nawk.prg test summary: {passed}/{passed + failed} passed")
    return 0 if failed == 0 else 1


if __name__ == "__main__":
    raise SystemExit(main())
