#!/usr/bin/env python3
"""
tools/test_eth_thinsrv.py - Automated end-to-end regression suite for Track S.7b + S.7d
(Native 1000M/100M RGMII Ethernet + MDIO + ARP/ICMP/DHCP + Dual-Transport ThinServer).

Tests:
  1. mdio_1000m_and_100m_auto_adapt:
     Verifies os_main_thin.bin enables RTL8211FD RGMII-ID TXDLY/RXDLY via MDIO,
     auto-detects both 1000BASE-T and 100BASE-TX via PHYSR, updates MAC speed,
     and mounts ThinServer natively over UDP at both speeds.
  2. dhcp_discovery_and_boot_do:
     Verifies DHCP (10.0.2.15/24, gw 10.0.2.2), broadcast SERVER_HELLO discovery,
     wall-clock sync (`date`), and automatic `/BIN/BOOT.DO` execution over UDP.
  3. arp_and_icmp_ping:
     Verifies outbound shell `net ping 10.0.2.2` AND inbound ARP Request + ICMP
     Echo Request responders on Core 0.
  4. full_vfs_workers_fetch_console_keepalive:
     Runs 4 cores (os_main_thin + 3 workers): full VFS commands, worker-core
     `!LS` and `!FETCH` HTTP proxy over Ethernet UDP, remote console (`console on` /
     `CON_TX` / `CON_RX` + UDP `ACK`), and automatic keepalive `SESSION_PING`, with
     zero `0xFE 0xCA` frames on the UART serial line.
  5. static_ip_and_manual_server:
     Boots with DHCP + discovery disabled, confirms static fallback (192.168.1.50),
     reconfigures `net static` + `thinsrv eth 10.0.2.2`, and mounts + reads/writes VFS.
  6. cable_unplugged_uart_fallback:
     Boots with `enable_eth=True, link_up=False` plus UART ThinServer bridge attached;
     verifies instant link-down detection and seamless fallback to UART `0xFE 0xCA`.
  7. live_udp_socket_forwarding:
     Exercises VirtualEthLan(udp_forward_addr=("127.0.0.1", srv_port)) over real
     OS loopback SOCK_DGRAM sockets with an 8-core BootOS-Thin -> /MR.OS boot,
     VFS read/write, and worker `!LS`, matching `make sim-eth-thinsrv`.
"""

from __future__ import annotations

import argparse
import shutil
import socket
import sys
import tempfile
import threading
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


