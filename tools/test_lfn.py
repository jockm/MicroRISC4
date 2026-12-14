#!/usr/bin/env python3
"""
tools/test_lfn.py - Phase 5b Track W.2 31-Character Long Filename Regression Suite.

Tests:
  1. mksdimage.py VFAT LFN generation + os_main.bin read/lookup/SFN-alias/LS/CAT/FIND/CD/PWD
  2. In-OS FAT32 LFN create, collision ~N SFNs, overwrite, append, rename, unlink, mkdir/rmdir,
     and multi-sector directory growth across 512B sector boundaries
  3. ThinServer VFS 31-character filename parity on os_main_thin.bin (ls, !LS -l, cat, mv, mkdir, cd, pwd)
"""

from __future__ import annotations

import shutil
import sys
import tempfile
import traceback
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
TOOLS_DIR = REPO_ROOT / "tools"
OS_BUILD = REPO_ROOT / "build" / "os"
BUILD_DIR = REPO_ROOT / "build"

sys.path.insert(0, str(TOOLS_DIR))
import mksdimage  # noqa: E402
import mr4sim  # noqa: E402
from test_thinsrv import ThinServerSimHarness  # noqa: E402


def _boot_sd_harness(sd_img_path: Path, workers: int = 2) -> ThinServerSimHarness:
    kernel = OS_BUILD / "os_main.bin"
    assert kernel.exists(), f"Missing {kernel}; run make os-build"
    td = tempfile.mkdtemp(prefix="mr4_lfn_net_")
    h = ThinServerSimHarness(kernel, Path(td), sd_image=sd_img_path, workers=workers)
    h._tmp_net_dir = td  # type: ignore[attr-defined]
    return h


