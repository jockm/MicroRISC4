#!/usr/bin/env python3
"""
Host UART Bring-Up & Silicon Verification Script for Tiny Tapeout `tt_um_mr4`.

Speaks the exact cold-boot binary protocol of `tt_um_mr4` (115200 baud, 8-N-1):
  1. Optional banner wait ("MR4 TT\\r\\n")
  2. Ping  '?' (0x3F) -> expect '!' (0x21)
  3. Load  'L' (0x4C) <addr16_le> <len16_le> <words_le...> -> expect 'K' (0x4B)
  4. Peek  'P' (0x50) <addr16_le> -> verify exact first word read back from QSPI PSRAM
  5. Exec  'G' (0x47) <addr16_le> -> expect 'G' + expected output (e.g. "OK!")

Run offline self-test (no serial hardware required):
  python3 tapeout/scripts/tt_bringup.py --selftest

Run against a live Tiny Tapeout demo board:
  python3 tapeout/scripts/tt_bringup.py --port /dev/tty.usbmodem* --asm asic/mr4_tiny/tiny_payload.asm
"""

from __future__ import annotations

import argparse
import struct
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Protocol

REPO_ROOT = Path(__file__).resolve().parents[2]


class ByteChannel(Protocol):
    def write(self, data: bytes) -> int: ...
    def read(self, size: int) -> bytes: ...


class MockTinyChipChannel:
    """In-memory behavioral mock of `tt_um_mr4` Boot ROM + QSPI PSRAM for --selftest."""

    def __init__(self) -> None:
        self.psram: dict[int, int] = {}
        self.tx_buf = bytearray(b"MR4 TT\r\n")
        self.rx_buf = bytearray()

    def write(self, data: bytes) -> int:
        self.rx_buf.extend(data)
        self._process()
        return len(data)

    def read(self, size: int) -> bytes:
        out = bytes(self.tx_buf[:size])
        del self.tx_buf[:size]
        return out

    def _process(self) -> None:
        while self.rx_buf:
            cmd = self.rx_buf[0]
            if cmd == 0x3F:  # '?'
                del self.rx_buf[0]
                self.tx_buf.append(0x21)  # '!'
            elif cmd == 0x4C:  # 'L' addr(2) len(2) words(2*len)
                if len(self.rx_buf) < 5:
                    return
                addr, count = struct.unpack_from("<HH", self.rx_buf, 1)
                total = 5 + 2 * count
                if len(self.rx_buf) < total:
                    return
                for i in range(count):
                    (word,) = struct.unpack_from("<H", self.rx_buf, 5 + 2 * i)
                    self.psram[(addr + i) & 0xFFFF] = word
                del self.rx_buf[:total]
                self.tx_buf.append(0x4B)  # 'K'
            elif cmd == 0x50:  # 'P' addr(2)
                if len(self.rx_buf) < 3:
                    return
                (addr,) = struct.unpack_from("<H", self.rx_buf, 1)
                del self.rx_buf[:3]
                word = self.psram.get(addr & 0xFFFF, 0x0000)
                self.tx_buf.extend(struct.pack("<H", word))
            elif cmd == 0x47:  # 'G' addr(2)
                if len(self.rx_buf) < 3:
                    return
                (addr,) = struct.unpack_from("<H", self.rx_buf, 1)
                del self.rx_buf[:3]
                self.tx_buf.append(0x47)  # 'G'
                if addr in self.psram:
                    self.tx_buf.extend(b"OK!")
            else:
                raise RuntimeError(f"Unknown tt_um_mr4 command byte: 0x{cmd:02X}")


def load_words_from_hex(hex_path: Path, org: int = 0x0400) -> list[int]:
    lines = [ln.strip() for ln in hex_path.read_text(encoding="utf-8").splitlines() if ln.strip()]
    if len(lines) <= org:
        raise ValueError(f"HEX file {hex_path} has only {len(lines)} words (expected org 0x{org:04X})")
    words = [int(w, 16) for w in lines[org:]]
    while words and words[-1] == 0:
        words.pop()
    if not words:
        raise ValueError(f"No non-zero payload words found at 0x{org:04X} in {hex_path}")
    return words


def assemble_payload(asm_path: Path, org: int = 0x0400) -> list[int]:
    with tempfile.TemporaryDirectory() as td:
        hex_out = Path(td) / "payload.hex"
        proc = subprocess.run(
            [sys.executable, str(REPO_ROOT / "tools" / "mr4asm.py"), "-I", str(REPO_ROOT / "lib"), str(asm_path), "--hex", "-o", str(hex_out)],
            cwd=REPO_ROOT,
            capture_output=True,
            text=True,
        )
        if proc.returncode != 0:
            raise RuntimeError(f"mr4asm.py failed:\n{proc.stdout}{proc.stderr}")
        return load_words_from_hex(hex_out, org=org)