class EthThinServerHarness:
    """Multi-core simulator harness with VirtualEthLan + optional preserved UART bridge."""

    def __init__(
        self,
        kernel_bin: Path,
        sandbox_root: Path,
        *,
        speed_mbps: int = 1000,
        link_up: bool = True,
        dhcp_enabled: bool = True,
        discovery_enabled: bool = True,
        enable_uart_bridge: bool = False,
        workers: int = 3,
        fixed_time_secs: int = 1770000000,
        net_endpoints: dict | None = None,
        udp_forward_addr: tuple[str, int] | None = None,
    ):
        srv_port = udp_forward_addr[1] if udp_forward_addr is not None else tp.THINS_DEFAULT_PORT
        self.server = tp.MockThinServer(
            sandbox_root,
            server_name="EthTestThinServer",
            port=srv_port,
            fixed_time_secs=fixed_time_secs,
            net_endpoints=net_endpoints,
        )
        self.lan = mr4sim.VirtualEthLan(
            speed_mbps=speed_mbps,
            link_up=link_up,
            dhcp_enabled=dhcp_enabled,
            discovery_enabled=discovery_enabled,
            thinsrv_port=srv_port,
            mock_thinserver=None if udp_forward_addr is not None else self.server,
            udp_forward_addr=udp_forward_addr,
        )
        self.eth_mac = mr4sim.EthMacSim(lan=self.lan)

        self.console_out: list[str] = []
        self.uart_tx_raw: list[int] = []
        self.bad_writes: list[tuple[int, int, int, int]] = []
        self.rx_queue: deque[int] = deque()

        def on_console_byte(b: int) -> None:
            self.console_out.append(chr(b))

        def on_uart_frame(raw_pkt: bytes) -> None:
            if not enable_uart_bridge:
                return
            for reply in self.server.handle_packet(raw_pkt):
                for b in tp.encode_uart_frame(reply):
                    self.rx_queue.append(b)

        self.demux = tp.UartFrameDemuxer(
            on_console_byte=on_console_byte,
            on_frame=on_uart_frame,
        )

        self.sim = mr4sim.MicroRISC4Sim(core_id=0)
        self.sim.enable_eth = True
        self.sim.eth_mac = self.eth_mac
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

        orig_write = self.sim.write_mem
        orig_read = self.sim.read_mem

        def watched_write(addr: int, val: int) -> None:
            am = addr & 0xFFFF
            vm = val & 0xFFFF
            if am == mr4sim.ADDR_UART_TX:
                b = vm & 0xFF
                self.uart_tx_raw.append(b)
                if enable_uart_bridge:
                    self.demux.feed_byte(b)
                else:
                    self.console_out.append(chr(b))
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

    def send_remote_console_keys_udp(self, text: str, sid: int = 1) -> None:
        pkt = self.server.make_console_rx_packet(sid, text.encode("utf-8"))
        self.lan.send_server_udp(pkt)

    def step_n(self, steps: int) -> None:
        for _ in range(steps):
            for c in self.cores:
                if not c.halted:
                    c.step()

    def step_until(self, needle: str, max_steps: int = 10_000_000) -> str:
        check_every = 2000
        for _ in range(0, max_steps, check_every):
            self.step_n(check_every)
            out = self.output()
            if needle in out:
                return out
        raise AssertionError(
            f"Timed out waiting for {needle!r} after {max_steps:,} steps.\n"
            f"--- Captured console output ---\n{self.output()}\n-------------------------------"
        )

    def step_until_pred(self, pred, desc: str, max_steps: int = 10_000_000) -> None:
        check_every = 2000
        for _ in range(0, max_steps, check_every):
            self.step_n(check_every)
            if pred():
                return
        raise AssertionError(
            f"Timed out waiting for {desc} after {max_steps:,} steps.\n"
            f"--- Captured console output ---\n{self.output()}\n-------------------------------"
        )

    def step_until_remote_console(self, needle: str, sid: int = 1, max_steps: int = 10_000_000) -> str:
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

    def run_cmd(self, cmd: str, expect_prompt: str = "> ", max_steps: int = 10_000_000) -> str:
        self.clear_output()
        self.send_keys(cmd + "\r")
        return self.step_until(expect_prompt, max_steps=max_steps)

    def has_uart_bridge_frames(self) -> bool:
        raw = bytes(self.uart_tx_raw)
        return b"\xFE\xCA" in raw

    def close(self) -> None:
        self.lan.close()
        self.server.close_all()


# ------------------------------------------------------------------------------
# Test 1: 1000BASE-T & 100BASE-TX RTL8211FD MDIO Auto-Adapt
# ------------------------------------------------------------------------------
def test_mdio_1000m_and_100m_auto_adapt() -> None:
    kernel = OS_BUILD / "os_main_thin.bin"
    assert kernel.exists()

    for speed in (1000, 100):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            (root / "WORK").mkdir()
            h = EthThinServerHarness(kernel, root, speed_mbps=speed, link_up=True)
            try:
                boot_out = h.step_until("mr4:/WORK> ")
                assert "eth=10.0.2.2:9000" in boot_out, f"Expected ETH mount ({speed}M):\n{boot_out}"
                assert h.eth_mac.phy.txdly_enabled, "RTL8211FD TXDLY (p0x0d08.r17.b8) must be enabled"
                assert h.eth_mac.phy.rxdly_enabled, "RTL8211FD RXDLY (p0x0d08.r21.b3) must be enabled"
                expected_1000 = 1 if speed == 1000 else 0
                assert h.eth_mac.speed_1000 == expected_1000, (
                    f"Expected speed_1000={expected_1000} for {speed}M, got {h.eth_mac.speed_1000}"
                )
                out = h.run_cmd("net status", expect_prompt="mr4:/WORK> ")
                tag = "UP 1000M" if speed == 1000 else "UP 100M"
                assert tag in out, f"Expected {tag} in net status:\n{out}"
                assert not h.has_uart_bridge_frames()
                assert not h.bad_writes
            finally:
                h.close()