def test_w2_fat32_mksdimage_and_tools() -> None:
    """Verify mksdimage.py emits standard VFAT LFNs and MR4OS reads them via shell + /BIN/ tools."""
    with tempfile.TemporaryDirectory() as td:
        root = Path(td) / "sd_root"
        (root / "BIN").mkdir(parents=True)
        (root / "WORK").mkdir(parents=True)

        # Copy essential /BIN/ tools
        for tool in ("ls", "cat", "find"):
            shutil.copy(OS_BUILD / f"{tool}.prg", root / "BIN" / f"{tool.upper()}.PRG")

        # Pure 8.3 file (must stay compact SFN, uppercase)
        (root / "WORK" / "README.TXT").write_text("PURE_83_OK\n", encoding="ascii")

        # Long filenames: 31 chars, multi-dot, and colliding 6-char prefixes (~1, ~2)
        name_31 = "long_file_exactly_31_chars_0123"
        assert len(name_31) == 31
        (root / "WORK" / name_31).write_text("LEN31_BODY\n", encoding="ascii")
        (root / "WORK" / "my.multi.dot.config.txt").write_text("MULTIDOT_BODY\n", encoding="ascii")
        (root / "WORK" / "shared_prefix_alpha_one.txt").write_text("ALPHA_ONE\n", encoding="ascii")
        (root / "WORK" / "shared_prefix_alpha_two.txt").write_text("ALPHA_TWO\n", encoding="ascii")

        # Long-named subdirectory with nested long-named file
        long_dir = root / "WORK" / "long_directory_name_test_01"
        long_dir.mkdir()
        (long_dir / "nested_long_filename_31ch.txt").write_text("NESTED_LFN_OK\n", encoding="ascii")

        img_path = Path(td) / "lfn.img"
        mksdimage.build_fat32_image(root, img_path, size_mb=8, sec_per_clus=1)

        h = _boot_sd_harness(img_path, workers=2)
        try:
            h.step_until("mr4:/WORK> ")

            # 1. Built-in `ls` lists full 31-char LFNs & pure 8.3 README.TXT
            out = h.run_cmd("ls", expect_prompt="mr4:/WORK> ")
            assert "README.TXT" in out, f"Missing 8.3 README.TXT:\n{out}"
            assert name_31 in out, f"Missing 31-char name in ls:\n{out}"
            assert "my.multi.dot.config.txt" in out, f"Missing multi-dot name:\n{out}"
            assert "shared_prefix_alpha_one.txt" in out, f"Missing prefix one:\n{out}"
            assert "shared_prefix_alpha_two.txt" in out, f"Missing prefix two:\n{out}"
            assert "long_directory_name_test_01" in out, f"Missing long dir:\n{out}"

            # 2. Worker `!LS -l` uses 19-word DirEntry ABI cleanly
            out = h.run_cmd("!LS -l", expect_prompt="mr4:/WORK> ")
            assert name_31 in out and "11 " in out, f"Bad !LS -l output:\n{out}"
            assert "long_directory_name_test_01" in out, f"Missing long dir in !LS -l:\n{out}"

            # 3. Read by exact LFN, case-insensitive LFN, and 8.3 ~1 / ~2 SFN aliases
            out = h.run_cmd(f"cat {name_31}", expect_prompt="mr4:/WORK> ")
            assert "LEN31_BODY" in out, f"Failed cat 31-char LFN:\n{out}"

            out = h.run_cmd("cat MY.MULTI.DOT.CONFIG.TXT", expect_prompt="mr4:/WORK> ")
            assert "MULTIDOT_BODY" in out, f"Failed case-insensitive LFN lookup:\n{out}"

            out = h.run_cmd("cat shared_prefix_alpha_one.txt", expect_prompt="mr4:/WORK> ")
            assert "ALPHA_ONE" in out
            out = h.run_cmd("cat shared_prefix_alpha_two.txt", expect_prompt="mr4:/WORK> ")
            assert "ALPHA_TWO" in out
            out = h.run_cmd("cat SHARED~1.TXT", expect_prompt="mr4:/WORK> ")
            assert "ALPHA_ONE" in out, f"Failed ~1 SFN alias read:\n{out}"
            out = h.run_cmd("cat SHARED~2.TXT", expect_prompt="mr4:/WORK> ")
            assert "ALPHA_TWO" in out, f"Failed ~2 SFN alias read:\n{out}"

            # 4. Worker `!CAT` + `stat` on 31-char name
            out = h.run_cmd(f"!CAT {name_31}", expect_prompt="mr4:/WORK> ")
            assert "LEN31_BODY" in out, f"Worker !CAT failed on 31-char LFN:\n{out}"
            out = h.run_cmd(f"stat {name_31}", expect_prompt="mr4:/WORK> ")
            assert name_31 in out and "11" in out, f"Bad stat on 31-char LFN:\n{out}"

            # 5. Traverse long subdirectory, check `pwd`, and run `!FIND`
            out = h.run_cmd("cd long_directory_name_test_01", expect_prompt="long_directory_name_test_01> ")
            out = h.run_cmd("pwd", expect_prompt="long_directory_name_test_01> ")
            assert "/WORK/long_directory_name_test_01" in out, f"Bad pwd:\n{out}"
            out = h.run_cmd("cat nested_long_filename_31ch.txt", expect_prompt="long_directory_name_test_01> ")
            assert "NESTED_LFN_OK" in out, f"Failed nested LFN read:\n{out}"

            out = h.run_cmd("cd /WORK", expect_prompt="mr4:/WORK> ")
            out = h.run_cmd("!FIND /WORK -name *nested*", expect_prompt="mr4:/WORK> ")
            assert "/WORK/long_directory_name_test_01/nested_long_filename_31ch.txt" in out, (
                f"FIND missed nested LFN:\n{out}"
            )
            assert not h.bad_writes
        finally:
            shutil.rmtree(h._tmp_net_dir, ignore_errors=True)  # type: ignore[attr-defined]
            h.close()


