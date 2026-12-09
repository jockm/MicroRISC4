#!/usr/bin/env python3
"""
tools/test_thinsrv.py - Automated end-to-end regression suite for Track S
(MR4OS Single-UART ThinServer v1 Integration).

Tests:
  1. ThinServer v1 wire codec, checksum, UART frame demuxer & sandbox rules.
  2. Colorlight lean kernel (`os_main_thin.bin`, 4 cores, NO SD card):
     - Auto-connect via native SESSION_OPEN (0x10) over 0xFE 0xCA UART frames
     - Full remote shell VFS ops (pwd, ls, cd, mkdir, write, append, cat, stat,
       cp, mv, rm, rmdir, df, thinsrv ping/status)
     - Streaming & spawning real .PRG apps (`LS.PRG`, `CAT.PRG`, `PS.PRG`)
       from ThinServer into Worker Core 1 with Trap-1 syscalls over ThinServer!
  3. ULX3S dual-backend kernel (`os_main.bin`, 4 cores, SD FAT32 + /NET ThinServer):
     - Normal SD boot with zero ThinServer interference
     - `thinsrv connect` mounting /NET alongside FAT32 /
     - Cross-backend copy (NET -> SD and SD -> NET), `cd /NET`, worker `!LS`
       inheriting `/NET` CWD, and `cd ..` returning to FAT32 `/`!
"""

from __future__ import annotations

import argparse
import shutil
import sys
import tempfile
import traceback
from collections import deque
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
TOOLS_DIR = REPO_ROOT / "tools"
BUILD_DIR = REPO_ROOT / "build"
OS_BUILD = BUILD_DIR / "os"

sys.path.insert(0, str(TOOLS_DIR))
import mr4sim  # noqa: E402
import thinsrv_proto as tp  # noqa: E402


class ThinServerSimHarness:
    """Attaches a MockThinServer peer directly to Core 0's UART (0x000E/0x000F)."""

    def __init__(
        self,
        kernel_bin: Path,
        sandbox_root: Path,
        *,
        sd_image: Path | None = None,
        workers: int = 3,
        fixed_time_secs: int = 1770000000,
    ):
        self.server = tp.MockThinServer(
            sandbox_root,
            server_name="TestThinServer",
            fixed_time_secs=fixed_time_secs,
        )
        self.console_out: list[str] = []
        self.bad_writes: list[tuple[int, int, int, int]] = []
        self.rx_queue: deque[int] = deque()

        def on_console_byte(b: int) -> None:
            self.console_out.append(chr(b))

        def on_frame(raw_pkt: bytes) -> None:
            for reply in self.server.handle_packet(raw_pkt):
                for b in tp.encode_uart_frame(reply):
                    self.rx_queue.append(b)

        self.demux = tp.UartFrameDemuxer(
            on_console_byte=on_console_byte,
            on_frame=on_frame,
        )

        # Build 4-core Lean Ring cluster (Core 0 = OS, Cores 1..workers = worker_stub)
        self.sim = mr4sim.MicroRISC4Sim(core_id=0)
        if sd_image is not None:
            self.sim.sd_card = mr4sim.SpiSdCard(sd_image.read_bytes())
        self.sim.load_binary(str(kernel_bin))
        self.sim.pc = 0x0100

        worker_bin = BUILD_DIR / "worker_stub.bin"
        worker_sims: list[mr4sim.MicroRISC4Sim] = []
        for wid in range(1, workers + 1):
            w = mr4sim.MicroRISC4Sim(core_id=wid)
            w.load_binary(str(worker_bin))
            w.pc = 0x0100
            w._poll_stdin = lambda: None
            worker_sims.append(w)

        mr4sim.connect_os_workers(self.sim, worker_sims, fifo_depth=64)
        self.cores = [self.sim, *worker_sims]

        # Hook Core 0 UART TX/RX + low-memory watch
        orig_write = self.sim.write_mem
        orig_read = self.sim.read_mem

        def watched_write(addr: int, val: int) -> None:
            am = addr & 0xFFFF
            vm = val & 0xFFFF
            if am == mr4sim.ADDR_UART_TX:
                self.demux.feed_byte(vm & 0xFF)
                return
            if am <= 0x0009:
                if am in (0x0004, 0x0005):
                    if vm < 0xE000:
                        self.bad_writes.append((self.sim.cycles, self.sim.pc, am, vm))
                else:
                    self.bad_writes.append((self.sim.cycles, self.sim.pc, am, vm))
            orig_write(addr, val)

        def watched_read(addr: int) -> int:
            am = addr & 0xFFFF
            if am == mr4sim.ADDR_UART_RX:
                if self.rx_queue:
                    return 0x8000 | (self.rx_queue.popleft() & 0xFF)
                return 0x0000
            return orig_read(addr)

        self.sim.write_mem = watched_write
        self.sim.read_mem = watched_read
        self.sim._poll_stdin = lambda: None

    def output(self) -> str:
        return "".join(self.console_out)

    def clear_output(self) -> None:
        self.console_out.clear()

    def send_keys(self, text: str) -> None:
        for ch in text:
            self.rx_queue.append(ord(ch))

    def step_until(self, needle: str, max_steps: int = 8_000_000) -> str:
        check_every = 2000
        for step in range(0, max_steps, check_every):
            for _ in range(check_every):
                for c in self.cores:
                    if not c.halted:
                        c.step()
            out = self.output()
            if needle in out:
                return out
        raise AssertionError(
            f"Timed out waiting for {needle!r} after {max_steps:,} steps.\n"
            f"--- Captured console output ---\n{self.output()}\n-------------------------------"
        )

    def run_cmd(self, cmd: str, expect_prompt: str = "> ", max_steps: int = 8_000_000) -> str:
        self.clear_output()
        self.send_keys(cmd + "\r")
        return self.step_until(expect_prompt, max_steps=max_steps)

    def close(self) -> None:
        self.server.close_all()