# ------------------------------------------------------------------------------
# Test 2: DHCP + Broadcast Discovery + Wall-Clock Sync + /BIN/BOOT.DO
# ------------------------------------------------------------------------------
def test_dhcp_discovery_and_boot_do() -> None:
    kernel = OS_BUILD / "os_main_thin.bin"
    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        (root / "BIN").mkdir()
        (root / "WORK").mkdir()
        (root / "BIN" / "BOOT.DO").write_text("echo ETH_BOOT_DO_OK\n", encoding="utf-8")

        h = EthThinServerHarness(kernel, root, fixed_time_secs=1770000123)
        try:
            boot_out = h.step_until("mr4:/WORK> ")
            assert "ETH_BOOT_DO_OK" in boot_out, f"Expected /BIN/BOOT.DO over Ethernet:\n{boot_out}"
            assert "eth=10.0.2.2:9000" in boot_out

            out = h.run_cmd("net status", expect_prompt="mr4:/WORK> ")
            assert "ip=10.0.2.15" in out and "gw=10.0.2.2" in out and "(DHCP)" in out, f"Bad DHCP state:\n{out}"
            assert "thinsrv=10.0.2.2:9000" in out, f"Missing endpoint:\n{out}"

            out = h.run_cmd("date", expect_prompt="mr4:/WORK> ")
            assert "2026-" in out, f"Expected synced date:\n{out}"
            assert not h.has_uart_bridge_frames()
            assert not h.bad_writes
        finally:
            h.close()


# ------------------------------------------------------------------------------
# Test 3: Bidirectional ARP & ICMP Ping
# ------------------------------------------------------------------------------
def test_arp_and_icmp_ping() -> None:
    kernel = OS_BUILD / "os_main_thin.bin"
    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        (root / "WORK").mkdir()
        h = EthThinServerHarness(kernel, root)
        try:
            h.step_until("mr4:/WORK> ")

            # 1. Outbound ICMP ping from shell -> gateway 10.0.2.2
            out = h.run_cmd("net ping 10.0.2.2", expect_prompt="mr4:/WORK> ")
            assert "Reply from 10.0.2.2 seq=1" in out and "Ping 3/3 OK" in out, f"Ping failed:\n{out}"

            # 2. Inbound ARP Request -> OS replies with its MAC
            h.lan.rx_frames.clear()
            h.lan.tx_frames.clear()
            h.lan.inject_arp_request("10.0.2.15", sender_ip="10.0.2.99", sender_mac=b"\x02\xAA\xBB\xCC\xDD\x01")
            h.run_cmd("net status", expect_prompt="mr4:/WORK> ")
            arp_replies = [
                f for f in h.lan.tx_frames
                if len(f) >= 42 and f[12:14] == b"\x08\x06" and f[20:22] == b"\x00\x02" and f[28:32] == b"\x0a\x00\x02\x0f"
            ]
            assert arp_replies, "Expected Core 0 to reply to ARP Request for 10.0.2.15"

            # 3. Inbound ICMP Echo Request -> OS sends Echo Reply
            h.lan.icmp_replies.clear()
            h.lan.inject_icmp_ping("10.0.2.15", h.eth_mac.mac_bytes(), ident=0x5678, seq=7, data=b"ethpong!")
            h.run_cmd("thinsrv ping", expect_prompt="mr4:/WORK> ")
            assert any(
                src == "10.0.2.15" and ident == 0x5678 and seq == 7 and pay == b"ethpong!"
                for src, ident, seq, pay in h.lan.icmp_replies
            ), f"Expected ICMP Echo Reply from 10.0.2.15, got: {h.lan.icmp_replies}"
            assert not h.bad_writes
        finally:
            h.close()


