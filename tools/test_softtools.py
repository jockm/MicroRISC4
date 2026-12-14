#!/usr/bin/env python3
"""
tools/test_softtools.py - Automated regression test suite for Track U.1
(Classic Software Tools Suite: LS -l, WC, GREP, TAIL, MORE, DIFF, FIND, REBOOT).
"""

from __future__ import annotations

import argparse
import shutil
import sys
import tempfile
import traceback
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
TOOLS_DIR = REPO_ROOT / "tools"
BUILD_DIR = REPO_ROOT / "build"
OS_BUILD = BUILD_DIR / "os"

sys.path.insert(0, str(TOOLS_DIR))
from test_shell2 import assert_no_pipe_leaks, compile_prg  # noqa: E402
from test_thinsrv import ThinServerSimHarness  # noqa: E402


def install_u1_bins(bin_dir: Path) -> None:
    bin_dir.mkdir(parents=True, exist_ok=True)
    for name in (
        "LS",
        "CAT",
        "WC",
        "GREP",
        "TAIL",
        "MORE",
        "DIFF",
        "FIND",
        "REBOOT",
        "MBUILD",
        "ROFF",
        "MAN",
        "G2048",
        "CHECKERS",
        "ROGUE",
    ):
        src = OS_BUILD / f"{name.lower()}.prg"
        assert src.exists(), f"Missing built binary: {src}"
        shutil.copy(src, bin_dir / f"{name}.PRG")


# ------------------------------------------------------------------------------
# Test U.1a: LS -l, WC, GREP, TAIL & Live Multi-Core Software Tools Pipelines
# ------------------------------------------------------------------------------
def test_u1_ls_wc_grep_tail() -> None:
    kernel = OS_BUILD / "os_main.bin"
    assert kernel.exists()

    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        install_u1_bins(root / "BIN")
        work = root / "WORK"
        work.mkdir()
        (work / "SUB").mkdir()
        (work / "DATA.TXT").write_text(
            "Alpha ok line\nbeta skip line\ngamma ok line\ndelta skip\nepsilon ok\n",
            encoding="utf-8",
        )
        (work / "SMALL.TXT").write_text("one two\nthree\n", encoding="utf-8")
        (work / "LINES.TXT").write_text(
            "".join(f"line_{i:02d}\n" for i in range(1, 21)),
            encoding="utf-8",
        )

        h = ThinServerSimHarness(kernel, root, sd_image=None, workers=4)
        try:
            h.step_until("mr4:/> ")
            out = h.run_cmd("thinsrv connect", expect_prompt="mr4:/> ")
            assert "ThinServer connected" in out
            h.run_cmd("cd /WORK", expect_prompt="mr4:/WORK> ")

            # 1. LS -l and standard LS
            out = h.run_cmd("! LS -l", expect_prompt="mr4:/WORK> ")
            assert "d" in out and "<DIR>" in out and "SUB" in out, f"LS -l missing dir:\n{out}"
            assert "14 SMALL.TXT" in out, f"LS -l missing exact size 14 for SMALL.TXT:\n{out}"
            out_s = h.run_cmd("! LS", expect_prompt="mr4:/WORK> ")
            assert "<DIR>  SUB" in out_s and "SMALL.TXT" in out_s

            # 2. WC: single file, flags, multi-file total, and piped stdin
            out = h.run_cmd("! WC SMALL.TXT", expect_prompt="mr4:/WORK> ")
            # 2 lines, 3 words, 14 bytes
            assert "     2      3     14 SMALL.TXT" in out, f"Bad WC output:\n{out}"
            out = h.run_cmd("! WC -l -c SMALL.TXT", expect_prompt="mr4:/WORK> ")
            assert "     2     14 SMALL.TXT" in out, f"Bad WC -l -c output:\n{out}"
            out = h.run_cmd("! WC SMALL.TXT DATA.TXT", expect_prompt="mr4:/WORK> ")
            assert "total" in out, f"Missing total row in multi-file WC:\n{out}"
            out = h.run_cmd("echo hello world from mr4 | WC -w", expect_prompt="mr4:/WORK> ")
            assert "     4" in out, f"Bad piped echo | WC -w:\n{out}"

            # 3. GREP: substring, -i -n, -v -c, glob *, and exit status $?
            out = h.run_cmd("! GREP -i -n alpha DATA.TXT", expect_prompt="mr4:/WORK> ")
            assert "1:Alpha ok line" in out, f"Bad GREP -i -n:\n{out}"
            out_st = h.run_cmd("echo ST=$?", expect_prompt="mr4:/WORK> ")
            assert "ST=0" in out_st

            out = h.run_cmd("! GREP -v -c skip DATA.TXT", expect_prompt="mr4:/WORK> ")
            assert "\n3\r\n" in out or "\r\n3\r\n" in out, f"Expected 3 non-skip lines:\n{out}"

            out = h.run_cmd("! GREP *ok DATA.TXT", expect_prompt="mr4:/WORK> ")
            assert "epsilon ok" in out and "Alpha ok line" not in out, f"Bad glob GREP:\n{out}"

            h.run_cmd("! GREP nonexistent DATA.TXT", expect_prompt="mr4:/WORK> ")
            out_st = h.run_cmd("echo ST=$?", expect_prompt="mr4:/WORK> ")
            assert "ST=1" in out_st, f"Expected $?=1 on no match:\n{out_st}"

            # 4. TAIL: -n 3, default 10, and 4-stage concurrent pipeline!
            out = h.run_cmd("! TAIL -n 3 LINES.TXT", expect_prompt="mr4:/WORK> ")
            assert "line_18" in out and "line_19" in out and "line_20" in out
            assert "line_17" not in out, f"TAIL -n 3 leaked line_17:\n{out}"

            out = h.run_cmd("! TAIL LINES.TXT", expect_prompt="mr4:/WORK> ")
            assert "line_11" in out and "line_20" in out and "line_10" not in out

            # 4-stage concurrent pipeline across 4 worker cores:
            # CAT -> GREP line_1 (matches line_10..line_19 = 10 lines) -> TAIL -n 3 -> WC -l (= 3!)
            out = h.run_cmd(
                "! CAT LINES.TXT | GREP line_1 | TAIL -n 3 | WC -l",
                expect_prompt="mr4:/WORK> ",
                max_steps=25_000_000,
            )
            assert "     3" in out, f"Bad 4-stage software tools pipeline:\n{out}"

            assert_no_pipe_leaks(h)
            assert not h.bad_writes
        finally:
            h.close()


