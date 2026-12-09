#!/usr/bin/env python3
"""
tools/thinsrv_bridge.py - Single-UART <-> ThinServer UDP Host Bridge & Console

Bridges a MicroRISC4 board (Colorlight 5A-75B or ULX3S-85F) connected over a
single USB-UART cable directly to a running Universal Thin Server (`thinsrv`)
over UDP, while transparently passing unframed 7-bit ASCII bytes to/from the
local terminal!

Usage:
    # Connect Colorlight 5A-75B to live Rust `thinsrv` on 127.0.0.1:9000
    python3 tools/thinsrv_bridge.py --port /dev/cu.usbserial-14101 --baud 115200

    # Connect ULX3S-85F at 3 Mbps to a remote ThinServer host
    python3 tools/thinsrv_bridge.py --port /dev/cu.usbserial-D0001 --baud 3000000 --server 192.168.1.50:9000

    # Standalone built-in sandboxed mock ThinServer (no Rust binary required)
    python3 tools/thinsrv_bridge.py --port /dev/cu.usbserial-14101 --mock-root build/os/sd_root
"""

from __future__ import annotations

import argparse
import os
import select
import socket
import sys
import termios
import threading
import tty
from pathlib import Path

TOOLS_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(TOOLS_DIR))
import thinsrv_proto as tp  # noqa: E402


def parse_host_port(spec: str) -> tuple[str, int]:
    if ":" in spec:
        host, port_s = spec.rsplit(":", 1)
        return host, int(port_s)
    return spec, tp.THINS_DEFAULT_PORT


def run_bridge(args: argparse.Namespace) -> int:
    try:
        import serial  # type: ignore
    except ImportError:
        sys.stderr.write(
            "Error: pyserial is required for hardware UART bridging.\n"
            "Install with: python3 -m pip install pyserial\n"
        )
        return 1

    ser = serial.Serial(args.port, args.baud, timeout=0.01)
    ser_lock = threading.Lock()
    stop_evt = threading.Event()

    mock_srv: tp.MockThinServer | None = None
    sock: socket.socket | None = None
    server_addr: tuple[str, int] | None = None

    if args.mock_root:
        mock_srv = tp.MockThinServer(args.mock_root)
        sys.stderr.write(
            f"[thinsrv_bridge] UART {args.port} @ {args.baud} <-> Built-in MockThinServer ({args.mock_root})\n"
        )
    else:
        server_addr = parse_host_port(args.server)
        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        sock.bind(("0.0.0.0", 0))
        sock.settimeout(0.02)
        sys.stderr.write(
            f"[thinsrv_bridge] UART {args.port} @ {args.baud} <-> UDP {server_addr[0]}:{server_addr[1]}\n"
        )
    sys.stderr.write("[thinsrv_bridge] Press Ctrl-] to quit.\n")
    sys.stderr.flush()

    def write_uart(data: bytes) -> None:
        with ser_lock:
            ser.write(data)
            ser.flush()

    def on_console_byte(b: int) -> None:
        os.write(sys.stdout.fileno(), bytes([b]))

    def on_frame(raw_pkt: bytes) -> None:
        if args.verbose:
            try:
                hdr, _ = tp.decode_packet(raw_pkt)
                sys.stderr.write(
                    f"\r\n[bridge TX->srv] type=0x{hdr['msg_type']:02x} sid={hdr['session_id']} "
                    f"seq={hdr['seq']} len={hdr['payload_len']}\r\n"
                )
            except Exception:
                pass
        if mock_srv is not None:
            for reply in mock_srv.handle_packet(raw_pkt):
                write_uart(tp.encode_uart_frame(reply))
        elif sock is not None and server_addr is not None:
            sock.sendto(raw_pkt, server_addr)

    demux = tp.UartFrameDemuxer(on_console_byte=on_console_byte, on_frame=on_frame)

    def uart_rx_loop() -> None:
        while not stop_evt.is_set():
            try:
                data = ser.read(256)
            except Exception:
                break
            if data:
                demux.feed(data)

    def udp_rx_loop() -> None:
        assert sock is not None
        while not stop_evt.is_set():
            try:
                raw_pkt, _addr = sock.recvfrom(2048)
            except socket.timeout:
                continue
            except OSError:
                break
            if raw_pkt:
                if args.verbose:
                    try:
                        hdr, _ = tp.decode_packet(raw_pkt)
                        sys.stderr.write(
                            f"\r\n[bridge srv->TX] type=0x{hdr['msg_type']:02x} sid={hdr['session_id']} "
                            f"seq={hdr['seq']} len={hdr['payload_len']} st={hdr['status']}\r\n"
                        )
                    except Exception:
                        pass
                write_uart(tp.encode_uart_frame(raw_pkt))

    t_uart = threading.Thread(target=uart_rx_loop, daemon=True)
    t_uart.start()
    t_udp = None
    if sock is not None:
        t_udp = threading.Thread(target=udp_rx_loop, daemon=True)
        t_udp.start()

    stdin_fd = sys.stdin.fileno()
    is_tty = os.isatty(stdin_fd)
    old_tty = termios.tcgetattr(stdin_fd) if is_tty else None
    try:
        if is_tty:
            tty.setraw(stdin_fd)
        while not stop_evt.is_set():
            if not is_tty:
                stop_evt.wait(0.1)
                continue
            r, _, _ = select.select([stdin_fd], [], [], 0.05)
            if r:
                ch = os.read(stdin_fd, 64)
                if not ch:
                    break
                if b"\x1d" in ch:  # Ctrl-] exits cleanly
                    break
                write_uart(ch)
    except KeyboardInterrupt:
        pass
    finally:
        stop_evt.set()
        if old_tty is not None:
            termios.tcsetattr(stdin_fd, termios.TCSADRAIN, old_tty)
        if sock is not None:
            sock.close()
        if mock_srv is not None:
            mock_srv.close_all()
        ser.close()
        sys.stderr.write("\r\n[thinsrv_bridge] Disconnected.\n")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(
        description="Single-UART <-> ThinServer UDP bridge + interactive local serial console"
    )
    ap.add_argument("--port", required=True, help="Serial device (e.g. /dev/cu.usbserial-14101)")
    ap.add_argument("--baud", type=int, default=115200, help="UART baud rate (default: 115200)")
    ap.add_argument(
        "--server",
        default="127.0.0.1:9000",
        help="ThinServer UDP host:port (default: 127.0.0.1:9000)",
    )
    ap.add_argument(
        "--mock-root",
        default=None,
        help="Optional sandbox directory to run built-in MockThinServer instead of UDP",
    )
    ap.add_argument("-v", "--verbose", action="store_true", help="Log bridged ThinServer packets")
    return run_bridge(ap.parse_args())


if __name__ == "__main__":
    raise SystemExit(main())