# ------------------------------------------------------------------------------
# Test 4: Full VFS, Worker Apps (!LS, !FETCH Proxy), Remote Console & Keepalive
# ------------------------------------------------------------------------------
def test_full_vfs_workers_fetch_console_keepalive() -> None:
    kernel = OS_BUILD / "os_main_thin.bin"

    def http_handler(sock, _data: bytes):
        sock.would_block_polls = 1
        return b"HTTP/1.0 200 OK\r\n\r\nETH_PROXY_HTTP_OK\r\n", True

    endpoints = {(tp.THINS_NET_PROTO_TCP, "eth.local", 80): http_handler}

    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        (root / "BIN").mkdir()
        (root / "WORK").mkdir()
        shutil.copy(OS_BUILD / "ls.prg", root / "BIN" / "LS.PRG")
        shutil.copy(OS_BUILD / "fetch.prg", root / "BIN" / "FETCH.PRG")

        h = EthThinServerHarness(kernel, root, workers=3, net_endpoints=endpoints)
        try:
            h.step_until("mr4:/WORK> ")

            # VFS round-trip over Ethernet UDP
            out = h.run_cmd("write ethnote.txt UDP_VFS_OK", expect_prompt="mr4:/WORK> ")
            out = h.run_cmd("cat ethnote.txt", expect_prompt="mr4:/WORK> ")
            assert "UDP_VFS_OK" in out, f"Expected UDP_VFS_OK:\n{out}"

            # Worker-core app (!LS) over ThinServer Ethernet UDP
            out = h.run_cmd("!LS", expect_prompt="mr4:/WORK> ")
            assert "ethnote.txt" in out.lower(), f"Expected ethnote.txt in !LS:\n{out}"

            # Worker-core FETCH.PRG HTTP proxy over ThinServer Ethernet UDP
            out = h.run_cmd("!FETCH eth.local 80 /eth", expect_prompt="mr4:/WORK> ")
            assert "ETH_PROXY_HTTP_OK" in out, f"Expected HTTP proxy reply over UDP:\n{out}"

            # Keepalive SESSION_PING over Ethernet UDP (speed up idle threshold like test_thinsrv)
            ka_addr = h.sim.sym_to_addr["_thins_keepalive_hi"]
            lo_addr = h.sim.sym_to_addr["_thins_idle_lo"]
            h.sim.mem[ka_addr] = 1
            h.sim.mem[lo_addr] = 65000
            h.step_until_pred(
                lambda: any(mt == tp.THINS_MSG_SESSION_PING for mt, _, _ in h.server.packets_seen),
                "automatic Ethernet keepalive SESSION_PING",
                max_steps=4_000_000,
            )
            out = h.run_cmd("thinsrv status", expect_prompt="mr4:/WORK> ")
            assert "eth=10.0.2.2:9000" in out and "pings=" in out, f"Bad thinsrv status:\n{out}"
            assert "pings=0" not in out, f"Expected keepalive ping count >= 1:\n{out}"

            # Remote console over Ethernet UDP (CON_ATTACH + CON_RX + ACK + CON_TX)
            h.clear_output()
            h.send_keys("console remote\r")
            h.step_until_pred(
                lambda: h.server.sessions.get(1) is not None and h.server.sessions[1].console_attached,
                "Ethernet CONSOLE_ATTACH",
            )
            h.send_remote_console_keys_udp("echo UDP_CON_OK\r")
            rcon = h.step_until_remote_console("UDP_CON_OK")
            assert "UDP_CON_OK" in rcon
            assert any(mt == tp.THINS_MSG_ACK for mt, _, _ in h.server.packets_seen), (
                "Expected UDP ACK reply to server-initiated CONSOLE_RX"
            )
            h.send_remote_console_keys_udp("console local\r")
            h.step_until("Console switched to local", max_steps=6_000_000)

            assert not h.has_uart_bridge_frames(), "Serial UART must carry 0 0xFE 0xCA frames on Ethernet"
            assert not h.bad_writes
        finally:
            h.close()