# ------------------------------------------------------------------------------
# Test 1: Wire Codec, Framing & Sandbox Invariants
# ------------------------------------------------------------------------------
def test_proto_and_framing() -> None:
    # 1. Verify frame round-trip interleaved with plain ASCII text
    raw = tp.encode_packet(tp.THINS_MSG_SESSION_PING, 0, 1, 42, b"")
    frame = tp.encode_uart_frame(raw)
    assert frame[:2] == bytes([0xFE, 0xCA])

    con = bytearray()
    got_frames: list[bytes] = []
    demux = tp.UartFrameDemuxer(on_console_byte=con.append, on_frame=got_frames.append)
    demux.feed(b"Hello " + frame + b"World!")
    assert bytes(con) == b"Hello World!", f"Unexpected console bytes: {con!r}"
    assert got_frames == [raw], "Demuxed frame mismatch"
    assert demux.bad_frames == 0

    # 2. Corrupted checksum must be rejected cleanly
    bad = bytearray(frame)
    bad[-1] ^= 0xFF
    demux.feed(bytes(bad) + b"OK")
    assert demux.bad_frames == 1
    assert bytes(con).endswith(b"OK")

    # 3. Verify MockThinServer rejects leading '/' and '..' matching sandbox.rs
    with tempfile.TemporaryDirectory() as td:
        srv = tp.MockThinServer(td)
        # Open session
        pl = b"\x00\x00\x20\x03\x58\x02\x04\x00Test"
        resp = srv.handle_packet(tp.encode_packet(tp.THINS_MSG_SESSION_OPEN, 0, 1, 1, pl))
        hdr, _ = tp.decode_packet(resp[0])
        assert hdr["msg_type"] == tp.THINS_MSG_SESSION_OPEN_RESP and hdr["status"] == tp.THINS_OK

        # Reject absolute path "/etc/passwd"
        abs_p = b"/etc/passwd"
        st_pl = len(abs_p).to_bytes(2, "little") + tp.align2(abs_p)
        resp = srv.handle_packet(tp.encode_packet(tp.THINS_MSG_FILE_STAT, 0, 1, 2, st_pl))
        hdr, _ = tp.decode_packet(resp[0])
        assert hdr["status"] == tp.THINS_ERR_ACCESS_DENIED, f"Expected ACCESS_DENIED, got {hdr}"

        # Reject parent traversal "../secret"
        dot_p = b"../secret"
        st_pl = len(dot_p).to_bytes(2, "little") + tp.align2(dot_p)
        resp = srv.handle_packet(tp.encode_packet(tp.THINS_MSG_FILE_STAT, 0, 1, 3, st_pl))
        hdr, _ = tp.decode_packet(resp[0])
        assert hdr["status"] == tp.THINS_ERR_ACCESS_DENIED
        srv.close_all()


