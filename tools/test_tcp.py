#!/usr/bin/env python3
"""
Phase 7 Track 7.3c: End-to-End Lightweight TCP/IP Verification (`os_tcp.a4`).

Runs `build/os/tcp_test.bin` on `mr4sim.MicroRISC4Sim` with `VirtualEthMac`
connected to a virtual RFC 9293 TCP echo peer (`192.168.10.1:8080`), testing:
  1. ARP resolution + 3-way handshake (SYN w/ MSS=256 -> SYN-ACK -> ACK)
  2. Data transfer & echo ("HELLO TCP\\n")
  3. Dropped-segment retransmit recovery (drops 1st PSH+ACK data segment)
  4. Graceful FIN teardown
"""

from __future__ import annotations

import struct
import sys
import os

REPO_ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
sys.path.insert(0, os.path.join(REPO_ROOT, "tools"))

import mr4sim  # noqa: E402

PEER_MAC = bytes([0x02, 0x11, 0x22, 0x33, 0x44, 0x55])
PEER_IP = bytes([192, 168, 10, 1])
PEER_PORT = 8080


def ip_checksum(data: bytes) -> int:
    if len(data) & 1:
        data += b"\x00"
    s = sum(struct.unpack(f"!{len(data) // 2}H", data))
    while s >> 16:
        s = (s & 0xFFFF) + (s >> 16)
    return (~s) & 0xFFFF


def build_arp_reply(dst_mac: bytes, dst_ip: bytes) -> bytes:
    eth = dst_mac + PEER_MAC + struct.pack("!H", 0x0806)
    arp = struct.pack("!HHBBH", 1, 0x0800, 6, 4, 2) + PEER_MAC + PEER_IP + dst_mac + dst_ip
    return eth + arp


def build_tcp_frame(
    dst_mac: bytes,
    dst_ip: bytes,
    dst_port: int,
    seq: int,
    ack: int,
    flags: int,
    payload: bytes = b"",
) -> bytes:
    tcp_hdr = struct.pack(
        "!HHLLBBHHH",
        PEER_PORT,
        dst_port,
        seq & 0xFFFFFFFF,
        ack & 0xFFFFFFFF,
        0x50,
        flags,
        4096,
        0,
        0,
    )
    tcp_len = len(tcp_hdr) + len(payload)
    pseudo = PEER_IP + dst_ip + struct.pack("!BBH", 0, 6, tcp_len)
    ck = ip_checksum(pseudo + tcp_hdr + payload)
    tcp_hdr = tcp_hdr[:16] + struct.pack("!H", ck) + tcp_hdr[18:]

    ip_len = 20 + tcp_len
    ip_hdr = struct.pack(
        "!BBHHHBBH4s4s",
        0x45,
        0,
        ip_len,
        0x1234,
        0x4000,
        64,
        6,
        0,
        PEER_IP,
        dst_ip,
    )
    ip_ck = ip_checksum(ip_hdr)
    ip_hdr = ip_hdr[:10] + struct.pack("!H", ip_ck) + ip_hdr[12:]
    eth = dst_mac + PEER_MAC + struct.pack("!H", 0x0800)
    return eth + ip_hdr + tcp_hdr + payload