# ------------------------------------------------------------------------------
# Test 5: Static IP Fallback + Manual Server Override
# ------------------------------------------------------------------------------
def test_static_ip_and_manual_server() -> None:
    kernel = OS_BUILD / "os_main_thin.bin"
    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        (root / "WORK").mkdir()
        h = EthThinServerHarness(kernel, root, dhcp_enabled=False, discovery_enabled=False)
        try:
            boot_out = h.step_until("mr4:/> ", max_steps=60_000_000)
            assert "connect skipped/failed" in boot_out, f"Expected auto-discovery miss:\n{boot_out}"

            out = h.run_cmd("net status", expect_prompt="mr4:/> ")
            assert "ip=192.168.1.50" in out and "(STATIC)" in out, f"Expected static fallback:\n{out}"

            out = h.run_cmd("net static 10.0.2.42 255.255.255.0 10.0.2.2", expect_prompt="mr4:/> ")
            assert "ip=10.0.2.42" in out and "(STATIC)" in out, f"Expected static update:\n{out}"

            out = h.run_cmd("thinsrv eth 10.0.2.2", expect_prompt="mr4:/> ")
            assert "eth=10.0.2.2:9000" in out, f"Expected manual server connect:\n{out}"

            h.run_cmd("cd /WORK", expect_prompt="mr4:/WORK> ")
            h.run_cmd("write manual.txt STATIC_ETH_OK", expect_prompt="mr4:/WORK> ")
            out = h.run_cmd("cat manual.txt", expect_prompt="mr4:/WORK> ")
            assert "STATIC_ETH_OK" in out, f"Expected STATIC_ETH_OK:\n{out}"
            assert not h.bad_writes
        finally:
            h.close()


# ------------------------------------------------------------------------------
# Test 6: Cable Unplugged Graceful Fallback to Preserved UART Bridge
# ------------------------------------------------------------------------------
def test_cable_unplugged_uart_fallback() -> None:
    kernel = OS_BUILD / "os_main_thin.bin"
    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        (root / "WORK").mkdir()
        h = EthThinServerHarness(kernel, root, link_up=False, enable_uart_bridge=True)
        try:
            boot_out = h.step_until("mr4:/WORK> ")
            assert "ThinServer mounted OK" in boot_out and ", uart)" in boot_out, (
                f"Expected automatic UART fallback when cable is unplugged:\n{boot_out}"
            )
            out = h.run_cmd("net status", expect_prompt="mr4:/WORK> ")
            assert "link=DOWN" in out, f"Expected link=DOWN:\n{out}"

            h.run_cmd("write uartfb.txt UART_FALLBACK_OK", expect_prompt="mr4:/WORK> ")
            out = h.run_cmd("cat uartfb.txt", expect_prompt="mr4:/WORK> ")
            assert "UART_FALLBACK_OK" in out, f"Expected UART fallback VFS OK:\n{out}"
            assert h.has_uart_bridge_frames(), "Expected 0xFE 0xCA frames on preserved UART bridge"
            assert h.demux.bad_frames == 0
            assert not h.bad_writes
        finally:
            h.close()