# ------------------------------------------------------------------------------
# Test U.1b: DIFF & FIND (Iterative Single-FD Tree Walk + Wildcard Matching)
# ------------------------------------------------------------------------------
def test_u1_diff_and_find() -> None:
    kernel = OS_BUILD / "os_main_thin.bin"
    assert kernel.exists()

    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        install_u1_bins(root / "BIN")
        work = root / "WORK"
        work.mkdir()
        (work / "A.TXT").write_text("alpha\nbeta\ngamma\n", encoding="utf-8")
        (work / "A_COPY.TXT").write_text("alpha\nbeta\ngamma\n", encoding="utf-8")
        (work / "B.TXT").write_text("alpha\nBETA\ngamma\ndelta\n", encoding="utf-8")

        deep = work / "TREE" / "LVL1" / "LVL2"
        deep.mkdir(parents=True)
        (work / "TREE" / "TOP.DOC").write_text("top\n", encoding="utf-8")
        (work / "TREE" / "LVL1" / "MID.TXT").write_text("mid\n", encoding="utf-8")
        (deep / "LEAF.TXT").write_text("leaf\n", encoding="utf-8")

        h = ThinServerSimHarness(kernel, root, sd_image=None, workers=3)
        try:
            h.step_until("mr4:/WORK> ")

            # 1. DIFF identical -> $? = 0
            out = h.run_cmd("! DIFF A.TXT A_COPY.TXT", expect_prompt="mr4:/WORK> ")
            assert "\n< " not in out and "\n> " not in out, f"Unexpected diff on identical files:\n{out}"
            assert "ST=0" in h.run_cmd("echo ST=$?", expect_prompt="mr4:/WORK> ")

            # 2. DIFF different -> $? = 1, line numbers 2 and 4 shown
            out = h.run_cmd("! DIFF A.TXT B.TXT", expect_prompt="mr4:/WORK> ")
            assert "2:" in out and "< beta" in out and "> BETA" in out, f"Bad DIFF line 2:\n{out}"
            assert "4:" in out and "> delta" in out, f"Bad DIFF line 4:\n{out}"
            assert "ST=1" in h.run_cmd("echo ST=$?", expect_prompt="mr4:/WORK> ")

            # 3. DIFF -q brief mode
            out = h.run_cmd("! DIFF -q A.TXT B.TXT", expect_prompt="mr4:/WORK> ")
            assert "Files A.TXT and B.TXT differ" in out
            assert "ST=1" in h.run_cmd("echo ST=$?", expect_prompt="mr4:/WORK> ")

            # 4. FIND deep tree (3 levels deep!) with -name and -type
            out = h.run_cmd("! FIND TREE", expect_prompt="mr4:/WORK> ")
            assert "TREE/TOP.DOC" in out
            assert "TREE/LVL1/MID.TXT" in out
            assert "TREE/LVL1/LVL2/LEAF.TXT" in out, f"FIND missed deep leaf:\n{out}"

            out = h.run_cmd("! FIND TREE -name *.txt", expect_prompt="mr4:/WORK> ")
            assert "TREE/LVL1/MID.TXT" in out and "TREE/LVL1/LVL2/LEAF.TXT" in out
            assert "TOP.DOC" not in out, f"FIND -name leaked TOP.DOC:\n{out}"

            out = h.run_cmd("! FIND TREE -type d", expect_prompt="mr4:/WORK> ")
            assert "TREE/LVL1" in out and "TREE/LVL1/LVL2" in out
            assert "LEAF.TXT" not in out

            # 5. FIND piped into WC -l
            out = h.run_cmd(
                "! FIND TREE -type f | WC -l",
                expect_prompt="mr4:/WORK> ",
                max_steps=20_000_000,
            )
            assert "     3" in out, f"Expected 3 files under TREE:\n{out}"

            assert_no_pipe_leaks(h)
            assert not h.bad_writes
        finally:
            h.close()


