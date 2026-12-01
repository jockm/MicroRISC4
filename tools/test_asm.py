#!/usr/bin/env python3
"""
tools/test_asm.py - End-to-End Track H.3 Self-Hosting Dev Workflow & Resident
Assembler (`mr4src/act4/apps/asm.a4`) Regression Suite.

Verifies:
  1. On-board `ASM.PRG` assembles `sdcard/WORK/HELLO.ASM` bit-exact vs host
     `mr4asm.py --sparsebin`, and `! HELLO.PRG` executes cleanly on Worker Core 1.
  2. Full on-board self-hosting dev workflow (`xi` -> `ASM.PRG` -> execute):
     - Edit `SELF.ASM` inside `xi` (inserting `CH:` H-suffix label and
       `LD R0, (1 + 1)` parenthesized immediate, exercising ALU, branches,
       forward/backward labels, and OS syscalls), save via `:wq`.
     - Assemble on-board with `! ASM.PRG SELF.ASM SELF.PRG`, confirm bit-exact
       parity with `mr4asm.py --sparsebin`.
     - Run `! SELF.PRG` directly on Worker Core 1 and verify live output
       `SELF_HOST_OK` + exit status 0.
  3. Comprehensive resident assembler diagnostics:
     - undefined symbol (`ERR_SYM.ASM`), duplicate symbol (`ERR_DUP.ASM`),
       invalid register (`ERR_REG.ASM`: `LD (R9), R1`), out-of-range immediate
       (`ERR_IMM.ASM`: `LD R0, 16`), missing input file (`NO_FILE.ASM`).
"""

import concurrent.futures
import os
import shutil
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
) -> Path:
    asm_path = out_bin.with_suffix(".asm")
    lst_path = out_bin.with_suffix(".lst")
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
        "-l",
        str(lst_path),
    ]
    if sparsebin:
        cmd_a.append("--sparsebin")
    res_a = subprocess.run(cmd_a, capture_output=True, text=True)
    if res_a.returncode != 0:
        raise RuntimeError(f"mr4asm failed on {asm_path}:\n{res_a.stdout}\n{res_a.stderr}")
    return lst_path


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


def host_assemble(src_path: Path, out_prg: Path) -> bytes:
    res = subprocess.run(
        [
            sys.executable,
            str(TOOLS_DIR / "mr4asm.py"),
            "-I",
            str(LIB_DIR),
            "--sparsebin",
            str(src_path),
            "-o",
            str(out_prg),
        ],
        capture_output=True,
        text=True,
    )
    if res.returncode != 0:
        raise RuntimeError(f"host mr4asm failed on {src_path}:\n{res.stderr}")
    return out_prg.read_bytes()


def boot_os_session(os_bin: str, os_lst: str, worker_bin: str, sd_img: str):
    os_sim = mr4sim.MicroRISC4Sim(core_id=0)
    os_sim.sd_card = mr4sim.SpiSdCard(Path(sd_img).read_bytes())
    os_sim.load_binary(os_bin)
    os_sim.load_symbols(os_lst)
    os_sim.pc = 0x0100
    os_sim._poll_stdin = lambda: None

    worker = mr4sim.MicroRISC4Sim(core_id=1)
    worker.load_binary(worker_bin)
    worker.pc = 0x0100
    worker._poll_stdin = lambda: None

    fab = mr4sim.connect_os_worker(os_sim, worker)
    procs_addr = os_sim.sym_to_addr["_procs"]
    pid1_exit_code = procs_addr + 11

    uart_out: list[str] = []
    orig_write = os_sim.write_mem

    def cap_write(addr: int, val: int):
        if (addr & 0xFFFF) == mr4sim.ADDR_UART_TX:
            uart_out.append(chr(val & 0xFF))
            return
        orig_write(addr, val)

    os_sim.write_mem = cap_write

    def run_until(substr: str, max_steps: int = 40000000) -> str:
        start = len(uart_out)
        for _ in range(max_steps):
            os_sim.step()
            worker.step()
            fab.flush_pending()
            s = "".join(uart_out[start:])
            if substr in s:
                return s
        raise AssertionError(f"Timeout waiting for {substr!r}. Got:\n{''.join(uart_out[start:])!r}")

    def feed_and_wait(seq: str, expect: str, max_steps: int = 40000000) -> str:
        for ch in seq:
            os_sim.rx_queue.append(ord(ch))
        return run_until(expect, max_steps=max_steps)

    run_until("mr4:/WORK> ", max_steps=4000000)
    return os_sim, pid1_exit_code, feed_and_wait