# ------------------------------------------------------------------------------
# Test 2: Colorlight Lean Kernel (os_main_thin.bin, NO SD card, ThinServer at /)
# ------------------------------------------------------------------------------
def test_thin_kernel_end_to_end() -> None:
    kernel = OS_BUILD / "os_main_thin.bin"
    assert kernel.exists(), f"Missing {kernel}; run make os-build"

    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        (root / "BIN").mkdir()
        (root / "WORK").mkdir()
        shutil.copy(OS_BUILD / "ls.prg", root / "BIN" / "LS.PRG")
        shutil.copy(OS_BUILD / "cat.prg", root / "BIN" / "CAT.PRG")
        shutil.copy(OS_BUILD / "ps.prg", root / "BIN" / "PS.PRG")
        (root / "WORK" / "HI.TXT").write_text("Hello from ThinServer!\n", encoding="utf-8")

        h = ThinServerSimHarness(kernel, root, sd_image=None, workers=3)
        try:
            boot = h.step_until("mr4:/WORK> ")
            assert "MicroRISC4 OS v0.1-Thin" in boot
            assert "ThinServer mounted OK" in boot

            # Ping & status
            out = h.run_cmd("thinsrv ping")
            assert "ThinServer PONG" in out
            out = h.run_cmd("thinsrv status")
            assert "ThinServer connected" in out

            # Shell file ops: ls, cat, write, append, stat, cp, mv, rm, mkdir, rmdir
            out = h.run_cmd("ls")
            assert "HI.TXT" in out
            out = h.run_cmd("cat HI.TXT")
            assert "Hello from ThinServer!" in out

            out = h.run_cmd("mkdir SUB")
            assert "Created SUB" in out
            out = h.run_cmd("cd SUB", expect_prompt="mr4:/WORK/SUB> ")
            out = h.run_cmd("pwd", expect_prompt="mr4:/WORK/SUB> ")
            assert "/WORK/SUB" in out

            out = h.run_cmd("write NOTE.TXT First line", expect_prompt="mr4:/WORK/SUB> ")
            assert "Wrote NOTE.TXT" in out
            out = h.run_cmd("append NOTE.TXT Second line", expect_prompt="mr4:/WORK/SUB> ")
            assert "Appended NOTE.TXT" in out
            out = h.run_cmd("cat NOTE.TXT", expect_prompt="mr4:/WORK/SUB> ")
            assert "First line" in out and "Second line" in out
            assert (root / "WORK" / "SUB" / "NOTE.TXT").read_text() == "First line\nSecond line\n"

            out = h.run_cmd("cp NOTE.TXT COPY.TXT", expect_prompt="mr4:/WORK/SUB> ")
            assert "Copied NOTE.TXT -> COPY.TXT" in out
            out = h.run_cmd("mv COPY.TXT REN.TXT", expect_prompt="mr4:/WORK/SUB> ")
            assert "Moved COPY.TXT -> REN.TXT" in out
            assert (root / "WORK" / "SUB" / "REN.TXT").exists()
            assert not (root / "WORK" / "SUB" / "COPY.TXT").exists()

            out = h.run_cmd("stat REN.TXT", expect_prompt="mr4:/WORK/SUB> ")
            assert "size=23 bytes" in out

            h.run_cmd("rm NOTE.TXT", expect_prompt="mr4:/WORK/SUB> ")
            h.run_cmd("rm REN.TXT", expect_prompt="mr4:/WORK/SUB> ")
            h.run_cmd("cd ..", expect_prompt="mr4:/WORK> ")
            out = h.run_cmd("rmdir SUB", expect_prompt="mr4:/WORK> ")
            assert "Removed dir SUB" in out
            assert not (root / "WORK" / "SUB").exists()

            # Spawn real compiled .PRG apps over ThinServer into Worker Core 1!
            out = h.run_cmd("!LS /BIN", expect_prompt="mr4:/WORK> ")
            assert "LS.PRG" in out and "CAT.PRG" in out and "PS.PRG" in out, f"!LS failed:\n{out}"

            out = h.run_cmd("!CAT HI.TXT", expect_prompt="mr4:/WORK> ")
            assert "Hello from ThinServer!" in out, f"!CAT failed:\n{out}"

            out = h.run_cmd("!PS", expect_prompt="mr4:/WORK> ")
            assert "os_kernel" in out and "RUN" in out, f"!PS failed:\n{out}"

            assert h.demux.bad_frames == 0, f"Bad UART frames: {h.demux.bad_frames}"
            assert not h.bad_writes, f"Illegal low-memory writes: {h.bad_writes[:5]}"
        finally:
            h.close()