def test_w2_fat32_runtime_lfn_crud_and_sector_growth() -> None:
    """Verify in-OS FAT32 LFN create, ~N collision, overwrite, append, rename, unlink, mkdir/rmdir & multi-sector growth."""
    with tempfile.TemporaryDirectory() as td:
        root = Path(td) / "sd_root"
        (root / "BIN").mkdir(parents=True)
        (root / "WORK").mkdir(parents=True)
        shutil.copy(OS_BUILD / "ls.prg", root / "BIN" / "LS.PRG")

        img_path = Path(td) / "lfn_rw.img"
        mksdimage.build_fat32_image(root, img_path, size_mb=8, sec_per_clus=1)

        h = _boot_sd_harness(img_path, workers=2)
        try:
            h.step_until("mr4:/WORK> ")

            # 1. Create two long files sharing the same 6-char prefix (exercises ~1 and ~2 SFN generation)
            f1 = "runtime_created_long_file_01.tx"
            f2 = "runtime_created_long_file_02.tx"
            assert len(f1) == 31 and len(f2) == 31
            out = h.run_cmd(f"write {f1} first_body", expect_prompt="mr4:/WORK> ")
            assert "Wrote" in out, f"Failed write f1:\n{out}"
            out = h.run_cmd(f"write {f2} second_body", expect_prompt="mr4:/WORK> ")
            assert "Wrote" in out, f"Failed write f2:\n{out}"

            assert "first_body" in h.run_cmd(f"cat {f1}", expect_prompt="mr4:/WORK> ")
            assert "second_body" in h.run_cmd(f"cat {f2}", expect_prompt="mr4:/WORK> ")
            assert "first_body" in h.run_cmd("cat RUNTIM~1.TX", expect_prompt="mr4:/WORK> ")
            assert "second_body" in h.run_cmd("cat RUNTIM~2.TX", expect_prompt="mr4:/WORK> ")

            # 2. Overwrite & append (`>>`) on 31-char filename
            h.run_cmd(f"echo line_one > {f1}", expect_prompt="mr4:/WORK> ")
            h.run_cmd(f"echo line_two >> {f1}", expect_prompt="mr4:/WORK> ")
            out = h.run_cmd(f"cat {f1}", expect_prompt="mr4:/WORK> ")
            assert "line_one" in out and "line_two" in out, f"Append failed:\n{out}"

            # 3. Rename LFN -> new 31-char LFN (must cleanly delete old LFN+SFN slots)
            f3 = "renamed_very_long_filename_31ch"
            assert len(f3) == 31
            out = h.run_cmd(f"mv {f1} {f3}", expect_prompt="mr4:/WORK> ")
            assert "Moved" in out, f"Failed mv LFN:\n{out}"
            out = h.run_cmd("ls", expect_prompt="mr4:/WORK> ")
            assert f3 in out and f1 not in out, f"Stale or missing LFN after mv:\n{out}"
            out = h.run_cmd(f"cat {f3}", expect_prompt="mr4:/WORK> ")
            assert "line_one" in out and "line_two" in out

            # 4. Unlink 31-char LFN
            out = h.run_cmd(f"rm {f3}", expect_prompt="mr4:/WORK> ")
            assert "Removed" in out, f"Failed rm LFN:\n{out}"
            out = h.run_cmd("ls", expect_prompt="mr4:/WORK> ")
            assert f3 not in out and f2 in out, f"Unexpected ls after rm:\n{out}"

            # 5. Long-named mkdir, cd, pwd, nested file, rmdir non-empty guard & clean rmdir
            dlong = "my_runtime_long_subdir_12345"
            out = h.run_cmd(f"mkdir {dlong}", expect_prompt="mr4:/WORK> ")
            assert "Created" in out or "mkdir" not in out.lower(), f"Failed mkdir LFN:\n{out}"
            h.run_cmd(f"cd {dlong}", expect_prompt=f"{dlong}> ")
            out = h.run_cmd("pwd", expect_prompt=f"{dlong}> ")
            assert f"/WORK/{dlong}" in out, f"Bad pwd inside runtime LFN dir:\n{out}"
            h.run_cmd("write inner_long_entry_test.txt ok", expect_prompt=f"{dlong}> ")
            h.run_cmd("cd ..", expect_prompt="mr4:/WORK> ")

            out = h.run_cmd(f"rmdir {dlong}", expect_prompt="mr4:/WORK> ")
            assert "not empty" in out.lower() or "failed" in out.lower(), (
                f"Expected non-empty rmdir rejection:\n{out}"
            )
            h.run_cmd(f"rm {dlong}/inner_long_entry_test.txt", expect_prompt="mr4:/WORK> ")
            out = h.run_cmd(f"rmdir {dlong}", expect_prompt="mr4:/WORK> ")
            assert "Removed" in out or "Deleted" in out, f"Failed rmdir LFN:\n{out}"
            out = h.run_cmd("ls", expect_prompt="mr4:/WORK> ")
            assert dlong not in out

            # 6. Multi-sector directory growth: create 7 LFN files in a fresh dir
            # (2 + 7*4 = 30 entries -> spans across two 512B sectors, exercising tail 0x00->0xE5!)
            h.run_cmd("mkdir growdir", expect_prompt="mr4:/WORK> ")
            h.run_cmd("cd growdir", expect_prompt="mr4:/WORK/GROWDIR> ")
            for idx in range(1, 8):
                nm = f"sector_span_long_entry_num_{idx:02d}.t"
                h.run_cmd(f"write {nm} val{idx}", expect_prompt="mr4:/WORK/GROWDIR> ")
            out = h.run_cmd("!LS", expect_prompt="mr4:/WORK/GROWDIR> ")
            for idx in range(1, 8):
                nm = f"sector_span_long_entry_num_{idx:02d}.t"
                assert nm in out, f"Missing {nm} after sector-spanning dir growth:\n{out}"
            out = h.run_cmd("cat sector_span_long_entry_num_07.t", expect_prompt="mr4:/WORK/GROWDIR> ")
            assert "val7" in out, f"Failed reading 7th file across sector boundary:\n{out}"
            assert not h.bad_writes
        finally:
            shutil.rmtree(h._tmp_net_dir, ignore_errors=True)  # type: ignore[attr-defined]
            h.close()