# ------------------------------------------------------------------------------
# Test U.1c: MORE Interactive Pager (Direct File, Piped /dev/tty, & Redirected)
# ------------------------------------------------------------------------------
def test_u1_more_pager() -> None:
    kernel = OS_BUILD / "os_main_thin.bin"
    assert kernel.exists()

    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        install_u1_bins(root / "BIN")
        work = root / "WORK"
        work.mkdir()
        pages_text = "".join(f"row_{i}\n" for i in range(1, 9))
        (work / "PAGES.TXT").write_text(pages_text, encoding="utf-8")

        h = ThinServerSimHarness(kernel, root, sd_image=None, workers=3)
        try:
            h.step_until("mr4:/WORK> ")

            # 1. Interactive MORE -3 PAGES.TXT: Space, Enter, q
            h.clear_output()
            h.send_keys("! MORE -3 PAGES.TXT\r")
            p1 = h.step_until("--More--")
            assert "row_1" in p1 and "row_3" in p1 and "row_4" not in p1, f"Bad page 1:\n{p1}"

            # Enter -> advance 1 line (row_4)
            h.clear_output()
            h.send_keys("\r")
            p2 = h.step_until("--More--")
            assert "row_4" in p2 and "row_5" not in p2, f"Bad Enter single-line step:\n{p2}"

            # Space -> advance full page (row_5..row_7)
            h.clear_output()
            h.send_keys(" ")
            p3 = h.step_until("--More--")
            assert "row_5" in p3 and "row_7" in p3 and "row_8" not in p3, f"Bad Space page:\n{p3}"

            # q -> quit before row_8
            h.clear_output()
            h.send_keys("q")
            p4 = h.step_until("mr4:/WORK> ")
            assert "row_8" not in p4, f"MORE did not quit on 'q':\n{p4}"

            # 2. Piped interactive `! CAT PAGES.TXT | MORE -3` (reads keypress via /dev/tty!)
            h.clear_output()
            h.send_keys("! CAT PAGES.TXT | MORE -3\r")
            pp1 = h.step_until("--More--", max_steps=16_000_000)
            assert "row_1" in pp1 and "row_3" in pp1 and "row_4" not in pp1, f"Bad piped MORE:\n{pp1}"
            h.clear_output()
            h.send_keys("q")
            pp2 = h.step_until("mr4:/WORK> ", max_steps=16_000_000)
            assert "row_4" not in pp2

            # Wait for upstream CAT worker to observe broken pipe and exit
            procs_addr = h.sim.sym_to_addr["_procs"]
            h.step_until_pred(
                lambda: all(h.sim.mem[procs_addr + pid * 10] == 0 for pid in (1, 2)),
                "Upstream CAT exited after MORE quit",
                max_steps=8_000_000,
            )

            # 3. Redirected stdout passes through without pausing
            h.run_cmd("! MORE -3 PAGES.TXT > FULL.TXT", expect_prompt="mr4:/WORK> ")
            assert (work / "FULL.TXT").read_text(encoding="utf-8") == pages_text

            assert_no_pipe_leaks(h)
            assert not h.bad_writes
        finally:
            h.close()