# ------------------------------------------------------------------------------
# Test 3: ULX3S Dual-Backend Kernel (os_main.bin, SD FAT32 / + ThinServer /NET)
# ------------------------------------------------------------------------------
def test_dual_backend_sd_and_net(sd_image: Path) -> None:
    kernel = OS_BUILD / "os_main.bin"
    assert kernel.exists(), f"Missing {kernel}; run make os-build"
    assert sd_image.exists(), f"Missing SD image {sd_image}; run make sd-img"

    with tempfile.TemporaryDirectory() as td:
        tmp = Path(td)
        sd_copy = tmp / "sd.img"
        shutil.copy(sd_image, sd_copy)

        net_root = tmp / "net_root"
        net_root.mkdir()
        (net_root / "REMOTE.TXT").write_text("From Host ThinServer!\n", encoding="utf-8")
        (net_root / "SUB").mkdir()
        (net_root / "SUB" / "DEEP.TXT").write_text("Deep Net File\n", encoding="utf-8")

        h = ThinServerSimHarness(kernel, net_root, sd_image=sd_copy, workers=1)
        try:
            boot = h.step_until("mr4:/WORK> ")
            assert "FAT32 mounted OK" in boot

            # Connect ThinServer at runtime
            out = h.run_cmd("thinsrv connect", expect_prompt="mr4:/WORK> ")
            assert "ThinServer connected" in out

            # df shows BOTH FAT32 and ThinServer (/NET)
            out = h.run_cmd("df", expect_prompt="mr4:/WORK> ", max_steps=35_000_000)
            assert "Clusters:" in out and "ThinServer: mounted at /NET" in out

            # Read /NET directly while CWD is FAT32 /WORK
            out = h.run_cmd("cat /NET/REMOTE.TXT", expect_prompt="mr4:/WORK> ")
            assert "From Host ThinServer!" in out

            # Cross-backend copy: ThinServer /NET -> FAT32 /WORK -> ThinServer /NET
            out = h.run_cmd("cp /NET/REMOTE.TXT LOCAL.TXT", expect_prompt="mr4:/WORK> ")
            assert "Copied /NET/REMOTE.TXT -> LOCAL.TXT" in out
            out = h.run_cmd("cat LOCAL.TXT", expect_prompt="mr4:/WORK> ")
            assert "From Host ThinServer!" in out

            out = h.run_cmd("cp LOCAL.TXT /NET/ROUND.TXT", expect_prompt="mr4:/WORK> ")
            assert "Copied LOCAL.TXT -> /NET/ROUND.TXT" in out
            assert (net_root / "ROUND.TXT").read_text() == "From Host ThinServer!\n"

            # cd /NET + worker !LS inherits /NET CWD + cd .. returns to FAT32 /
            h.run_cmd("cd /NET", expect_prompt="mr4:/NET> ")
            out = h.run_cmd("pwd", expect_prompt="mr4:/NET> ")
            assert "/NET" in out
            out = h.run_cmd("!LS", expect_prompt="mr4:/NET> ")
            assert "REMOTE.TXT" in out and "ROUND.TXT" in out and "SUB" in out

            h.run_cmd("cd SUB", expect_prompt="mr4:/NET/SUB> ")
            out = h.run_cmd("cat DEEP.TXT", expect_prompt="mr4:/NET/SUB> ")
            assert "Deep Net File" in out

            h.run_cmd("cd ..", expect_prompt="mr4:/NET> ")
            h.run_cmd("cd ..", expect_prompt="mr4:/> ")
            out = h.run_cmd("ls", expect_prompt="mr4:/> ")
            assert "BIN" in out and "WORK" in out

            assert h.demux.bad_frames == 0, f"Bad UART frames: {h.demux.bad_frames}"
            assert not h.bad_writes, f"Illegal low-memory writes: {h.bad_writes[:5]}"
        finally:
            h.close()


def main() -> int:
    ap = argparse.ArgumentParser(description="MR4OS ThinServer integration regression tests")
    ap.add_argument(
        "--sd-image",
        default=str(OS_BUILD / "sd.img"),
        help="Path to FAT32 SD image (default: build/os/sd.img)",
    )
    args = ap.parse_args()

    tests = [
        ("proto_and_framing", test_proto_and_framing),
        ("thin_kernel_end_to_end", test_thin_kernel_end_to_end),
        ("dual_backend_sd_and_net", lambda: test_dual_backend_sd_and_net(Path(args.sd_image))),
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

    print(f"\nThinServer test summary: {passed}/{len(tests)} passed")
    return 0 if passed == len(tests) else 1


if __name__ == "__main__":
    raise SystemExit(main())