# ------------------------------------------------------------------------------
# Test 7: Live Host Loopback UDP Socket Forwarding (make sim-eth-thinsrv path)
# ------------------------------------------------------------------------------
def test_live_udp_socket_forwarding() -> None:
    bootos_thin = OS_BUILD / "bootos_thin.bin"
    kernel_thin = OS_BUILD / "os_main_thin.bin"
    ls_prg = OS_BUILD / "ls.prg"
    assert bootos_thin.exists() and kernel_thin.exists() and ls_prg.exists()

    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        (root / "WORK").mkdir()
        (root / "BIN").mkdir()
        shutil.copy(kernel_thin, root / "MR.OS")
        shutil.copy(ls_prg, root / "BIN" / "LS.PRG")

        srv_sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        srv_sock.bind(("127.0.0.1", 0))
        srv_sock.settimeout(0.05)
        srv_port = srv_sock.getsockname()[1]

        stop_evt = threading.Event()
        datagram_count = [0]

        h = EthThinServerHarness(
            bootos_thin,
            root,
            workers=7,
            udp_forward_addr=("127.0.0.1", srv_port),
        )

        def udp_loop() -> None:
            while not stop_evt.is_set():
                try:
                    data, addr = srv_sock.recvfrom(4096)
                except socket.timeout:
                    continue
                except OSError:
                    break
                if data:
                    datagram_count[0] += 1
                    for reply in h.server.handle_packet(data):
                        srv_sock.sendto(reply, addr)

        srv_thread = threading.Thread(target=udp_loop, daemon=True)
        srv_thread.start()
        try:
            boot_out = h.step_until("mr4:/WORK> ", max_steps=60_000_000)
            assert "Mr OS BootOS v0.2 (ThinServer)" in boot_out, f"Missing BootOS banner:\n{boot_out}"
            assert "ETH: OK" in boot_out, f"BootOS-Thin did not use Ethernet:\n{boot_out}"
            assert f"eth=10.0.2.2:{srv_port}" in boot_out, f"Expected live UDP server eth=10.0.2.2:{srv_port} in boot log:\n{boot_out}"
            assert "MicroRISC4 OS" in boot_out, f"os_main_thin.bin did not boot:\n{boot_out}"

            out_ps = h.run_cmd("ps", expect_prompt="mr4:/WORK> ")
            assert "7" in out_ps, f"Expected all 8 cores (0..7) in ps:\n{out_ps}"

            h.run_cmd("write liveudp.txt LIVE_UDP_OK", expect_prompt="mr4:/WORK> ")
            out_cat = h.run_cmd("cat liveudp.txt", expect_prompt="mr4:/WORK> ")
            assert "LIVE_UDP_OK" in out_cat, f"Expected LIVE_UDP_OK over loopback UDP:\n{out_cat}"

            out_ls = h.run_cmd("!LS", expect_prompt="mr4:/WORK> ")
            assert "liveudp.txt" in out_ls.lower(), f"Expected liveudp.txt from worker !LS:\n{out_ls}"

            out_st = h.run_cmd("thinsrv status", expect_prompt="mr4:/WORK> ")
            assert f"eth=10.0.2.2:{srv_port}" in out_st, f"Expected eth=10.0.2.2:{srv_port} in status:\n{out_st}"

            assert datagram_count[0] > 10, f"Expected live OS UDP datagrams > 10, got {datagram_count[0]}"
            assert not h.has_uart_bridge_frames(), "Expected 0 UART 0xFE 0xCA frames on Ethernet UDP path"
            assert not h.bad_writes, f"Illegal low-memory writes: {h.bad_writes[:5]}"
        finally:
            stop_evt.set()
            srv_thread.join(timeout=1.0)
            srv_sock.close()
            h.close()


def main() -> int:
    ap = argparse.ArgumentParser(description="MR4OS Track S.7 Ethernet ThinServer regression tests")
    ap.add_argument(
        "--sd-image",
        default=str(OS_BUILD / "sd.img"),
        help="Optional SD image argument for Makefile parity",
    )
    _args = ap.parse_args()

    tests = [
        ("mdio_1000m_and_100m_auto_adapt", test_mdio_1000m_and_100m_auto_adapt),
        ("dhcp_discovery_and_boot_do", test_dhcp_discovery_and_boot_do),
        ("arp_and_icmp_ping", test_arp_and_icmp_ping),
        ("full_vfs_workers_fetch_console_keepalive", test_full_vfs_workers_fetch_console_keepalive),
        ("static_ip_and_manual_server", test_static_ip_and_manual_server),
        ("cable_unplugged_uart_fallback", test_cable_unplugged_uart_fallback),
        ("live_udp_socket_forwarding", test_live_udp_socket_forwarding),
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

    print(f"\nEthernet ThinServer test summary: {passed}/{len(tests)} passed")
    return 0 if passed == len(tests) else 1


if __name__ == "__main__":
    raise SystemExit(main())
