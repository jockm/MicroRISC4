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
import os
import shutil
import subprocess
import sys
import tempfile
import traceback
from collections import deque
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
TOOLS_DIR = REPO_ROOT / "tools"
LIB_DIR = REPO_ROOT / "lib"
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
        net_endpoints: dict | None = None,
    ):
        self.server = tp.MockThinServer(
            sandbox_root,
            server_name="TestThinServer",
            fixed_time_secs=fixed_time_secs,
            net_endpoints=net_endpoints,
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
        lst_path = kernel_bin.with_suffix(".lst")
        if lst_path.exists():
            self.sim.load_symbols(str(lst_path))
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

    def send_remote_console_keys(self, text: str, sid: int = 1) -> None:
        pkt = self.server.make_console_rx_packet(sid, text.encode("utf-8"))
        for b in tp.encode_uart_frame(pkt):
            self.rx_queue.append(b)

    def send_ui_event(
        self,
        tab_id: int,
        elem_id: int,
        evt_type: int,
        val: int = 0,
        text: str = "",
        sid: int = 1,
    ) -> None:
        pkt = self.server.make_ui_event_packet(sid, tab_id, elem_id, evt_type, val, text)
        for b in tp.encode_uart_frame(pkt):
            self.rx_queue.append(b)

    def step_until_pred(self, pred, desc: str, max_steps: int = 12_000_000) -> None:
        check_every = 2000
        for _ in range(0, max_steps, check_every):
            self.step_n(check_every)
            if pred():
                return
        raise AssertionError(
            f"Timed out waiting for {desc} after {max_steps:,} steps.\n"
            f"--- Captured console output ---\n{self.output()}\n-------------------------------"
        )

    def step_n(self, steps: int) -> None:
        for _ in range(steps):
            for c in self.cores:
                if not c.halted:
                    c.step()

    def step_until_remote_console(self, needle: str, sid: int = 1, max_steps: int = 8_000_000) -> str:
        check_every = 2000
        for _ in range(0, max_steps, check_every):
            self.step_n(check_every)
            sess = self.server.sessions.get(sid)
            if sess is not None:
                text = sess.console_tx_log.decode("utf-8", errors="replace")
                if needle in text:
                    return text
        sess = self.server.sessions.get(sid)
        got = sess.console_tx_log.decode("utf-8", errors="replace") if sess else ""
        raise AssertionError(
            f"Timed out waiting for remote console {needle!r} after {max_steps:,} steps.\n"
            f"--- Captured remote console ---\n{got}\n-------------------------------"
        )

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


# ------------------------------------------------------------------------------
# Test 4: Track S.2 Wall-Clock Time, date, time <cmd>, ls -l & Time Syscalls
# ------------------------------------------------------------------------------
def test_s2_time_syscalls_and_shell() -> None:
    kernel = OS_BUILD / "os_main_thin.bin"
    assert kernel.exists(), f"Missing {kernel}; run make os-build"

    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        (root / "BIN").mkdir()
        (root / "WORK").mkdir()
        shutil.copy(OS_BUILD / "ps.prg", root / "BIN" / "PS.PRG")
        hi = root / "WORK" / "HI.TXT"
        hi.write_text("Hello from ThinServer!\n", encoding="utf-8")
        # Set deterministic mtime (2026-02-02 02:40:00 UTC)
        os.utime(hi, (1770000000, 1770000000))

        # Compile a user-space .PRG exercising sys_time, sys_uptime, sys_sleep_ms, sys_console_mode
        app_src = root / "timeapp.a4"
        app_asm = root / "timeapp.asm"
        app_prg = root / "BIN" / "TIMEAPP.PRG"
        app_src.write_text(
            """
import "sys.a4";

void put_hex_n(u16 d) {
    d = d & 0x000F;
    if (d < 10) { sys_putc(d + 48); } else { sys_putc(d + 55); }
}
void put_hex16(u16 w) {
    put_hex_n(w >> 12);
    put_hex_n(w >> 8);
    put_hex_n(w >> 4);
    put_hex_n(w);
}

void main(void) {
    SysTime t;
    u16 up = 0;
    u16 cm = 99;
    u16 rc = sys_time(&t);
    sys_uptime(&up);
    sys_sleep_ms(1);
    sys_console_mode(CON_QUERY, &cm);
    sys_puts("RC="); put_hex16(rc);
    sys_puts(" HI="); put_hex16(t.secs_hi);
    sys_puts(" LO="); put_hex16(t.secs_lo);
    sys_puts(" MS="); put_hex16(t.millis);
    sys_puts(" TZ="); put_hex16(t.tz_minutes);
    sys_puts(" CM="); put_hex16(cm);
    sys_puts("\\r\\n");
    sys_exit(0);
}
""",
            encoding="utf-8",
        )
        subprocess.run(
            [
                sys.executable,
                str(TOOLS_DIR / "act4c.py"),
                str(app_src),
                "-o",
                str(app_asm),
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
                str(app_asm),
                "-o",
                str(app_prg),
            ],
            check=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )

        # 1770000000 = 0x697FEA80 = 2026-02-02 02:40:00 UTC -> 2026-02-01 18:40:00 UTC-08:00
        h = ThinServerSimHarness(kernel, root, sd_image=None, workers=1, fixed_time_secs=1770000000)
        try:
            h.step_until("mr4:/WORK> ")

            # 1. `date` formats Gregorian calendar + negative TZ offset accurately
            out = h.run_cmd("date", expect_prompt="mr4:/WORK> ")
            assert "2026-02-01 18:40:00 UTC-08:00" in out, f"Unexpected date:\n{out}"

            # 2. `ls -l` shows size + mtime timestamp
            out = h.run_cmd("ls -l", expect_prompt="mr4:/WORK> ")
            assert "- rw 23  2026-02-02 02:40  HI.TXT" in out, f"Unexpected ls -l:\n{out}"

            # 3. `time <builtin>` and `time !<app>` both report elapsed time
            out = h.run_cmd("time echo hello_timer", expect_prompt="mr4:/WORK> ")
            assert "hello_timer" in out and "[time: " in out, f"Unexpected time builtin:\n{out}"

            out = h.run_cmd("time !PS", expect_prompt="mr4:/WORK> ")
            assert "os_kernel" in out and "[time: " in out, f"Unexpected time !PS:\n{out}"

            # 4. User-space worker calling sys_time / sys_uptime / sys_sleep_ms / sys_console_mode
            out = h.run_cmd("!TIMEAPP", expect_prompt="mr4:/WORK> ")
            assert "RC=0000 HI=6980 LO=0E80 MS=00FA TZ=01E0 CM=0000" in out, (
                f"Unexpected TIMEAPP output:\n{out}"
            )

            assert h.demux.bad_frames == 0
            assert not h.bad_writes
        finally:
            h.close()


# ------------------------------------------------------------------------------
# Test 5: Track S.2 Live Local <-> Remote Console Switching & Idle Keepalive
# ------------------------------------------------------------------------------
def test_s2_remote_console_and_keepalive() -> None:
    kernel = OS_BUILD / "os_main_thin.bin"
    assert kernel.exists(), f"Missing {kernel}; run make os-build"

    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        (root / "WORK").mkdir()

        h = ThinServerSimHarness(kernel, root, sd_image=None, workers=1, fixed_time_secs=1770000000)
        try:
            h.step_until("mr4:/WORK> ")

            # Initially local
            out = h.run_cmd("console status", expect_prompt="mr4:/WORK> ")
            assert "Console: local (UART)" in out

            # Switch to remote ThinServer 80x25 Console
            h.clear_output()
            h.send_keys("console remote\r")
            rem = h.step_until_remote_console("mr4:/WORK> ")
            sess = h.server.sessions[1]
            assert sess.console_attached is True, "Expected CONSOLE_ATTACH on ThinServer"
            assert "MicroRISC4 OS Remote Console" in rem

            # Send command from ThinServer UI console window via CONSOLE_RX (0x83)
            sess.console_tx_log.clear()
            h.send_remote_console_keys("pwd\r")
            rem = h.step_until_remote_console("mr4:/WORK> ")
            assert "/WORK" in rem, f"Expected /WORK in remote console:\n{rem}"
            # Verify MR4OS ACKed the CONSOLE_RX packet
            assert any(m == tp.THINS_MSG_ACK for m, _, _ in h.server.packets_seen), (
                "Expected ACK reply to server-initiated CONSOLE_RX"
            )

            # Switch back to local console from inside the remote console!
            h.clear_output()
            h.send_remote_console_keys("console local\r")
            out = h.step_until("mr4:/WORK> ")
            assert sess.console_attached is False, "Expected CONSOLE_DETACH on ThinServer"
            assert "Console switched to local" in out

            # Verify automatic idle SESSION_PING keepalive fires with zero user input
            ka_addr = h.sim.sym_to_addr["_thins_keepalive_hi"]
            lo_addr = h.sim.sym_to_addr["_thins_idle_lo"]
            h.sim.mem[ka_addr] = 1
            h.sim.mem[lo_addr] = 65000  # Roll over to hi=1 in ~536 idle loop iterations
            pings_before = sum(1 for m, _, _ in h.server.packets_seen if m == tp.THINS_MSG_SESSION_PING)
            fired = False
            for _ in range(100):
                h.step_n(20_000)
                pings_now = sum(1 for m, _, _ in h.server.packets_seen if m == tp.THINS_MSG_SESSION_PING)
                if pings_now > pings_before:
                    fired = True
                    break
            assert fired, "Expected automatic idle SESSION_PING keepalive to fire"

            out = h.run_cmd("thinsrv status", expect_prompt="mr4:/WORK> ")
            assert "pings=1" in out or "pings=2" in out, f"Expected pings>=1 in status:\n{out}"

            assert h.demux.bad_frames == 0
            assert not h.bad_writes
        finally:
            h.close()


# ------------------------------------------------------------------------------
# Test 6: Track S.3 Interactive Control Panel App (UI_DEMO.PRG)
# ------------------------------------------------------------------------------
def test_s3_ui_demo() -> None:
    kernel = OS_BUILD / "os_main_thin.bin"
    assert kernel.exists()

    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        (root / "BIN").mkdir()
        (root / "WORK").mkdir()
        shutil.copy(OS_BUILD / "ui_demo.prg", root / "BIN" / "UI_DEMO.PRG")

        h = ThinServerSimHarness(kernel, root, sd_image=None, workers=3)
        try:
            h.step_until("mr4:/WORK> ")
            h.clear_output()
            h.send_keys("!UI_DEMO\r")
            h.step_until("UI_DEMO active on ThinServer")

            sess = h.server.sessions[1]
            tab = sess.tabs[1]
            assert tab["title"] == "Control Panel"
            assert tab["elements"][3].val == 25
            assert tab["elements"][10].text == "Level: 25% | Boost: OFF"

            # Enable Boost toggle (elem 5) -> +10 step
            h.send_ui_event(1, 5, tp.THINS_EVT_CHANGE, val=1)
            h.step_until_pred(
                lambda: "Boost: ON" in tab["elements"][10].text,
                "Boost toggle update",
            )

            # Click "+ Step" (elem 7) -> 25 + 10 = 35
            h.send_ui_event(1, 7, tp.THINS_EVT_CLICK)
            h.step_until_pred(
                lambda: tab["elements"][10].text == "Level: 35% | Boost: ON",
                "Status Level 35",
            )
            assert tab["elements"][3].val == 35
            assert tab["elements"][4].val == 35

            # Drag slider (elem 4) -> 80
            h.send_ui_event(1, 4, tp.THINS_EVT_CHANGE, val=80)
            h.step_until_pred(
                lambda: tab["elements"][10].text == "Level: 80% | Boost: ON",
                "Status Level 80",
            )
            assert tab["elements"][3].val == 80

            # Click Quit (elem 9)
            h.send_ui_event(1, 9, tp.THINS_EVT_CLICK)
            out = h.step_until("mr4:/WORK> ")
            assert "UI_DEMO exited cleanly" in out
            assert h.demux.bad_frames == 0
            assert not h.bad_writes
        finally:
            h.close()


# ------------------------------------------------------------------------------
# Test 7: Track S.3 Multi-Core Process Activity Monitor (UI_MON.PRG)
# ------------------------------------------------------------------------------
def test_s3_ui_mon() -> None:
    kernel = OS_BUILD / "os_main_thin.bin"
    assert kernel.exists()

    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        (root / "BIN").mkdir()
        (root / "WORK").mkdir()
        shutil.copy(OS_BUILD / "ui_mon.prg", root / "BIN" / "UI_MON.PRG")

        h = ThinServerSimHarness(kernel, root, sd_image=None, workers=3)
        try:
            h.step_until("mr4:/WORK> ")
            h.clear_output()
            h.send_keys("!UI_MON\r")
            h.step_until("UI_MON active on ThinServer")

            sess = h.server.sessions[1]
            tab = sess.tabs[2]
            assert tab["title"] == "MR4 Monitor"
            assert tab["elements"][2].val == 2 and tab["elements"][2].aux1 == 4
            assert "Active Cores: 2 / 4" in tab["elements"][2].text
            assert "os_kernel" in tab["elements"][10].text
            assert "UI_MON.PRG" in tab["elements"][11].text
            assert "FREE" in tab["elements"][12].text
            assert "Refresh #1" in tab["elements"][3].text

            # Click Refresh button (elem 4)
            h.send_ui_event(2, 4, tp.THINS_EVT_CLICK)
            h.step_until_pred(
                lambda: "Refresh #2" in tab["elements"][3].text,
                "Monitor Refresh #2",
            )

            # Close via WINDOW_CLOSE event
            h.send_ui_event(2, 0, tp.THINS_EVT_WINDOW_CLOSE)
            out = h.step_until("mr4:/WORK> ")
            assert "UI_MON exited cleanly" in out
            assert h.demux.bad_frames == 0
            assert not h.bad_writes
        finally:
            h.close()


# ------------------------------------------------------------------------------
# Test 8: Track S.3 Interactive f16 Mandelbrot Viewer (UI_MAND.PRG)
# ------------------------------------------------------------------------------
def test_s3_ui_mand() -> None:
    kernel = OS_BUILD / "os_main_thin.bin"
    assert kernel.exists()

    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        (root / "BIN").mkdir()
        (root / "WORK").mkdir()
        shutil.copy(OS_BUILD / "ui_mand.prg", root / "BIN" / "UI_MAND.PRG")

        h = ThinServerSimHarness(kernel, root, sd_image=None, workers=1)
        try:
            h.step_until("mr4:/WORK> ")
            h.clear_output()
            h.send_keys("!UI_MAND\r")
            h.step_until("UI_MAND active on ThinServer", max_steps=40_000_000)

            sess = h.server.sessions[1]
            tab = sess.tabs[3]
            assert tab["title"] == "Mandelbrot f16"
            assert "Zoom: 1x | Iter: 8 | Frame #1" in tab["elements"][11].text

            rows_before = [tab["elements"][20 + r].text for r in range(10)]
            assert all(len(row) == 24 for row in rows_before), f"Bad row lengths: {rows_before}"
            joined = "".join(rows_before)
            assert "#" in joined and "." in joined, f"Expected interior '#' and exterior '.':\n{rows_before}"

            # Click Zoom In (elem 2) -> Zoom 2x, Frame #2
            h.send_ui_event(3, 2, tp.THINS_EVT_CLICK)
            h.step_until_pred(
                lambda: "Zoom: 2x | Iter: 8 | Frame #2" in tab["elements"][11].text,
                "Mandelbrot Zoom 2x Frame #2",
                max_steps=40_000_000,
            )
            rows_after = [tab["elements"][20 + r].text for r in range(10)]
            assert rows_after != rows_before, "Expected zoomed fractal rows to change"

            # Click Quit (elem 9)
            h.send_ui_event(3, 9, tp.THINS_EVT_CLICK)
            out = h.step_until("mr4:/WORK> ")
            assert "UI_MAND exited cleanly" in out
            assert h.demux.bad_frames == 0
            assert not h.bad_writes
        finally:
            h.close()


# ------------------------------------------------------------------------------
# Test 9: Track S.6 ThinServer Network Proxy (FETCH.PRG HTTP/TCP/UDP + Pipes)
# ------------------------------------------------------------------------------
def test_s6_net_proxy_fetch_thin() -> None:
    kernel = OS_BUILD / "os_main_thin.bin"
    assert kernel.exists()

    def http_handler(sock, data: bytes):
        req = bytes(sock.tx_log)
        if b"\r\n\r\n" not in req:
            return b"", False
        first_line = req.split(b"\r\n", 1)[0].decode("ascii", errors="replace")
        # Simulate 2 non-blocking WouldBlock polls before delivering a >256B odd-length reply
        sock.would_block_polls = 2
        body = (
            f"HTTP/1.0 200 OK\r\n"
            f"Content-Type: text/plain\r\n\r\n"
            f"REQ={first_line}\r\n"
            + ("X" * 240)
            + "\r\nMR4_NET_OK!\r\n"
        ).encode("ascii")
        return body, True

    def tcp_echo(sock, data: bytes):
        sock.would_block_polls = 1
        return b"ECHO:" + data, True

    def udp_echo(sock, data: bytes):
        sock.would_block_polls = 1
        return b"PONG:" + data + b"\r\n"

    endpoints = {
        (tp.THINS_NET_PROTO_TCP, "mock.local", 80): http_handler,
        (tp.THINS_NET_PROTO_TCP, "127.0.0.1", 7000): tcp_echo,
        (tp.THINS_NET_PROTO_UDP, "127.0.0.1", 9001): udp_echo,
    }

    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        (root / "BIN").mkdir()
        (root / "WORK").mkdir()
        shutil.copy(OS_BUILD / "fetch.prg", root / "BIN" / "FETCH.PRG")
        shutil.copy(OS_BUILD / "grep.prg", root / "BIN" / "GREP.PRG")

        h = ThinServerSimHarness(
            kernel, root, sd_image=None, workers=3, net_endpoints=endpoints
        )
        try:
            boot_out = h.step_until("mr4:/WORK> ")
            assert "caps=0x007F" in boot_out, f"Expected THINS_CAP_NET_PROXY in caps:\n{boot_out}"

            # 1. --help prints usage cleanly
            out = h.run_cmd("!FETCH --help", expect_prompt="mr4:/WORK> ")
            assert "Usage:" in out and "HTTP/1.0 GET" in out, f"Bad usage:\n{out}"

            # 2. HTTP/1.0 GET over TCP (>256B multi-chunk + WouldBlock retries + EOF)
            out = h.run_cmd("!FETCH mock.local 80 /hello", expect_prompt="mr4:/WORK> ")
            assert "HTTP/1.0 200 OK" in out, f"Missing HTTP 200:\n{out}"
            assert "REQ=GET /hello HTTP/1.0" in out, f"Missing request echo:\n{out}"
            assert "MR4_NET_OK!" in out, f"Missing tail marker:\n{out}"
            assert len(h.server.net_sockets) == 0, "Expected HTTP socket closed"

            # 3. Pipe live HTTP response directly into GREP!
            out = h.run_cmd(
                "!FETCH mock.local 80 /pipe | GREP MR4_NET_OK",
                expect_prompt="mr4:/WORK> ",
                max_steps=25_000_000,
            )
            assert "MR4_NET_OK!" in out, f"Expected piped GREP match:\n{out}"
            assert "HTTP/1.0 200 OK" not in out, f"GREP should filter headers:\n{out}"

            # 4. Raw TCP send/recv
            out = h.run_cmd("!FETCH -t 127.0.0.1 7000 hi_tcp", expect_prompt="mr4:/WORK> ")
            assert "ECHO:hi_tcp" in out, f"Unexpected TCP echo:\n{out}"

            # 5. UDP datagram send/recv
            out = h.run_cmd("!FETCH -u 127.0.0.1 9001 hi_udp", expect_prompt="mr4:/WORK> ")
            assert "PONG:hi_udp" in out, f"Unexpected UDP reply:\n{out}"

            # 6. Unknown host returns ThinServer THINS_ERR_NOT_FOUND (11)
            out = h.run_cmd("!FETCH nope.invalid 80 /", expect_prompt="mr4:/WORK> ")
            assert "status=11" in out, f"Expected status=11 on unknown host:\n{out}"

            assert len(h.server.net_sockets) == 0, f"Leaked net sockets: {h.server.net_sockets}"
            assert h.demux.bad_frames == 0
            assert not h.bad_writes
        finally:
            h.close()


# ------------------------------------------------------------------------------
# Test 10: Track S.6 Dual-Backend (os_main.bin + SD) & Auto-Cleanup on Exit
# ------------------------------------------------------------------------------
def test_s6_net_proxy_dual_and_leak_cleanup(sd_image: Path) -> None:
    kernel = OS_BUILD / "os_main.bin"
    assert kernel.exists()
    assert sd_image.exists(), f"Missing SD image {sd_image}; run make sd-img"

    def udp_echo(sock, data: bytes):
        return b"DUAL:" + data + b"\r\n"

    def tcp_stay_open(sock, data: bytes):
        return b"LEAK_TEST_OK\r\n", False

    endpoints = {
        (tp.THINS_NET_PROTO_UDP, "127.0.0.1", 9001): udp_echo,
        (tp.THINS_NET_PROTO_TCP, "127.0.0.1", 7777): tcp_stay_open,
    }

    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        # Compile a custom user-space lib/net.a4 app that intentionally exits without net_close()
        app_src = Path(td) / "netleak.a4"
        app_asm = Path(td) / "netleak.asm"
        app_prg = root / "LEAK.PRG"
        app_src.write_text(
            'import "sys.a4";\n'
            'import "net.a4";\n'
            "u16 buf[32];\n"
            "void main(void) {\n"
            "    u16 s = 0;\n"
            "    u16 n = 0;\n"
            "    u16 i = 0;\n"
            '    if (net_tcp_open("127.0.0.1", 7777, &s) != ERR_OK) { sys_exit(1); }\n'
            '    if (net_puts(s, "hi") != ERR_OK) { sys_exit(2); }\n'
            "    if (net_read_wait(s, buf, 64, &n, 50) != ERR_OK) { sys_exit(3); }\n"
            "    while (i < n) { sys_putc(getbyte(buf, i)); i++; }\n"
            "    // Intentionally omit net_close(s) to test kernel exit cleanup\n"
            "    sys_exit(0);\n"
            "}\n",
            encoding="ascii",
        )
        subprocess.run(
            [
                sys.executable,
                str(TOOLS_DIR / "act4c.py"),
                str(app_src),
                "-o",
                str(app_asm),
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
                str(app_asm),
                "-o",
                str(app_prg),
            ],
            check=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )

        h = ThinServerSimHarness(
            kernel, root, sd_image=sd_image, workers=2, net_endpoints=endpoints
        )
        try:
            h.step_until("mr4:/WORK> ")
            out = h.run_cmd("thinsrv connect", expect_prompt="mr4:/WORK> ")
            assert "ThinServer connected" in out, f"Failed to connect:\n{out}"

            # Run /BIN/FETCH.PRG from local FAT32 SD card talking over ThinServer net proxy
            out = h.run_cmd("!FETCH -u 127.0.0.1 9001 sd_ok", expect_prompt="mr4:/WORK> ")
            assert "DUAL:sd_ok" in out, f"Expected DUAL:sd_ok:\n{out}"

            # Run /NET/LEAK.PRG which leaves its socket open on sys_exit(0)
            out = h.run_cmd("!/NET/LEAK.PRG", expect_prompt="mr4:/WORK> ")
            assert "LEAK_TEST_OK" in out, f"Expected LEAK_TEST_OK:\n{out}"
            assert len(h.server.net_sockets) == 0, (
                f"Kernel failed to auto-close leaked proxy sockets on exit: {h.server.net_sockets}"
            )

            assert h.demux.bad_frames == 0
            assert not h.bad_writes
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
        ("s2_time_syscalls_and_shell", test_s2_time_syscalls_and_shell),
        ("s2_remote_console_and_keepalive", test_s2_remote_console_and_keepalive),
        ("s3_ui_demo", test_s3_ui_demo),
        ("s3_ui_mon", test_s3_ui_mon),
        ("s3_ui_mand", test_s3_ui_mand),
        ("s6_net_proxy_fetch_thin", test_s6_net_proxy_fetch_thin),
        ("s6_net_proxy_dual_and_leak_cleanup", lambda: test_s6_net_proxy_dual_and_leak_cleanup(Path(args.sd_image))),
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