# ------------------------------------------------------------------------------
# Test U.1d: REBOOT.PRG Kills Background Workers & Soft-Reboots MR4OS Cleanly
# ------------------------------------------------------------------------------
def test_u1_reboot_kills_workers() -> None:
    kernel = OS_BUILD / "os_main_thin.bin"
    assert kernel.exists()

    spin_src = """
import "sys.a4";
void main(void) {
    while (true) {
    }
}
"""
    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        install_u1_bins(root / "BIN")
        compile_prg(spin_src, root / "BIN" / "SPIN.PRG")
        work = root / "WORK"
        work.mkdir()
        (work / "NOTE.TXT").write_text("alpha\nbeta\n", encoding="utf-8")

        h = ThinServerSimHarness(kernel, root, sd_image=None, workers=3)
        try:
            h.step_until("mr4:/WORK> ")

            # Start a spinning background worker on Core 1 and set a shell variable
            out_bg = h.run_cmd("& SPIN", expect_prompt="mr4:/WORK> ")
            assert "Spawned PID 1" in out_bg
            out_ps = h.run_cmd("ps", expect_prompt="mr4:/WORK> ")
            assert "SPIN" in out_ps
            h.run_cmd("set BEFORE=alive", expect_prompt="mr4:/WORK> ")

            # Run !REBOOT (spawns on Core 2 while Core 1 is spinning!)
            h.clear_output()
            h.send_keys("! REBOOT\r")
            boot_out = h.step_until("mr4:/WORK> ", max_steps=16_000_000)
            assert "Rebooting system..." in boot_out, f"Missing reboot message:\n{boot_out}"
            assert "MicroRISC4 OS" in boot_out, f"Missing fresh boot banner:\n{boot_out}"

            # Confirm all workers were killed and shell state was cleanly reset
            out_ps2 = h.run_cmd("ps", expect_prompt="mr4:/WORK> ")
            assert "SPIN" not in out_ps2 and "REBOOT" not in out_ps2, f"Leaked process after reboot:\n{out_ps2}"
            out_var = h.run_cmd("echo V=${BEFORE}X", expect_prompt="mr4:/WORK> ")
            assert "V=X" in out_var, f"Shell variable survived reboot:\n{out_var}"

            # Confirm Core 1 is 100% healthy and can run a fresh app right after reboot!
            out_wc = h.run_cmd("! WC -l NOTE.TXT", expect_prompt="mr4:/WORK> ")
            assert "     2 NOTE.TXT" in out_wc, f"Worker unhealthy after reboot:\n{out_wc}"

            assert_no_pipe_leaks(h)
            assert not h.bad_writes
        finally:
            h.close()