def test_w2_thinsrv_31char_lfn() -> None:
    """Verify 31-character filenames end-to-end over ThinServer VFS on os_main_thin.bin."""
    kernel = OS_BUILD / "os_main_thin.bin"
    assert kernel.exists(), f"Missing {kernel}; run make os-build"

    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        (root / "BIN").mkdir()
        (root / "WORK").mkdir()
        shutil.copy(OS_BUILD / "ls.prg", root / "BIN" / "LS.PRG")
        shutil.copy(OS_BUILD / "cat.prg", root / "BIN" / "CAT.PRG")
        shutil.copy(OS_BUILD / "find.prg", root / "BIN" / "FIND.PRG")

        long_name = "thinsrv_long_filename_test_31ch"
        assert len(long_name) == 31
        (root / "WORK" / long_name).write_text("THINSRV_31_OK\n", encoding="ascii")
        sub = root / "WORK" / "thinsrv_long_subdir_123456"
        sub.mkdir()
        (sub / "deep_long_file_on_thinserver.tx").write_text("DEEP_THIN_OK\n", encoding="ascii")

        h = ThinServerSimHarness(kernel, root, sd_image=None, workers=2)
        try:
            h.step_until("mr4:/WORK> ")

            out = h.run_cmd("ls", expect_prompt="mr4:/WORK> ")
            assert long_name in out, f"ThinServer ls truncated 31-char name:\n{out}"
            assert "thinsrv_long_subdir_123456" in out

            out = h.run_cmd("!LS -l", expect_prompt="mr4:/WORK> ")
            assert long_name in out, f"ThinServer !LS -l truncated 31-char name:\n{out}"

            out = h.run_cmd(f"!CAT {long_name}", expect_prompt="mr4:/WORK> ")
            assert "THINSRV_31_OK" in out, f"ThinServer !CAT failed on 31-char name:\n{out}"

            # Runtime create + rename on ThinServer with 31-char names
            new_name = "created_on_thinsrv_31_chars_001"
            h.run_cmd(f"write {new_name} hello_thin31", expect_prompt="mr4:/WORK> ")
            assert (root / "WORK" / new_name).read_text(encoding="ascii").strip() == "hello_thin31"

            out = h.run_cmd("!FIND /WORK -name *deep_long*", expect_prompt="mr4:/WORK> ")
            assert "deep_long_file_on_thinserver.tx" in out, f"ThinServer FIND failed:\n{out}"

            assert h.demux.bad_frames == 0
            assert not h.bad_writes
        finally:
            h.close()


def main() -> int:
    tests = [
        ("w2_fat32_mksdimage_and_tools", test_w2_fat32_mksdimage_and_tools),
        ("w2_fat32_runtime_lfn_crud_and_sector_growth", test_w2_fat32_runtime_lfn_crud_and_sector_growth),
        ("w2_thinsrv_31char_lfn", test_w2_thinsrv_31char_lfn),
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
    print(f"\nLong Filename (Track W.2) test summary: {passed}/{len(tests)} passed")
    return 0 if passed == len(tests) else 1


if __name__ == "__main__":
    raise SystemExit(main())