def read_exact(ch: ByteChannel, n: int, label: str) -> bytes:
    got = ch.read(n)
    if len(got) != n:
        raise RuntimeError(f"Timeout reading {label}: expected {n} bytes, got {len(got)} ({got!r})")
    return got


def run_bringup(
    ch: ByteChannel,
    payload: list[int],
    org: int = 0x0400,
    expect_banner: bool = True,
    expect_output: bytes = b"OK!",
) -> None:
    if expect_banner:
        banner = read_exact(ch, 8, "cold-boot banner")
        if banner != b"MR4 TT\r\n":
            raise RuntimeError(f"Unexpected boot banner: {banner!r} (expected b'MR4 TT\\r\\n')")
        print("[1/5] Cold-boot banner verified: 'MR4 TT'")

    ch.write(b"?")
    ack = read_exact(ch, 1, "ping ack")
    if ack != b"!":
        raise RuntimeError(f"Ping failed: expected b'!', got {ack!r}")
    print("[2/5] UART ping '?' -> '!' verified")

    frame = bytearray(b"L")
    frame.extend(struct.pack("<HH", org, len(payload)))
    for w in payload:
        frame.extend(struct.pack("<H", w & 0xFFFF))
    ch.write(bytes(frame))
    ack = read_exact(ch, 1, "load ack")
    if ack != b"K":
        raise RuntimeError(f"PSRAM upload failed: expected b'K', got {ack!r}")
    print(f"[3/5] Uploaded {len(payload)} words to QSPI PSRAM @ 0x{org:04X} -> 'K'")

    ch.write(b"P" + struct.pack("<H", org))
    raw_word = read_exact(ch, 2, "peek word")
    (peek_word,) = struct.unpack("<H", raw_word)
    if peek_word != payload[0]:
        raise RuntimeError(f"PSRAM peek mismatch @ 0x{org:04X}: got 0x{peek_word:04X}, expected 0x{payload[0]:04X}")
    print(f"[4/5] QSPI PSRAM peek [0x{org:04X}] == 0x{peek_word:04X} verified")

    ch.write(b"G" + struct.pack("<H", org))
    resp = read_exact(ch, 1 + len(expect_output), "exec response")
    if resp != b"G" + expect_output:
        raise RuntimeError(f"Execution mismatch: got {resp!r}, expected {b'G' + expect_output!r}")
    print(f"[5/5] QSPI PSRAM XIP execution verified: {resp!r}")


def main() -> int:
    ap = argparse.ArgumentParser(description="Tiny Tapeout `tt_um_mr4` Host UART Bring-Up Tool")
    ap.add_argument("--port", help="Serial device path (e.g. /dev/tty.usbmodem14101 or COM5)")
    ap.add_argument("--baud", type=int, default=115200, help="UART baud rate (default: 115200)")
    ap.add_argument("--timeout", type=float, default=2.0, help="Serial read timeout in seconds")
    ap.add_argument("--asm", default="asic/mr4_tiny/tiny_payload.asm", help="Payload .asm to assemble & upload")
    ap.add_argument("--hex", help="Pre-assembled .hex payload (overrides --asm)")
    ap.add_argument("--org", type=lambda s: int(s, 0), default=0x0400, help="PSRAM load/exec word address")
    ap.add_argument("--no-banner", action="store_true", help="Skip waiting for cold-boot 'MR4 TT' banner")
    ap.add_argument("--expect", default="OK!", help="Expected ASCII output after 'G' echo (default: OK!)")
    ap.add_argument("--selftest", action="store_true", help="Run offline loopback protocol self-test")
    args = ap.parse_args()

    payload = (
        load_words_from_hex(Path(args.hex), org=args.org)
        if args.hex
        else assemble_payload(REPO_ROOT / args.asm, org=args.org)
    )

    if args.selftest:
        mock = MockTinyChipChannel()
        run_bringup(mock, payload, org=args.org, expect_banner=True, expect_output=args.expect.encode("ascii"))
        print("[PASS] tt_bringup.py offline protocol self-test passed!")
        return 0

    if not args.port:
        ap.error("--port is required for live silicon bring-up (or pass --selftest)")

    try:
        import serial  # type: ignore
    except ImportError:
        print("[FAIL] pyserial is required for live --port mode (pip install pyserial)", file=sys.stderr)
        return 1

    with serial.Serial(args.port, baudrate=args.baud, timeout=args.timeout) as ser:
        run_bringup(
            ser,
            payload,
            org=args.org,
            expect_banner=not args.no_banner,
            expect_output=args.expect.encode("ascii"),
        )
    print("[PASS] Live tt_um_mr4 silicon bring-up complete!")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