def _run_hello_case(os_bin: str, os_lst: str, worker_bin: str, sd_img: str, tmp_dir: str) -> str:
    os_sim, pid1_exit_code, feed_and_wait = boot_os_session(os_bin, os_lst, worker_bin, sd_img)
    out = feed_and_wait("! ASM.PRG HELLO.ASM HELLO.PRG\r", "mr4:/WORK> ", max_steps=60000000)
    assert "asm: wrote HELLO.PRG" in out, f"On-board HELLO.ASM assembly failed:\n{out}"
    assert os_sim.mem[pid1_exit_code] == 0
    actual_hello = read_fat32_file(os_sim.sd_card.image, "/WORK/HELLO.PRG")
    expected_hello = host_assemble(REPO_ROOT / "sdcard/WORK/HELLO.ASM", Path(tmp_dir) / "host_hello.prg")
    assert actual_hello == expected_hello, (
        f"HELLO.PRG mismatch vs mr4asm.py ({len(actual_hello)} vs {len(expected_hello)} bytes)"
    )
    run_hello = feed_and_wait("! HELLO.PRG\r", "mr4:/WORK> ", max_steps=15000000)
    assert "Hello from Mr4OS!" in run_hello, f"HELLO.PRG execution failed:\n{run_hello}"
    assert os_sim.mem[pid1_exit_code] == 0
    return f"HELLO.ASM ({len(actual_hello)}B bit-exact) & executed live"


def _run_self_host_xi_case(os_bin: str, os_lst: str, worker_bin: str, sd_img: str, tmp_dir: str) -> str:
    os_sim, pid1_exit_code, feed_and_wait = boot_os_session(os_bin, os_lst, worker_bin, sd_img)
    feed_and_wait("! xi SELF.ASM\r", "\x1b[24;1H\x1b[KNORMAL SELF.ASM 1:1", max_steps=25000000)
    feed_and_wait(":4\r", "NORMAL SELF.ASM 4:1", max_steps=10000000)
    feed_and_wait("o", "-- INSERT -- SELF.ASM 5:1", max_steps=5000000)
    for ch in "CH:\rLD R0, (1 + 1)":
        feed_and_wait(ch, "-- INSERT --", max_steps=5000000)
    feed_and_wait("\x1b", "NORMAL SELF.ASM 6:", max_steps=5000000)
    feed_and_wait(":wq\r", "mr4:/WORK> ", max_steps=20000000)

    out_self = feed_and_wait("! ASM.PRG SELF.ASM SELF.PRG\r", "mr4:/WORK> ", max_steps=60000000)
    assert "asm: wrote SELF.PRG" in out_self, f"On-board SELF.ASM assembly failed:\n{out_self}"
    assert os_sim.mem[pid1_exit_code] == 0

    saved_src = Path(tmp_dir) / "self_from_xi.asm"
    saved_src.write_bytes(read_fat32_file(os_sim.sd_card.image, "/WORK/SELF.ASM"))
    actual_self = read_fat32_file(os_sim.sd_card.image, "/WORK/SELF.PRG")
    expected_self = host_assemble(saved_src, Path(tmp_dir) / "host_self.prg")
    assert actual_self == expected_self, (
        f"SELF.PRG mismatch vs mr4asm.py ({len(actual_self)} vs {len(expected_self)} bytes)"
    )

    run_self = feed_and_wait("! SELF.PRG\r", "mr4:/WORK> ", max_steps=15000000)
    assert "SELF_HOST_OK" in run_self, f"SELF.PRG execution failed:\n{run_self}"
    assert os_sim.mem[pid1_exit_code] == 0
    return f"xi -> ASM.PRG -> ! SELF.PRG ({len(actual_self)}B bit-exact, 'SELF_HOST_OK')"


def _run_error_case(
    os_bin: str, os_lst: str, worker_bin: str, sd_img: str, cmd: str, expected_err: str
) -> str:
    os_sim, pid1_exit_code, feed_and_wait = boot_os_session(os_bin, os_lst, worker_bin, sd_img)
    eout = feed_and_wait(cmd, "mr4:/WORK> ", max_steps=50000000)
    assert expected_err in eout, f"{cmd.strip()} missing {expected_err!r}; got:\n{eout}"
    assert os_sim.mem[pid1_exit_code] == 1, f"{cmd.strip()} did not exit with code 1"
    return f"{cmd.strip()} -> {expected_err!r}"