# ------------------------------------------------------------------------------
# Test U.2a: ROFF Text Formatter & MAN On-Board Manual System (/DOC/*.ROF)
# ------------------------------------------------------------------------------
def test_u2_roff_and_man() -> None:
    kernel = OS_BUILD / "os_main_thin.bin"
    assert kernel.exists()

    sample_rof = (
        '.\\" comment line that must not appear\n'
        ".bo 1\n"
        ".ce 1\n"
        "TITLE\n"
        ".sp 1\n"
        ".in 4\n"
        ".ti 2\n"
        "Alpha beta gamma delta epsilon zeta eta theta iota kappa lambda mu.\n"
        ".nf\n"
        "  raw  verbatim  line\n"
        ".fi\n"
        ".bp\n"
        "After break.\n"
    )

    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        install_u1_bins(root / "BIN")
        shutil.copytree(REPO_ROOT / "sdcard" / "DOC", root / "DOC")
        work = root / "WORK"
        work.mkdir()
        (work / "SAMPLE.ROF").write_text(sample_rof, encoding="utf-8")

        h = ThinServerSimHarness(kernel, root, sd_image=None, workers=3)
        try:
            h.step_until("mr4:/WORK> ")

            # 1. ROFF formatting to file (no ANSI escapes, centered, indented, wrapped at 36 cols)
            h.run_cmd("! ROFF -w 36 SAMPLE.ROF > FMT.TXT", expect_prompt="mr4:/WORK> ")
            fmt = (work / "FMT.TXT").read_text(encoding="utf-8")
            assert "comment line" not in fmt, f"ROFF did not strip comment:\n{fmt}"
            assert "\x1b" not in fmt, f"Redirected ROFF emitted ANSI escapes:\n{fmt!r}"
            lines = fmt.splitlines()
            # "TITLE" (len 5) centered in width 36 -> (36-5)//2 = 15 leading spaces
            assert any(ln == (" " * 15) + "TITLE" for ln in lines), f"Bad .ce centering:\n{fmt}"
            assert any(ln.startswith("  Alpha") for ln in lines), f"Bad .ti 2 indent:\n{fmt}"
            assert any(ln.startswith("    ") and "  raw  verbatim  line" in ln for ln in lines), (
                f"Bad .nf verbatim line:\n{fmt}"
            )
            assert any("----" in ln for ln in lines), f"Missing .bp rule:\n{fmt}"
            assert "After break." in fmt

            # 2. Piped ROFF into WC -l
            out_pipe = h.run_cmd(
                "! CAT SAMPLE.ROF | ROFF -w 40 | WC -l",
                expect_prompt="mr4:/WORK> ",
                max_steps=20_000_000,
            )
            assert "\n" in out_pipe and " 0" not in out_pipe

            # 3. ! MAN (index lists all 6 shipped topics)
            out_idx = h.run_cmd("! MAN", expect_prompt="mr4:/WORK> ")
            for topic in ("SHELL", "TOOLS", "MBUILD", "ROFF", "ACT4", "SYS"):
                assert topic in out_idx, f"MAN index missing {topic}:\n{out_idx}"

            # 4. Interactive ! MAN -5 shell (pauses on --More--, Space advances, q quits)
            h.clear_output()
            h.send_keys("! MAN -5 shell\r")
            p1 = h.step_until("--More--", max_steps=16_000_000)
            assert "SHELL(1)" in p1, f"MAN shell page 1 missing header:\n{p1}"
            h.clear_output()
            h.send_keys(" ")
            p2 = h.step_until("--More--", max_steps=16_000_000)
            assert len(p2.strip()) > 0
            h.clear_output()
            h.send_keys("q")
            h.step_until("mr4:/WORK> ", max_steps=12_000_000)

            # 5. Redirected ! MAN mbuild > MB.TXT (passthrough without pausing)
            h.run_cmd("! MAN mbuild > MB.TXT", expect_prompt="mr4:/WORK> ", max_steps=16_000_000)
            mb_txt = (work / "MB.TXT").read_text(encoding="utf-8")
            assert "MBUILD(1)" in mb_txt and "MBUILD.DB" in mb_txt and "\x1b" not in mb_txt

            assert_no_pipe_leaks(h)
            assert not h.bad_writes
        finally:
            h.close()


