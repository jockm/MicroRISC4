#!/usr/bin/env python3
"""
tools/test_xi.py - End-to-End Track H.1 Regression Suite for MR4OS & `xi` Editor.

Verifies:
  1. Default boot into `/WORK`, `/BIN/BOOT.DO` autorun, and dynamic `mr4:<cwd>> ` prompt
  2. `xi` creating `/WORK/NOTE.TXT`:
     - Row-24 status bar (`\\x1b[24;1H`, never overwriting text row 17)
     - Insert mode (`i`), newline, `Esc`
     - Open-line-below (`o`) on non-last line (inserts blank line below & places cursor on it)
     - PageDown (`\\x1b[6~`) on short (<23-line) file (no unsigned underflow past EOF)
     - Yank (`yy`), paste (`p`), undo (`u`)
     - Immediate `:` prompt rendering + `:wq` save & exit
     - Exact file contents verified on disk via `cat NOTE.TXT`
  3. `xi` odd-byte-length file preservation (`/WORK/ODD.TXT`, 7 bytes `abc\\n123`):
     - Re-open + save via `ZZ`, verify zero NUL padding corruption (exact 7 bytes!)
"""

import struct
import subprocess
import sys
import tempfile
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
TOOLS_DIR = REPO_ROOT / "tools"
LIB_DIR = REPO_ROOT / "lib"

sys.path.insert(0, str(TOOLS_DIR))
import mr4sim  # noqa: E402


def compile_and_assemble(
    src_path: Path,
    out_bin: Path,
    *,
    org: int | None = None,
    nopreamble: bool = False,
    sparsebin: bool = False,
) -> None:
    asm_path = out_bin.with_suffix(".asm")
    cmd_c = [
        sys.executable,
        str(TOOLS_DIR / "act4c.py"),
        str(src_path),
        "-o",
        str(asm_path),
        "-I",
        str(LIB_DIR),
    ]
    if org is not None:
        cmd_c.extend(["--org", hex(org)])
    if nopreamble:
        cmd_c.append("--nopreamble")
    res = subprocess.run(cmd_c, capture_output=True, text=True)
    if res.returncode != 0:
        raise RuntimeError(f"act4c failed on {src_path}:\n{res.stdout}\n{res.stderr}")

    cmd_a = [
        sys.executable,
        str(TOOLS_DIR / "mr4asm.py"),
        "-I",
        str(LIB_DIR),
        str(asm_path),
        "-o",
        str(out_bin),
    ]
    if sparsebin:
        cmd_a.append("--sparsebin")
    res_a = subprocess.run(cmd_a, capture_output=True, text=True)
    if res_a.returncode != 0:
        raise RuntimeError(f"mr4asm failed on {asm_path}:\n{res_a.stdout}\n{res_a.stderr}")


def read_fat32_file(image: bytes | bytearray, path: str) -> bytes:
    part_lba = struct.unpack_from("<I", image, 454)[0]
    bpb = image[part_lba * 512 : (part_lba + 1) * 512]
    spc = bpb[13]
    reserved = struct.unpack_from("<H", bpb, 14)[0]
    num_fats = bpb[16]
    fat_size = struct.unpack_from("<I", bpb, 36)[0]
    root_cluster = struct.unpack_from("<I", bpb, 44)[0]
    fat_offset = (part_lba + reserved) * 512
    data_lba = part_lba + reserved + num_fats * fat_size

    def next_cluster(c: int) -> int:
        return struct.unpack_from("<I", image, fat_offset + c * 4)[0] & 0x0FFFFFFF

    def find_entry(dir_cluster: int, comp: str) -> bytes:
        base, _, ext = comp.upper().partition(".")
        short_name = (base[:8].ljust(8) + ext[:3].ljust(3)).encode("ascii")
        c = dir_cluster
        while 2 <= c < 0x0FFFFFF8:
            off = (data_lba + (c - 2) * spc) * 512
            for pos in range(0, spc * 512, 32):
                ent = image[off + pos : off + pos + 32]
                if ent[0] == 0:
                    break
                if ent[0] == 0xE5 or ent[11] == 0x0F:
                    continue
                if ent[:11] == short_name:
                    return ent
            c = next_cluster(c)
        raise AssertionError(f"FAT32 entry not found: {comp}")

    dir_c = root_cluster
    ent = b""
    parts = [p for p in path.split("/") if p]
    for i, comp in enumerate(parts):
        ent = find_entry(dir_c, comp)
        if i + 1 < len(parts):
            dir_c = (struct.unpack_from("<H", ent, 20)[0] << 16) | struct.unpack_from("<H", ent, 26)[0]
    size = struct.unpack_from("<I", ent, 28)[0]
    first_c = (struct.unpack_from("<H", ent, 20)[0] << 16) | struct.unpack_from("<H", ent, 26)[0]
    out = bytearray()
    c = first_c
    while 2 <= c < 0x0FFFFFF8 and len(out) < size:
        off = (data_lba + (c - 2) * spc) * 512
        out.extend(image[off : off + spc * 512])
        c = next_cluster(c)
    return bytes(out[:size])