def main() -> int:
    with tempfile.TemporaryDirectory(prefix="mr4_asm_test_") as d:
        tmp = Path(d)
        os_bin = tmp / "os_main.bin"
        os_lst = compile_and_assemble(REPO_ROOT / "mr4src/act4/os/os_main.a4", os_bin, org=0x0200)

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
            REPO_ROOT / "mr4src/act4/apps/asm.a4",
            bin_dir / "ASM.PRG",
            org=0x0400,
            nopreamble=True,
            sparsebin=True,
        )
        compile_and_assemble(
            REPO_ROOT / "mr4src/act4/apps/xi.a4",
            bin_dir / "XI.PRG",
            org=0x0400,
            nopreamble=True,
            sparsebin=True,
        )

        shutil.copy(REPO_ROOT / "sdcard/WORK/HELLO.ASM", work_dir / "HELLO.ASM")

        # Seed base SELF.ASM missing `CH:` + `LD R0, (1 + 1)`, which Test 2 inserts live inside `xi`!
        (work_dir / "SELF.ASM").write_text(
            '.include "common.inc"\n'
            ".org 0x0400\n"
            "LOAD16 R0, CH\n"
            "JMP R0\n"
            "LD R1, R0\n"
            "ADD R1, R0\n"
            "LD R0, 4\n"
            "SUB R1, R0\n"
            "LOAD16 R0, _ok\n"
            "JMP.Z R0, R1\n"
            "LD0 R1\n"
            "INC R1\n"
            "LD0 R0\n"
            "INC R0\n"
            "TRAP R0, 0x01\n"
            "_ok:\n"
            "LOAD16 R1, _msg\n"
            "LD R0, 7\n"
            "LD R2, R0\n"
            "LD0 R3\n"
            "LD0 R0\n"
            "INC R0\n"
            "TRAP R0, 0x10\n"
            "LD0 R1\n"
            "LD0 R0\n"
            "INC R0\n"
            "TRAP R0, 0x01\n"
            "_msg:\n"
            '.asciz "SELF_HOST_OK\\n"\n',
            encoding="utf-8",
        )

        # Negative error-diagnostic fixtures (strict FAT32 8.3 filenames)
        (work_dir / "ERR_SYM.ASM").write_text(".org 0x0400\nLOAD16 R1, MISSING_LBL\n", encoding="utf-8")
        (work_dir / "ERR_DUP.ASM").write_text(".org 0x0400\nDUP:\nNOP\nDUP:\nNOP\n", encoding="utf-8")
        (work_dir / "ERR_REG.ASM").write_text(".org 0x0400\nLD (R9), R1\n", encoding="utf-8")
        (work_dir / "ERR_IMM.ASM").write_text(".org 0x0400\nLD R0, 16\n", encoding="utf-8")

        sd_img = tmp / "asm_sd.img"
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

        error_cases = [
            ("! ASM.PRG ERR_SYM.ASM E.PRG\r", "undefined symbol"),
            ("! ASM.PRG ERR_DUP.ASM E.PRG\r", "duplicate symbol"),
            ("! ASM.PRG ERR_REG.ASM E.PRG\r", "invalid register"),
            ("! ASM.PRG ERR_IMM.ASM E.PRG\r", "LD R0 immediate out of range"),
            ("! ASM.PRG NO_FILE.ASM E.PRG\r", "cannot open source file"),
        ]

        max_workers = min(7, os.cpu_count() or 1)
        with concurrent.futures.ProcessPoolExecutor(max_workers=max_workers) as pool:
            f_hello = pool.submit(_run_hello_case, str(os_bin), str(os_lst), str(worker_bin), str(sd_img), str(tmp))
            f_self = pool.submit(
                _run_self_host_xi_case, str(os_bin), str(os_lst), str(worker_bin), str(sd_img), str(tmp)
            )
            f_errs = [
                pool.submit(_run_error_case, str(os_bin), str(os_lst), str(worker_bin), str(sd_img), cmd, err)
                for cmd, err in error_cases
            ]

            print(f"[PASS] 1/3 On-board ASM.PRG assembled {f_hello.result()}", flush=True)
            print(f"[PASS] 2/3 End-to-end self-hosting loop ({f_self.result()})", flush=True)
            for f in f_errs:
                f.result()
            print(
                f"[PASS] 3/3 All {len(error_cases)}/{len(error_cases)} resident assembler error diagnostics verified (exit code 1)",
                flush=True,
            )

    print("\n=== ALL 3/3 TRACK H.3 (ON-BOARD SELF-HOSTING ASM WORKFLOW) TESTS PASSED ===", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