# ------------------------------------------------------------------------------
# Test U.2b: Native Resident MBUILD.PRG (Build, Up-To-Date Skip, 1-Byte Rebuild, Clean)
# ------------------------------------------------------------------------------
def test_u2_mbuild_incremental(sd_image: Path) -> None:
    kernel = OS_BUILD / "os_main.bin"
    assert kernel.exists()
    assert sd_image.exists(), f"Missing SD image: {sd_image}"

    # Compact pure-ACT4 program (avoids 780-line sys.a4 import in Python sim while
    # exercising BOTH resident /BIN/ACT4C.PRG and /BIN/ASM.PRG end-to-end!)
    hello_v1 = (
        "void main(void) {\n"
        "    asm {\n"
        "        LOAD16 R1, 0x0056\n"
        "        LD0 R2\n"
        "        LD0 R0\n"
        "        INC R0\n"
        "        TRAP R0, 0x02\n"
        "        LOAD16 R1, 0x0031\n"
        "        LD0 R2\n"
        "        LD0 R0\n"
        "        INC R0\n"
        "        TRAP R0, 0x02\n"
        "        LOAD16 R1, 0x000A\n"
        "        LD0 R2\n"
        "        LD0 R0\n"
        "        INC R0\n"
        "        TRAP R0, 0x02\n"
        "        LD0 R1\n"
        "        LD0 R0\n"
        "        INC R0\n"
        "        TRAP R0, 0x01\n"
        "    }\n"
        "}\n"
    )
    # Exact 1-byte same-size edit: '1' (0x0031) -> '2' (0x0032)!
    hello_v2 = hello_v1.replace("0x0031", "0x0032")
    recipe = "# Demo MBUILD recipe\nHELLO.PRG: HELLO.A4\n"

    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        (root / "PROJ").mkdir()
        (root / "PROJ" / "HELLO1.A4").write_text(hello_v1, encoding="utf-8")
        (root / "PROJ" / "HELLO2.A4").write_text(hello_v2, encoding="utf-8")
        (root / "PROJ" / "MBUILD.MK").write_text(recipe, encoding="utf-8")

        h = ThinServerSimHarness(kernel, root, sd_image=sd_image, workers=2)
        try:
            h.step_until("mr4:/WORK> ")
            out = h.run_cmd("thinsrv connect", expect_prompt="mr4:/WORK> ")
            assert "ThinServer connected" in out
            # Copy source & recipe from /NET/PROJ into fast local FAT32 /WORK
            h.run_cmd("cp /NET/PROJ/HELLO1.A4 HELLO.A4", expect_prompt="mr4:/WORK> ")
            h.run_cmd("cp /NET/PROJ/MBUILD.MK MBUILD.MK", expect_prompt="mr4:/WORK> ")

            # 1. Cold build: invokes resident /BIN/ACT4C.PRG + /BIN/ASM.PRG -> HELLO.PRG
            out1 = h.run_cmd("! MBUILD", expect_prompt="mr4:/WORK> ", max_steps=160_000_000)
            assert "[build] HELLO.PRG" in out1, f"Missing build line:\n{out1}"
            assert "act4c:" in out1 and "asm: wrote HELLO.PRG" in out1, f"Missing tool logs:\n{out1}"
            assert "mbuild: done" in out1, f"MBUILD failed:\n{out1}"

            # Execute newly built HELLO.PRG!
            out_run1 = h.run_cmd("! HELLO.PRG", expect_prompt="mr4:/WORK> ", max_steps=8_000_000)
            assert "V1" in out_run1, f"Built HELLO.PRG output wrong:\n{out_run1}"

            # 2. Second ! MBUILD without edits -> skips cleanly as [up-to-date]!
            out2 = h.run_cmd("! MBUILD", expect_prompt="mr4:/WORK> ", max_steps=8_000_000)
            assert "[up-to-date] HELLO.PRG" in out2, f"Expected up-to-date skip:\n{out2}"
            assert "[build]" not in out2, f"Unexpected rebuild on unchanged source:\n{out2}"

            # 3. 1-byte same-size edit (V1 -> V2) -> content hash triggers rebuild!
            h.run_cmd("cp /NET/PROJ/HELLO2.A4 HELLO.A4", expect_prompt="mr4:/WORK> ")
            out3 = h.run_cmd("! MBUILD", expect_prompt="mr4:/WORK> ", max_steps=160_000_000)
            assert "[build] HELLO.PRG" in out3, f"1-byte same-size edit did not trigger rebuild:\n{out3}"
            assert "mbuild: done" in out3
            out_run2 = h.run_cmd("! HELLO.PRG", expect_prompt="mr4:/WORK> ", max_steps=8_000_000)
            assert "V2" in out_run2, f"Rebuilt HELLO.PRG output wrong:\n{out_run2}"

            # 4. ! MBUILD clean removes HELLO.PRG, HELLO.ASM, and MBUILD.DB
            out_cl = h.run_cmd("! MBUILD clean", expect_prompt="mr4:/WORK> ", max_steps=8_000_000)
            assert "[clean] HELLO.PRG" in out_cl
            out_st = h.run_cmd("[ ! -e HELLO.PRG ]", expect_prompt="mr4:/WORK> ")
            assert "ST=0" in h.run_cmd("echo ST=$?", expect_prompt="mr4:/WORK> ")
            h.run_cmd("[ ! -e MBUILD.DB ]", expect_prompt="mr4:/WORK> ")
            assert "ST=0" in h.run_cmd("echo ST=$?", expect_prompt="mr4:/WORK> ")

            assert_no_pipe_leaks(h)
            assert not h.bad_writes
        finally:
            h.close()