class TcpEchoPeer:
    def __init__(self, drop_first_data: bool = False, send_rst_on_syn: bool = False):
        self.drop_first_data = drop_first_data
        self.send_rst_on_syn = send_rst_on_syn
        self.dropped_once = False
        self.seen_syn = False
        self.seen_fin = False
        self.sent_rst = False
        self.retransmits = 0
        self.last_data_seq = None
        self.peer_seq = 0x0002_0000
        self.peer_ack = 0
        self.client_mac = b""
        self.client_ip = b""
        self.client_port = 0

    def handle_tx(self, frame: bytes, mac: mr4sim.EthMacSim) -> None:
        if len(frame) < 14:
            return
        etype = struct.unpack("!H", frame[12:14])[0]
        if etype == 0x0806 and len(frame) >= 42:
            op = struct.unpack("!H", frame[20:22])[0]
            tpa = frame[38:42]
            if op == 1 and tpa == PEER_IP:
                sha = frame[22:28]
                spa = frame[28:32]
                mac.enqueue_rx(build_arp_reply(sha, spa))
            return

        if etype != 0x0800 or len(frame) < 54:
            return
        proto = frame[23]
        if proto != 6:
            return
        ip_len = struct.unpack("!H", frame[16:18])[0]
        src_ip = frame[26:30]
        dst_ip = frame[30:34]
        if dst_ip != PEER_IP:
            return
        tcp = frame[34 : 14 + ip_len]
        sport, dport, seq, ack, doff_b, flags = struct.unpack("!HHLLBB", tcp[:14])
        if dport != PEER_PORT:
            return
        doff = ((doff_b >> 4) & 0xF) * 4
        payload = tcp[doff:]

        # Verify TCP checksum
        pseudo = src_ip + dst_ip + struct.pack("!BBH", 0, 6, len(tcp))
        assert ip_checksum(pseudo + tcp) == 0, "Bad TCP checksum from MicroRISC4!"

        self.client_mac = frame[6:12]
        self.client_ip = src_ip
        self.client_port = sport

        if flags & 0x02:  # SYN
            self.seen_syn = True
            self.peer_ack = (seq + 1) & 0xFFFFFFFF
            if self.send_rst_on_syn:
                self.sent_rst = True
                mac.enqueue_rx(
                    build_tcp_frame(
                        self.client_mac, self.client_ip, self.client_port,
                        0, self.peer_ack, 0x14  # RST|ACK
                    )
                )
                return
            mac.enqueue_rx(
                build_tcp_frame(
                    self.client_mac, self.client_ip, self.client_port,
                    self.peer_seq, self.peer_ack, 0x12  # SYN|ACK
                )
            )
            self.peer_seq = (self.peer_seq + 1) & 0xFFFFFFFF
            return

        if len(payload) > 0:
            if self.drop_first_data and not self.dropped_once:
                self.dropped_once = True
                self.last_data_seq = seq
                return  # Intentionally drop first data segment!
            if self.last_data_seq is not None and seq == self.last_data_seq:
                self.retransmits += 1
            self.peer_ack = (seq + len(payload)) & 0xFFFFFFFF
            # Echo payload back immediately with ACK|PSH
            mac.enqueue_rx(
                build_tcp_frame(
                    self.client_mac, self.client_ip, self.client_port,
                    self.peer_seq, self.peer_ack, 0x18, payload
                )
            )
            self.peer_seq = (self.peer_seq + len(payload)) & 0xFFFFFFFF
            return

        if flags & 0x01:  # FIN
            self.seen_fin = True
            self.peer_ack = (seq + 1) & 0xFFFFFFFF
            mac.enqueue_rx(
                build_tcp_frame(
                    self.client_mac, self.client_ip, self.client_port,
                    self.peer_seq, self.peer_ack, 0x11  # FIN|ACK
                )
            )
            self.peer_seq = (self.peer_seq + 1) & 0xFFFFFFFF


class LoopbackEthLan:
    def __init__(self, peer: TcpEchoPeer):
        self.peer = peer
        self.mac = None
        self.link_up = True
        self.speed_mbps = 1000

    def attach(self, mac_sim) -> None:
        self.mac = mac_sim

    def poll_host_udp(self) -> None:
        return None

    def on_client_tx(self, frame: bytes) -> None:
        self.peer.handle_tx(frame, self.mac)


def run_case(
    name: str,
    drop_first_data: bool = False,
    send_rst_on_syn: bool = False,
) -> None:
    bin_path = os.path.join(REPO_ROOT, "build", "os", "tcp_test.bin")
    assert os.path.exists(bin_path), f"Missing {bin_path}; run ./mbuild first"

    peer = TcpEchoPeer(drop_first_data=drop_first_data, send_rst_on_syn=send_rst_on_syn)
    lan = LoopbackEthLan(peer)
    eth_mac = mr4sim.EthMacSim(lan=lan)

    out_bytes = bytearray()

    sim = mr4sim.MicroRISC4Sim(trace=False)
    sim.enable_eth = True
    sim.eth_mac = eth_mac
    sim.load_binary(bin_path, offset=0x0000)
    sim.pc = 0x0100

    orig_write = sim.write_mem

    def capture_write(addr: int, val: int):
        if addr == mr4sim.ADDR_UART_TX:
            out_bytes.append(val & 0xFF)
            return
        return orig_write(addr, val)

    sim.write_mem = capture_write

    for _ in range(1_500_000):
        if sim.halted or b"\r\n" in out_bytes:
            break
        sim.step()

    out = out_bytes.decode("ascii", errors="replace")
    print(f"[{name}] output={out.strip()!r} syn={peer.seen_syn} fin={peer.seen_fin} rst={peer.sent_rst} rtx={peer.retransmits}")
    assert peer.seen_syn, f"[{name}] did not see SYN"
    if send_rst_on_syn:
        assert peer.sent_rst, f"[{name}] did not send RST"
        assert "TCP_ERR:OPEN:4" in out, f"[{name}] expected RST open error, got: {out!r}"
        return
    assert peer.seen_fin, f"[{name}] did not see FIN"
    assert "TCP_ECHO_OK:HELLO TCP" in out, f"[{name}] unexpected output: {out!r}"
    if drop_first_data:
        assert peer.retransmits >= 1, f"[{name}] expected at least 1 retransmit!"


def main() -> int:
    run_case("tcp_echo_clean", drop_first_data=False)
    run_case("tcp_echo_loss_retransmit", drop_first_data=True)
    run_case("tcp_rst_teardown", send_rst_on_syn=True)
    print("Track 7.3c TCP verification: 3/3 passed!")
    return 0


if __name__ == "__main__":
    sys.exit(main())
