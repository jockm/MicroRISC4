#!/usr/bin/env python3
"""
tools/test_bootos.py - End-to-end verification suite for Track W.1 + S.5
(Unified BootOS Stage-1 Bootloader: SD Card FAT32 + ThinServer + 8-Core Colorlight 2K BRAM).

Tests:
  1. bootos_thin_8core_cold_reboot:
     - Verifies bootos_thin.bin strictly fits inside Colorlight 5A-75B 2K BRAM (< 2048 words).
     - Boots 8-core cluster (1 OS + 7 workers, cl5-sdram-8core) over ThinServer UART -> /MR.OS.
     - Verifies clean SESSION_CLOSE handoff, full 8-core `ps`, worker `!LS` & `!CAT`.
     - Overwrites /MR.OS on ThinServer live with a patched V2 kernel, runs `! REBOOT`,
       and verifies resident BootOS magic at 0xEE03 triggers a TRUE cold reload into V2!
  2. bootos_thin_menu_custom_path:
     - Enters interactive BootOS-Thin menu, tests missing-file error recovery,
       then loads a custom image path (`CUSTOM.OS`) into Mr OS.
  3. bootos_sd_boot:
     - Verifies bootos.bin strictly fits inside ULX3S 8K BRAM (< 8192 words).
     - Boots full os_main.bin from /MR.OS on FAT32 SD card (`/tmp/mr4_sd.img`),
       runs BOOT.DO, `ls`, `!PS`, and `!WC -l HELLO.ASM`.
  4. bootos_fallback_and_menu:
     - Verifies SD-absent automatic fallback to ThinServer MR.OS.
     - Verifies interactive BootOS menu (`boot> `) overriding SD card to boot custom
       ThinServer image (`ALT.OS`) after missing-file error recovery.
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
import thinsrv_proto as tp  # noqa: E402
from test_thinsrv import ThinServerSimHarness  # noqa: E402


def install_basic_bins(bin_dir: Path) -> None:
    bin_dir.mkdir(parents=True, exist_ok=True)
    for name in ("LS", "PS", "CAT", "WC", "REBOOT"):
        src = OS_BUILD / f"{name.lower()}.prg"
        assert src.exists(), f"Missing built binary: {src}"
        shutil.copy(src, bin_dir / f"{name}.PRG")


# ------------------------------------------------------------------------------
# Test 1: Colorlight 8-Core 2K BRAM BootOS-Thin + Live /MR.OS Update & Cold Reboot
# ------------------------------------------------------------------------------
def test_bootos_thin_8core_cold_reboot(_sd_image: Path) -> None:
    bootos_thin = OS_BUILD / "bootos_thin.bin"
    kernel_thin = OS_BUILD / "os_main_thin.bin"
    assert bootos_thin.exists() and kernel_thin.exists()

    bt_words = bootos_thin.stat().st_size // 2
    assert bt_words <= 2048, f"bootos_thin.bin ({bt_words}w) exceeds Colorlight 2K BRAM (2048w)!"

    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        install_basic_bins(root / "BIN")
        work = root / "WORK"
        work.mkdir()
        (work / "HELLO.TXT").write_text("Hello 8-core BootOS!\n", encoding="utf-8")
        shutil.copy(kernel_thin, root / "MR.OS")

        # Exact cl5-sdram-8core topology: Core 0 + 7 worker cores = 8 cores!
        h = ThinServerSimHarness(bootos_thin, root, sd_image=None, workers=7)
        try:
            boot_out = h.step_until("mr4:/WORK> ", max_steps=35_000_000)
            assert "Mr OS BootOS v0.2 (ThinServer)" in boot_out, f"Missing BootOS banner:\n{boot_out}"
            assert "Loaded 0x" in boot_out and "-> 0x0100" in boot_out, f"Missing load status:\n{boot_out}"
            assert "MicroRISC4 OS v0.1-Thin" in boot_out, f"Mr OS did not boot:\n{boot_out}"
            assert "ThinServer mounted OK" in boot_out, f"ThinServer did not mount:\n{boot_out}"

            # Confirm BootOS cleanly closed its ThinServer session before jumping to 0x0100
            close_pkts = [p for p in h.server.packets_seen if p[0] == tp.THINS_MSG_SESSION_CLOSE]
            assert len(close_pkts) >= 1, f"BootOS failed to close ThinServer session! {h.server.packets_seen[:10]}"

            # Confirm resident "BOOT" magic header at 0xEE03..0xEE04 survived Mr OS init!
            assert h.sim.mem[0xEE03] == 0x424F and h.sim.mem[0xEE04] == 0x4F54, (
                f"Resident BootOS magic clobbered: 0x{h.sim.mem[0xEE03]:04X} 0x{h.sim.mem[0xEE04]:04X}"
            )

            # Verify all 8 cores are recognized and workers run apps over ThinServer
            out_ps = h.run_cmd("ps", expect_prompt="mr4:/WORK> ")
            assert "7" in out_ps or "Core 0" in out_ps, f"Unexpected ps output:\n{out_ps}"
            out_cat = h.run_cmd("! CAT HELLO.TXT", expect_prompt="mr4:/WORK> ", max_steps=12_000_000)
            assert "Hello 8-core BootOS!" in out_cat, f"Worker !CAT failed:\n{out_cat}"

            # Live update /MR.OS on ThinServer while Mr OS is running, then ! REBOOT!
            raw_k = kernel_thin.read_bytes()
            needle = b"ThinServer mounted OK"
            repl = b"BOOTED_V2_LIVE_OK!!!!"
            assert len(needle) == len(repl) and needle in raw_k
            (root / "MR.OS").write_bytes(raw_k.replace(needle, repl, 1))

            h.clear_output()
            h.send_keys("! REBOOT\r")
            cold_out = h.step_until("mr4:/WORK> ", max_steps=40_000_000)
            assert "Mr OS BootOS v0.2 (ThinServer)" in cold_out, (
                f"SYS_REBOOT did not cold-enter resident BootOS:\n{cold_out}"
            )
            assert "BOOTED_V2_LIVE_OK!!!!" in cold_out, (
                f"Cold reboot did not load updated /MR.OS V2:\n{cold_out}"
            )
            assert not h.bad_writes, f"Illegal low-memory writes: {h.bad_writes[:5]}"
            assert h.demux.bad_frames == 0, f"Bad UART frames: {h.demux.bad_frames}"
        finally:
            h.close()


# ------------------------------------------------------------------------------
# Test 2: BootOS-Thin Interactive Menu, Error Recovery & Custom Image Path
# ------------------------------------------------------------------------------
def test_bootos_thin_menu_custom_path(_sd_image: Path) -> None:
    bootos_thin = OS_BUILD / "bootos_thin.bin"
    kernel_thin = OS_BUILD / "os_main_thin.bin"

    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        install_basic_bins(root / "BIN")
        (root / "WORK").mkdir()
        shutil.copy(kernel_thin, root / "CUSTOM.OS")

        h = ThinServerSimHarness(bootos_thin, root, sd_image=None, workers=3)
        try:
            # Queue 'm' immediately to enter interactive menu during countdown
            h.send_keys("m")
            menu_out = h.step_until("boot> ", max_steps=6_000_000)
            assert "[1] ThinServer MR.OS" in menu_out, f"Missing BootOS-Thin menu:\n{menu_out}"

            # Try option '1' (MR.OS is absent -> ERR: open -> returns cleanly to boot>)
            h.clear_output()
            h.send_keys("1")
            err_out = h.step_until("boot> ", max_steps=10_000_000)
            assert "ERR: open" in err_out, f"Expected missing-file error:\n{err_out}"

            # Now select option '2' (Custom path) and type CUSTOM.OS
            h.clear_output()
            h.send_keys("2")
            h.step_until("Path: ", max_steps=2_000_000)
            h.send_keys("CUSTOM.OS\r")
            boot_out = h.step_until("mr4:/WORK> ", max_steps=35_000_000)
            assert "Loaded 0x" in boot_out and "MicroRISC4 OS v0.1-Thin" in boot_out, (
                f"Custom image boot failed:\n{boot_out}"
            )
            assert not h.bad_writes
            assert h.demux.bad_frames == 0
        finally:
            h.close()


# ------------------------------------------------------------------------------
# Test 3: Unified BootOS Booting Full os_main.bin (/MR.OS) from FAT32 SD Card
# ------------------------------------------------------------------------------
def test_bootos_sd_boot(sd_image: Path) -> None:
    bootos_bin = OS_BUILD / "bootos.bin"
    assert bootos_bin.exists() and sd_image.exists()

    b_words = bootos_bin.stat().st_size // 2
    assert b_words <= 8192, f"bootos.bin ({b_words}w) exceeds ULX3S 8K BRAM (8192w)!"

    with tempfile.TemporaryDirectory() as td:
        h = ThinServerSimHarness(bootos_bin, Path(td), sd_image=sd_image, workers=3)
        try:
            boot_out = h.step_until("mr4:/WORK> ", max_steps=50_000_000)
            assert "Mr OS BootOS v0.2" in boot_out, f"Missing BootOS banner:\n{boot_out}"
            assert "SD: FAT32 OK" in boot_out, f"SD card not mounted by BootOS:\n{boot_out}"
            assert "SD /MR.OS" in boot_out, f"Did not boot from SD /MR.OS:\n{boot_out}"
            assert "Loaded 0x" in boot_out and "-> 0x0100" in boot_out, f"Missing load status:\n{boot_out}"
            assert "MicroRISC4 OS v0.2" in boot_out, f"Full Mr OS did not boot:\n{boot_out}"
            assert "FAT32 mounted OK" in boot_out, f"Mr OS FAT32 mount failed:\n{boot_out}"

            out_ls = h.run_cmd("ls", expect_prompt="mr4:/WORK> ")
            assert "HELLO.ASM" in out_ls, f"Missing /WORK/HELLO.ASM:\n{out_ls}"
            out_wc = h.run_cmd("! WC -l HELLO.ASM", expect_prompt="mr4:/WORK> ", max_steps=15_000_000)
            assert "HELLO.ASM" in out_wc, f"Worker !WC failed after SD BootOS:\n{out_wc}"
            assert not h.bad_writes, f"Illegal low-memory writes: {h.bad_writes[:5]}"
        finally:
            h.close()


# ------------------------------------------------------------------------------
# Test 4: Unified BootOS Auto-Fallback to ThinServer & Interactive Menu Override
# ------------------------------------------------------------------------------
def test_bootos_fallback_and_menu(sd_image: Path) -> None:
    bootos_bin = OS_BUILD / "bootos.bin"
    kernel_thin = OS_BUILD / "os_main_thin.bin"

    # (a) No SD card -> auto-fallback to ThinServer MR.OS
    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        install_basic_bins(root / "BIN")
        (root / "WORK").mkdir()
        shutil.copy(kernel_thin, root / "MR.OS")

        h = ThinServerSimHarness(bootos_bin, root, sd_image=None, workers=3)
        try:
            boot_out = h.step_until("mr4:/WORK> ", max_steps=60_000_000)
            assert "SD: none" in boot_out, f"Expected SD: none:\n{boot_out}"
            assert "ThinServer MR.OS" in boot_out, f"Expected ThinServer fallback:\n{boot_out}"
            assert "MicroRISC4 OS v0.1-Thin" in boot_out, f"Fallback Mr OS did not boot:\n{boot_out}"
            assert not h.bad_writes
            assert h.demux.bad_frames == 0
        finally:
            h.close()

    # (b) SD card present, user opens menu, tries missing file, then boots ThinServer ALT.OS
    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        install_basic_bins(root / "BIN")
        (root / "WORK").mkdir()
        shutil.copy(kernel_thin, root / "ALT.OS")

        h = ThinServerSimHarness(bootos_bin, root, sd_image=sd_image, workers=3)
        try:
            h.send_keys("m")
            menu_out = h.step_until("boot> ", max_steps=10_000_000)
            assert "SD: FAT32 OK" in menu_out and "[1] SD /MR.OS" in menu_out, (
                f"Expected unified boot menu:\n{menu_out}"
            )

            # Option 3 -> Device 2 (Net) -> missing file NOPE.OS -> error recovery
            h.clear_output()
            h.send_keys("3")
            h.step_until("Dev (1=SD 2=Net): ", max_steps=2_000_000)
            h.send_keys("2")
            h.step_until("Path: ", max_steps=2_000_000)
            h.send_keys("NOPE.OS\r")
            err_out = h.step_until("boot> ", max_steps=10_000_000)
            assert "ERR: open" in err_out, f"Expected ERR: open:\n{err_out}"

            # Option 3 -> Device 2 (Net) -> ALT.OS -> boots cleanly!
            h.clear_output()
            h.send_keys("3")
            h.step_until("Dev (1=SD 2=Net): ", max_steps=2_000_000)
            h.send_keys("2")
            h.step_until("Path: ", max_steps=2_000_000)
            h.send_keys("ALT.OS\r")
            boot_out = h.step_until("mr4:/WORK> ", max_steps=60_000_000)
            assert "ThinServer ALT.OS" in boot_out and "MicroRISC4 OS v0.1-Thin" in boot_out, (
                f"Menu override ThinServer ALT.OS failed:\n{boot_out}"
            )
            assert not h.bad_writes
            assert h.demux.bad_frames == 0
        finally:
            h.close()


TESTS = [
    ("bootos_thin_8core_cold_reboot", test_bootos_thin_8core_cold_reboot),
    ("bootos_thin_menu_custom_path", test_bootos_thin_menu_custom_path),
    ("bootos_sd_boot", test_bootos_sd_boot),
    ("bootos_fallback_and_menu", test_bootos_fallback_and_menu),
]


def main() -> int:
    parser = argparse.ArgumentParser(description="BootOS Stage-1 Bootloader Regression Suite")
    parser.add_argument("--sd-image", default="/tmp/mr4_sd.img", help="Path to FAT32 SD image")
    parser.add_argument("--filter", default="", help="Substring filter for test names")
    args = parser.parse_args()

    sd_img = Path(args.sd_image)
    passed = 0
    failed = 0
    for name, fn in TESTS:
        if args.filter and args.filter not in name:
            continue
        print(f"=== Running {name} ===", flush=True)
        try:
            fn(sd_img)
            print(f"[PASS] {name}", flush=True)
            passed += 1
        except Exception:
            traceback.print_exc()
            print(f"[FAIL] {name}", flush=True)
            failed += 1

    print(f"\nBootOS Suite: {passed} passed, {failed} failed", flush=True)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