# ------------------------------------------------------------------------------
# Test U.3: Classic Terminal Games (G2048, CHECKERS w/ Alpha-Beta AI, ROGUE)
# ------------------------------------------------------------------------------
def test_u3_games() -> None:
    kernel = OS_BUILD / "os_main_thin.bin"
    assert kernel.exists()

    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        install_u1_bins(root / "BIN")
        (root / "WORK").mkdir()

        h = ThinServerSimHarness(kernel, root, sd_image=None, workers=2)
        try:
            h.step_until("mr4:/WORK> ")

            # 1. G2048: launch with deterministic seed, slide, restart, quit
            h.clear_output()
            h.send_keys("! G2048 1234\r")
            g1 = h.step_until("q = Quit", max_steps=16_000_000)
            assert "=== 2048 for MicroRISC4 ===" in g1
            assert "Moves: 0" in g1

            h.clear_output()
            h.send_keys("a")
            g2 = h.step_until("q = Quit", max_steps=8_000_000)
            if "Moves: 0" in g2:
                h.clear_output()
                h.send_keys("s")
                g2 = h.step_until("q = Quit", max_steps=8_000_000)
            assert "Moves: 1" in g2, f"G2048 did not register move:\n{g2}"

            h.clear_output()
            h.send_keys("r")
            g3 = h.step_until("q = Quit", max_steps=8_000_000)
            assert "Moves: 0" in g3 and "Score: " in g3

            h.clear_output()
            h.send_keys("q")
            h.step_until("mr4:/WORK> ", max_steps=8_000_000)

            # 2. CHECKERS: launch, select c3 (default cursor!), move to d4 -> AI responds!
            h.clear_output()
            h.send_keys("! CHECKERS\r")
            c1 = h.step_until("Red's turn", max_steps=20_000_000)
            assert "=== CHECKERS for MicroRISC4 ===" in c1
            assert "Red(r/R): 12" in c1 and "Black(b/B): 12" in c1

            # Default cursor is at (r=5, c=2) = c3 (a Red man with legal moves b4 & d4)
            h.clear_output()
            h.send_keys(" ")                # Select c3
            h.step_until(" * ", max_steps=8_000_000)
            h.clear_output()
            h.send_keys("wd ")              # Move cursor up-right to d4 and commit move!
            # Alpha-Beta depth-3 AI thinks and plays Black's reply -> Move increments to 2!
            c2 = h.step_until("Move: 2", max_steps=30_000_000)
            assert "Last: " in c2, f"Checkers AI did not reply:\n{c2}"

            h.clear_output()
            h.send_keys("q")
            h.step_until("mr4:/WORK> ", max_steps=8_000_000)

            # 3. ROGUE: launch with deterministic seed, move & wait, quit
            h.clear_output()
            h.send_keys("! ROGUE 42\r")
            r1 = h.step_until("q=Quit", max_steps=20_000_000)
            assert "=== ROGUE for MicroRISC4 ===" in r1
            assert "Flr:1" in r1 and "HP:" in r1 and "@" in r1

            h.clear_output()
            h.send_keys(".")
            r2 = h.step_until("q=Quit", max_steps=16_000_000)
            assert "You wait cautiously" in r2 and "@" in r2

            h.clear_output()
            h.send_keys("d")
            h.step_until("q=Quit", max_steps=16_000_000)

            h.clear_output()
            h.send_keys("q")
            h.step_until("mr4:/WORK> ", max_steps=12_000_000)

            assert_no_pipe_leaks(h)
            assert not h.bad_writes
        finally:
            h.close()