def main() -> int:
    with tempfile.TemporaryDirectory(prefix="mr4_xi_test_") as d:
        tmp = Path(d)
        os_bin = tmp / "os_main.bin"
        compile_and_assemble(REPO_ROOT / "mr4src/act4/os/os_main.a4", os_bin, org=0x0200)

        worker_bin = tmp / "worker_stub.bin"
        subprocess.run(
            [
                sys.executable,
                str(TOOLS_DIR / "mr4asm.py"),
                "-I",
                str(LIB_DIR),
                str(REPO_ROOT / "mr4src/asm/worker_stub.asm"),
                "-o",
                str(worker_bin),
            ],
            check=True,
            capture_output=True,
        )

        sd_root = tmp / "sd_root"
        bin_dir = sd_root / "BIN"
        work_dir = sd_root / "WORK"
        bin_dir.mkdir(parents=True)
        work_dir.mkdir(parents=True)

        compile_and_assemble(
            REPO_ROOT / "mr4src/act4/apps/xi.a4",
            bin_dir / "XI.PRG",
            org=0x0400,
            nopreamble=True,
            sparsebin=True,
        )
        compile_and_assemble(
            REPO_ROOT / "mr4src/act4/apps/cat.a4",
            bin_dir / "CAT.PRG",
            org=0x0400,
            nopreamble=True,
            sparsebin=True,
        )
        (bin_dir / "BOOT.DO").write_text("echo H1_BOOT_DO_OK\n", encoding="utf-8")
        (work_dir / "ODD.TXT").write_bytes(b"abc\n123")  # exact 7 bytes (odd length!)

        sd_img = tmp / "xi_sd.img"
        subprocess.run(
            [
                sys.executable,
                str(TOOLS_DIR / "mksdimage.py"),
                str(sd_root),
                "-o",
                str(sd_img),
                "--size-mb",
                "16",
            ],
            check=True,
            capture_output=True,
        )

        os_sim = mr4sim.MicroRISC4Sim(core_id=0)
        os_sim.sd_card = mr4sim.SpiSdCard(sd_img.read_bytes())
        os_sim.load_binary(str(os_bin))
        os_sim.pc = 0x0100
        os_sim._poll_stdin = lambda: None

        worker = mr4sim.MicroRISC4Sim(core_id=1)
        worker.load_binary(str(worker_bin))
        worker.pc = 0x0100
        worker._poll_stdin = lambda: None

        fab = mr4sim.connect_os_worker(os_sim, worker)

        uart_out: list[str] = []
        orig_write = os_sim.write_mem

        def cap_write(addr: int, val: int):
            if (addr & 0xFFFF) == mr4sim.ADDR_UART_TX:
                uart_out.append(chr(val & 0xFF))
                return
            orig_write(addr, val)

        os_sim.write_mem = cap_write

        def run_until(substr: str, max_steps: int = 8000000) -> str:
            start = len(uart_out)
            for _ in range(max_steps):
                os_sim.step()
                worker.step()
                fab.flush_pending()
                s = "".join(uart_out[start:])
                if substr in s:
                    return s
            raise AssertionError(f"Timeout waiting for {substr!r}. Got:\n{''.join(uart_out[start:])!r}")

        def send_keys(seq: str):
            for ch in seq:
                os_sim.rx_queue.append(ord(ch))

        def feed_and_wait(seq: str, expect: str, max_steps: int = 4000000) -> str:
            send_keys(seq)
            return run_until(expect, max_steps=max_steps)

        # 1. Verify /WORK default cwd + /BIN/BOOT.DO autorun + cwd prompt
        boot_out = run_until("mr4:/WORK> ", max_steps=4000000)
        assert "H1_BOOT_DO_OK" in boot_out, f"BOOT.DO did not run at boot: {boot_out!r}"
        cd_out = feed_and_wait("cd /BIN\n", "mr4:/BIN> ")
        assert "mr4:/BIN> " in cd_out
        feed_and_wait("cd /WORK\n", "mr4:/WORK> ")
        print("[PASS] 1/3 Boot into /WORK, /BIN/BOOT.DO autorun, and dynamic mr4:<cwd>> prompt")

        # 2. Launch `! xi NOTE.TXT` and exercise edit, `o`, `PgDn`, `yy/p/u`, `:wq`
        xi_start = feed_and_wait("! xi NOTE.TXT\n", "\x1b[24;1H\x1b[KNew file NOTE.TXT 1:1", max_steps=25000000)
        assert "\x1b[17;1H\x1b[KNew file" not in xi_start, "Status bar erroneously rendered on row 17!"

        # Insert "line1\nline3"
        feed_and_wait("i", "-- INSERT --")
        for ch in "line1\rline3":
            feed_and_wait(ch, "-- INSERT --")
        feed_and_wait("\x1b", "NORMAL NOTE.TXT 2:6")

        # Move up to line 1, open line below (`o`), insert "line2"
        feed_and_wait("\x1b[A", "NORMAL NOTE.TXT 1:6")
        feed_and_wait("o", "-- INSERT -- NOTE.TXT 2:1")
        for ch in "line2":
            feed_and_wait(ch, "-- INSERT --")
        feed_and_wait("\x1b", "NORMAL NOTE.TXT 2:6")

        # Test PgDn on short 3-line file (must clamp to line 3, never jump to line 24!)
        pgdn_out = feed_and_wait("\x1b[6~", "NORMAL NOTE.TXT 3:")
        assert "3:" in pgdn_out and "24:" not in pgdn_out, f"PgDn underflowed on short file: {pgdn_out!r}"

        # Test yy + p + u (yank line 3, paste, then undo!)
        feed_and_wait("yy", "Yanked NOTE.TXT")
        feed_and_wait("p", "NOTE.TXT 4:1")
        feed_and_wait("u", "Undone NOTE.TXT 3:")

        # Test immediate `:` prompt rendering and `:wq` save & exit
        colon_out = feed_and_wait(":", "\x1b[24;1H\x1b[K:")
        assert "\x1b[24;1H\x1b[K:" in colon_out
        feed_and_wait("wq\r", "mr4:/WORK> ", max_steps=15000000)

        note_bytes = read_fat32_file(os_sim.sd_card.image, "/WORK/NOTE.TXT")
        assert note_bytes == b"line1\nline2\nline3", (
            f"NOTE.TXT content mismatch: expected b'line1\\nline2\\nline3', got {note_bytes!r}"
        )
        print(f"[PASS] 2/3 xi interactive edit/o/PgDn/yy-p-u/:wq saved exact {len(note_bytes)} bytes")

        # 3. Open odd-length 7-byte file ODD.TXT, save via ZZ, verify zero NUL corruption!
        feed_and_wait("! xi ODD.TXT\n", "\x1b[24;1H\x1b[KNORMAL ODD.TXT 1:1", max_steps=25000000)
        feed_and_wait("ZZ", "mr4:/WORK> ", max_steps=15000000)
        odd_bytes = read_fat32_file(os_sim.sd_card.image, "/WORK/ODD.TXT")
        assert odd_bytes == b"abc\n123", (
            f"ODD.TXT corrupted on load/save: expected b'abc\\n123' (7B), got {odd_bytes!r} ({len(odd_bytes)}B)"
        )
        print(f"[PASS] 3/3 xi odd-length file round-trip preserved exact {len(odd_bytes)} bytes (no NUL padding)")

    print("\n=== ALL 3/3 TRACK H.1 (xi + /WORK + BOOT.DO + CWD PROMPT) TESTS PASSED ===")
    return 0


if __name__ == "__main__":
    sys.exit(main())