# ------------------------------------------------------------------------------
# Test W.4: Universal --help/-h Usage Across All 26 /BIN Apps, Shell & TUTORIAL
# ------------------------------------------------------------------------------
def test_w4_help_and_tutorial(sd_img: Path) -> None:
    kernel = OS_BUILD / "os_main.bin"
    assert kernel.exists() and sd_img.exists()

    all_apps = [
        "LS", "PS", "CAT", "XI", "FIBERS", "MUL", "ASM", "ACT4C", "ACT4CSH",
        "UI_DEMO", "UI_MON", "UI_MAND", "WC", "GREP", "TAIL", "MORE", "DIFF",
        "FIND", "REBOOT", "MBUILD", "ROFF", "MAN", "G2048", "CHECKERS",
        "ROGUE", "FETCH",
    ]
    with tempfile.TemporaryDirectory() as td:
        h = ThinServerSimHarness(kernel, Path(td), sd_image=sd_img, workers=3)
        try:
            h.step_until("mr4:/WORK> ", max_steps=16_000_000)

            # 1. Shell built-in help and <builtin> --help / -h
            out_h = h.run_cmd("help", expect_prompt="mr4:/WORK> ")
            assert "Mr OS Shell:" in out_h and "! MAN TUTORIAL" in out_h, f"Unexpected help:\n{out_h}"
            out_b = h.run_cmd("ls --help", expect_prompt="mr4:/WORK> ")
            assert "Mr OS Shell:" in out_b, f"ls --help failed:\n{out_b}"
            out_b2 = h.run_cmd("ps -h", expect_prompt="mr4:/WORK> ")
            assert "Mr OS Shell:" in out_b2, f"ps -h failed:\n{out_b2}"

            # 2. Every single /BIN/*.PRG responds cleanly to --help / -h with Usage:
            for idx, app in enumerate(all_apps):
                flag = "--help" if (idx % 2 == 0) else "-h"
                steps = 30_000_000 if app in ("ACT4C", "ACT4CSH", "ASM", "MUL") else 12_000_000
                out = h.run_cmd(f"! {app} {flag}", expect_prompt="mr4:/WORK> ", max_steps=steps)
                assert "Usage:" in out, f"{app} {flag} missing Usage: output:\n{out}"
                # Ensure REBOOT --help did not actually reboot the OS!
                if app == "REBOOT":
                    assert "Rebooting system" not in out, f"REBOOT {flag} triggered reboot!\n{out}"

            # 3. ! MAN lists TUTORIAL and interactive ! MAN -12 TUTORIAL renders cleanly
            out_idx = h.run_cmd("! MAN", expect_prompt="mr4:/WORK> ", max_steps=12_000_000)
            assert "TUTORIAL" in out_idx, f"MAN index missing TUTORIAL:\n{out_idx}"
            h.clear_output()
            h.send_keys("! MAN -12 TUTORIAL\r")
            tut_p1 = h.step_until("--More--", max_steps=16_000_000)
            assert "TUTORIAL(1)" in tut_p1 and "WELCOME TO MR OS" in tut_p1, (
                f"MAN TUTORIAL page 1 failed:\n{tut_p1}"
            )
            h.clear_output()
            h.send_keys("q")
            h.step_until("mr4:/WORK> ", max_steps=12_000_000)

            assert_no_pipe_leaks(h)
            assert not h.bad_writes
        finally:
            h.close()


def main() -> int:
    ap = argparse.ArgumentParser(description="MR4OS Track U Software Tools regression suite")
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
    sd_img = Path(args.sd_image)

    tests = [
        ("u1_ls_wc_grep_tail", test_u1_ls_wc_grep_tail),
        ("u1_diff_and_find", test_u1_diff_and_find),
        ("u1_more_pager", test_u1_more_pager),
        ("u1_reboot_kills_workers", test_u1_reboot_kills_workers),
        ("u2_roff_and_man", test_u2_roff_and_man),
        ("u2_mbuild_incremental", lambda: test_u2_mbuild_incremental(sd_img)),
        ("u3_games", test_u3_games),
        ("w4_help_and_tutorial", lambda: test_w4_help_and_tutorial(sd_img)),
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

    print(f"\nSoftware Tools (Track U) test summary: {passed}/{len(tests)} passed")
    return 0 if passed == len(tests) else 1


if __name__ == "__main__":
    raise SystemExit(main())
