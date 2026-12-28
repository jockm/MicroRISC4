import math
#!/usr/bin/env python3
"""
tools/mr4sim.py - Instruction-level simulator for the MicroRISC4 architecture.

Features:
  - 16-bit word-addressed memory space (64K words: 0x0000 - 0xFFFF).
  - Little-endian binary file loading (Slot 0 in byte 0, Slot 1 in byte 1).
  - Dual-slot instruction packing per word.
  - Native AND (Opcode 0xA).
  - Dedicated hardware shadow registers and exchange (XCHG Rr, Opcode 0xB, sub 0x3).
  - Full Descending stack:
      * LD Rr, (Rl++) -> Post-increment load (Pop, Opcode 0x4)
      * LD (--Rr), Rl -> Pre-decrement store (Push, Opcode 0x5)
  - Word-aligned instructions: PUSH8, LINK, TRAP (Slot 1 violation faulting).
  - Non-blocking MMIO UART at 0x000E (RX) and 0x000F (TX).
  - Interactive (m4db) debugger with symbol mapping, breakpoints, watchpoints,
    load, save, and arbitrary jump execution.
"""

import sys
from pathlib import Path
import os
import argparse
import select
import socket
import struct
import wave
from collections import deque

try:
    import readline
except ImportError:
    pass

IS_WINDOWS = sys.platform.startswith("win")
if IS_WINDOWS:
    import msvcrt
else:
    import tty
    import termios

MEM_WORDS       = 65536
WORD_MASK       = 0xFFFF
ADDR_MASK       = 0xFFFF
BYTE_MASK       = 0xFF

ADDR_UART_RX    = 0x000E
ADDR_UART_TX    = 0x000F
ADDR_CPU_VER    = 0x001B  # RO: {major[7:0], minor[7:0]} = 0x0001 (v0.1)
ADDR_CPU_CAPS   = 0x001C  # RO: Primary 16-bit capability bitmask
ADDR_CPU_CAPS2  = 0x001D  # RO: Expansion capability word (b0 = Sleep/PWR_CTRL)
ADDR_EPC        = 0x001E
ADDR_PWR_CTRL   = 0x001F  # R/W: Power & Sleep Control Register (CPU_CAPS2.b0)
ADDR_RESET_VEC  = 0x0100

CAP2_SLEEP       = 1 << 0  # 0x0001: Hardware core sleep (PWR_CTRL) + wake
CAP2_CONVEYOR    = 1 << 1  # 0x0002: Zero-copy rotating Memory Conveyor @ 0x002C-0x002F
CAP2_BANKING     = 1 << 2  # 0x0004: 4x16K-word Bank Switching / Simple MMU @ 0x0060-0x0063
CAP2_AUDIO_I2S   = 1 << 3  # 0x0008: Audio I2S TX FIFO @ 0x0068-0x006B

ADDR_BANK_SEL0   = 0x0060
ADDR_BANK_SEL3   = 0x0063
ADDR_AUDIO_DATA  = 0x0068  # W: Push mono or interleaved L/R 16-bit PCM sample
ADDR_AUDIO_CTRL  = 0x0069  # R/W: b0=EN, b1=STEREO, b2=OFFSET_BIN, b3=WM_IRQ, b4=RESET
ADDR_AUDIO_STAT  = 0x006A  # R/W1C: [8:0]=fill, b12=EMPTY, b13=FULL, b14=WM, b15=UNDERRUN
ADDR_AUDIO_DIV   = 0x006B  # R/W: Sample-rate clock divider
AUDIO_CTRL_EN         = 1 << 0
AUDIO_CTRL_STEREO     = 1 << 1
AUDIO_CTRL_OFFSET_BIN = 1 << 2
AUDIO_CTRL_WM_IRQ     = 1 << 3
AUDIO_CTRL_RESET      = 1 << 4
AUDIO_STAT_EMPTY      = 1 << 12
AUDIO_STAT_FULL       = 1 << 13
AUDIO_STAT_WM         = 1 << 14
AUDIO_STAT_UNDERRUN   = 1 << 15
DEFAULT_AUDIO_RATE    = 32000
BANK_WIN_WORDS   = 16384
DEFAULT_BANK_CNT = 16      # 16 x 16K words = 512 KB/core

ADDR_CONV_CTRL   = 0x002C  # W: b0=READY, b1=FLUSH, b2=ABORT/RESET
ADDR_CONV_STAT   = 0x002D  # R: b0=READY_Q, b1=BUSY, b2=STEP_PULSE, [15:8]=SLOT_IDX
ADDR_CONV_BASE   = 0x002E  # R: logical window base (MEM_WORDS - conveyor_words)
ADDR_CONV_EPOCH  = 0x002F  # R: monotonic 16-bit step epoch counter
CONV_CTRL_READY  = 1 << 0
CONV_CTRL_FLUSH  = 1 << 1
CONV_CTRL_RESET  = 1 << 2
CONV_STAT_READY  = 1 << 0
CONV_STAT_BUSY   = 1 << 1
CONV_STAT_STEP   = 1 << 2
CONV_SLOT_SHIFT  = 8
DEFAULT_CONVEYOR_WORDS = 1024
PWR_SLEEP_REQ    = 1 << 0
PWR_WAKE_NOC_RX  = 1 << 1
PWR_WAKE_TRAP14  = 1 << 2
PWR_WAKE_UART_RX = 1 << 3
PWR_WAKE_TIMER   = 1 << 4
PWR_LAST_WAKE_SH = 8

CPU_VERSION_WORD = 0x0001  # v0.1
CAP_SHADOW_REGS  = 1 << 0
CAP_CPUID        = 1 << 1
CAP_UART         = 1 << 2
CAP_MATH_ACCEL   = 1 << 3
CAP_FPU          = 1 << 4
CAP_SPI          = 1 << 5
CAP_NOC          = 1 << 6
CAP_CROSS_TRAPS  = 1 << 7
CAP_EPC_ERET     = 1 << 8
CAP_SDRAM_CACHE  = 1 << 9
CAP_PIPELINED    = 1 << 10
CAP_FP4          = 1 << 11
CAP_VEC          = 1 << 12
CAP_ETH          = 1 << 13
CAP_FP8          = 1 << 14
CAP_BF16         = 1 << 15
ADDR_ETH_CTRL_STAT = 0x0048
ADDR_ETH_RX_LEN    = 0x0049
ADDR_ETH_DATA      = 0x004A
ADDR_ETH_TX_LEN    = 0x004B
ADDR_ETH_MAC0      = 0x004C
ADDR_ETH_MAC1      = 0x004D
ADDR_ETH_MAC2      = 0x004E
ADDR_ETH_MDIO      = 0x004F
TRAP_BASE       = 0x0100

# MicroRISC4 Primary Opcodes (Bits [7:4] / [15:12])
OP_LD_REG       = 0x0
OP_LD_IMM4      = 0x1
OP_LD_PEEK      = 0x2
OP_LD_POKE      = 0x3
OP_LD_POP       = 0x4  # LD Rr, (Rl++)
OP_LD_PUSH      = 0x5  # LD (--Rr), Rl
OP_ADD          = 0x6
OP_SUB          = 0x7
OP_OR           = 0x8
OP_XOR          = 0x9
OP_AND          = 0xA  # Native single-cycle AND
OP_SHIFT        = 0xB
OP_ROT_INC_DEC  = 0xC
OP_JMP_Z        = 0xD
OP_JMP_M        = 0xE
OP_JMP_SPECIAL  = 0xF

# Sub-Opcodes for OP_SHIFT (0xB)
SUB_SHIFT_L     = 0x0
SUB_SHIFT_R     = 0x1
SUB_SHIFT_AR    = 0x2
SUB_SHIFT_XCHG  = 0x3

# Sub-Opcodes for OP_ROT_INC_DEC (0xC)
SUB_ROT_L       = 0x0
SUB_ROT_R       = 0x1
SUB_INC         = 0x2
SUB_DEC         = 0x3

# Sub-Opcodes for OP_JMP_SPECIAL (0xF)
SUB_JMP         = 0x0
SUB_LINK        = 0x1
SUB_PUSH8       = 0x2
SUB_TRAP        = 0x3


class RawTerminal:
    """Context manager for raw terminal I/O on POSIX platforms."""
    def __enter__(self):
        if not IS_WINDOWS and sys.stdin.isatty():
            self.old_settings = termios.tcgetattr(sys.stdin)
            tty.setcbreak(sys.stdin.fileno())
        return self

    def __exit__(self, exc_type, exc_val, exc_tb):
        if not IS_WINDOWS and sys.stdin.isatty():
            termios.tcsetattr(sys.stdin, termios.TCSADRAIN, self.old_settings)



class SpiSdCard:
    """Minimal SDHC/SDv2 SPI block device model for mr4sim (--sd-image)."""
    def __init__(self, image_bytes: bytes):
        self.image = bytearray(image_bytes)
        if len(self.image) % 512 != 0:
            self.image.extend(b"\x00" * (512 - (len(self.image) % 512)))
        self.cs_n = 1
        self.fast_clk = 0
        self.cmd_buf = []
        self.tx_queue = []
        self.app_cmd = False
        self.write_state = 0
        self.write_lba = 0
        self.write_buf = bytearray()

    def set_ctrl(self, val: int):
        prev_cs = self.cs_n
        self.cs_n = val & 1
        self.fast_clk = (val >> 1) & 1
        if self.cs_n == 1 and prev_cs == 0:
            self.cmd_buf.clear()
            self.tx_queue.clear()
            self.write_state = 0
            self.write_buf.clear()

    def status(self) -> int:
        return 0  # never busy

    def xfer(self, byte_val: int) -> int:
        b = byte_val & 0xFF
        if self.cs_n == 1:
            return 0xFF

        if self.write_state == 1:
            if self.tx_queue:
                return self.tx_queue.pop(0)
            if b == 0xFE:
                self.write_state = 2
                self.write_buf.clear()
            return 0xFF

        if self.write_state == 2:
            self.write_buf.append(b)
            if len(self.write_buf) == 514:
                off = self.write_lba * 512
                if off + 512 <= len(self.image):
                    self.image[off:off + 512] = self.write_buf[:512]
                self.write_state = 0
                self.write_buf.clear()
                self.tx_queue = [0x05, 0xFF]  # Data Accepted, then ready
            return 0xFF

        if not self.cmd_buf:
            if (b & 0xC0) == 0x40:
                self.cmd_buf.append(b)
                return 0xFF
            return self.tx_queue.pop(0) if self.tx_queue else 0xFF

        self.cmd_buf.append(b)
        if len(self.cmd_buf) < 6:
            return 0xFF

        cmd = self.cmd_buf[0] & 0x3F
        arg = (self.cmd_buf[1] << 24) | (self.cmd_buf[2] << 16) | (self.cmd_buf[3] << 8) | self.cmd_buf[4]
        self.cmd_buf.clear()

        if cmd == 0:  # CMD0: GO_IDLE_STATE
            self.app_cmd = False
            self.tx_queue = [0x01]
        elif cmd == 8:  # CMD8: SEND_IF_COND
            self.app_cmd = False
            self.tx_queue = [0x01, 0x00, 0x00, 0x01, (arg & 0xFF)]
        elif cmd == 55:  # CMD55: APP_CMD
            self.app_cmd = True
            self.tx_queue = [0x01]
        elif cmd == 41 and self.app_cmd:  # ACMD41: SD_SEND_OP_COND
            self.app_cmd = False
            self.tx_queue = [0x00]
        elif cmd == 17:  # CMD17: READ_SINGLE_BLOCK (SDHC = block address)
            self.app_cmd = False
            lba = arg & 0xFFFFFFFF
            off = lba * 512
            sector = bytes(self.image[off:off + 512])
            if len(sector) < 512:
                sector = sector + (b"\x00" * (512 - len(sector)))
            self.tx_queue = [0x00, 0xFF, 0xFE] + list(sector) + [0xFF, 0xFF]
        elif cmd == 24:  # CMD24: WRITE_BLOCK (SDHC = block address)
            self.app_cmd = False
            self.write_lba = arg & 0xFFFFFFFF
            self.write_state = 1
            self.write_buf.clear()
            self.tx_queue = [0x00]
        else:
            self.app_cmd = False
            self.tx_queue = [0x00]

        return 0xFF

# === RGMII 1000M/100M Ethernet MAC + RTL8211FD MDIO + Virtual LAN Simulator ===
def _eth_ip_bytes(ip_str: str) -> bytes:
    parts = [int(p) & 0xFF for p in ip_str.strip().split(".")]
    assert len(parts) == 4
    return bytes(parts)


def _eth_bytes_ip(b: bytes) -> str:
    return ".".join(str(x) for x in b[:4])


def _eth_inet_checksum(data: bytes) -> int:
    if len(data) & 1:
        data = data + b"\x00"
    total = 0
    for i in range(0, len(data), 2):
        total += (data[i] << 8) | data[i + 1]
    while total >> 16:
        total = (total & 0xFFFF) + (total >> 16)
    return (~total) & 0xFFFF


class Rtl8211fdMdioSim:
    """Bit-banged Clause-22 MDIO responder emulating Realtek RTL8211FD."""

    def __init__(self, phy_addr: int = 1, link_up: bool = True, speed_mbps: int = 1000):
        self.phy_addr = phy_addr & 0x1F
        self.link_up = link_up
        self.speed_mbps = 1000 if speed_mbps == 1000 else 100
        self.cur_page = 0
        self.pages: dict[int, dict[int, int]] = {
            0x0D08: {17: 0x0000, 21: 0x0000},
        }
        self._last_mdc = 0
        self._oe = 0
        self._o = 0
        self._mdio_in = 1
        self._state = "IDLE"
        self._ones = 0
        self._hdr_bits: list[int] = []
        self._bit_idx = 0
        self._cur_op = 0
        self._cur_phy = 0
        self._cur_reg = 0
        self._cur_val = 0
        self._wr_data = 0

    @property
    def txdly_enabled(self) -> bool:
        return (self.pages.get(0x0D08, {}).get(17, 0) & 0x0100) != 0

    @property
    def rxdly_enabled(self) -> bool:
        return (self.pages.get(0x0D08, {}).get(21, 0) & 0x0008) != 0

    def _read_reg(self, reg: int) -> int:
        if reg == 31:
            return self.cur_page & 0xFFFF
        if self.cur_page == 0x0D08:
            return self.pages[0x0D08].get(reg, 0x0000) & 0xFFFF
        if self.cur_page == 0x0A43 and reg == 26:
            if not self.link_up:
                return 0x0000
            spd = 0x0020 if self.speed_mbps == 1000 else 0x0010
            return 0x0008 | 0x0004 | spd  # duplex=1, link=1, speed=1000/100
        # Standard IEEE 802.3 Clause-22 registers (page 0)
        if reg == 0:
            return 0x1140
        if reg == 1:
            return 0x796D if self.link_up else 0x7949
        if reg == 2:
            return 0x001C
        if reg == 3:
            return 0xC916
        if reg == 9:
            return 0x0200
        if reg == 10:
            return 0x3800 if (self.link_up and self.speed_mbps == 1000) else 0x0000
        return self.pages.get(self.cur_page, {}).get(reg, 0x0000) & 0xFFFF

    def _write_reg(self, reg: int, val: int) -> None:
        val &= 0xFFFF
        if reg == 31:
            self.cur_page = val
            return
        if self.cur_page == 0x0D08:
            self.pages.setdefault(0x0D08, {})[reg] = val
            return
        if reg == 0 and (val & 0x8000):
            self.cur_page = 0
            return
        self.pages.setdefault(self.cur_page, {})[reg] = val

    def read_mmio(self) -> int:
        return ((self._mdio_in & 1) << 15) | ((self._oe & 1) << 2) | ((self._o & 1) << 1) | (self._last_mdc & 1)

    def write_mmio(self, val: int) -> None:
        mdc = val & 1
        o = (val >> 1) & 1
        oe = (val >> 2) & 1
        rising = (self._last_mdc == 0) and (mdc == 1)
        self._last_mdc = mdc
        self._o = o
        self._oe = oe
        if not rising:
            return

        if self._state == "IDLE":
            self._mdio_in = 1
            if oe and o == 1:
                self._ones += 1
            elif oe and o == 0 and self._ones >= 4:
                self._state = "START1"
                self._ones = 0
            else:
                self._ones = 0
        elif self._state == "START1":
            if oe and o == 1:
                self._state = "HDR"
                self._hdr_bits = []
            else:
                self._state = "IDLE"
                self._ones = 0
        elif self._state == "HDR":
            if not oe:
                self._state = "IDLE"
                return
            self._hdr_bits.append(o)
            if len(self._hdr_bits) == 12:
                bits = self._hdr_bits
                self._cur_op = (bits[0] << 1) | bits[1]
                phy = 0
                for b in bits[2:7]:
                    phy = (phy << 1) | b
                reg = 0
                for b in bits[7:12]:
                    reg = (reg << 1) | b
                self._cur_phy = phy
                self._cur_reg = reg
                if self._cur_op == 0b10:  # READ
                    self._cur_val = self._read_reg(reg) if phy == self.phy_addr else 0xFFFF
                    self._state = "RD_TA0"
                elif self._cur_op == 0b01:  # WRITE
                    self._state = "WR_TA0"
                else:
                    self._state = "IDLE"
        elif self._state == "RD_TA0":
            self._mdio_in = 1
            self._state = "RD_TA1"
        elif self._state == "RD_TA1":
            self._mdio_in = 0 if self._cur_phy == self.phy_addr else 1
            self._bit_idx = 0
            self._state = "RD_DATA"
        elif self._state == "RD_DATA":
            shift = 15 - self._bit_idx
            self._mdio_in = (self._cur_val >> shift) & 1
            self._bit_idx += 1
            if self._bit_idx >= 16:
                self._state = "IDLE"
                self._ones = 0
        elif self._state == "WR_TA0":
            self._state = "WR_TA1"
        elif self._state == "WR_TA1":
            self._wr_data = 0
            self._bit_idx = 0
            self._state = "WR_DATA"
        elif self._state == "WR_DATA":
            self._wr_data = ((self._wr_data << 1) | o) & 0xFFFF
            self._bit_idx += 1
            if self._bit_idx >= 16:
                if self._cur_phy == self.phy_addr:
                    self._write_reg(self._cur_reg, self._wr_data)
                self._state = "IDLE"
                self._ones = 0


class VirtualEthLan:
    """Virtual switched Ethernet LAN providing ARP, ICMP ping, DHCP & ThinServer UDP."""

    def __init__(
        self,
        *,
        speed_mbps: int = 1000,
        link_up: bool = True,
        dhcp_enabled: bool = True,
        discovery_enabled: bool = True,
        gw_ip: str = "10.0.2.2",
        offered_ip: str = "10.0.2.15",
        netmask: str = "255.255.255.0",
        thinsrv_port: int = 9000,
        mock_thinserver=None,
        udp_forward_addr: tuple[str, int] | None = None,
    ):
        self.speed_mbps = speed_mbps
        self.link_up = link_up
        self.dhcp_enabled = dhcp_enabled
        self.discovery_enabled = discovery_enabled
        self.gw_mac = b"\x02\x54\x53\x00\x00\x01"  # 02:54:53:00:00:01
        self.gw_ip_b = _eth_ip_bytes(gw_ip)
        self.offered_ip_b = _eth_ip_bytes(offered_ip)
        self.netmask_b = _eth_ip_bytes(netmask)
        self.mock_thinserver = mock_thinserver
        self.udp_forward_addr = udp_forward_addr
        self.thinsrv_port = (
            udp_forward_addr[1] if (udp_forward_addr is not None and thinsrv_port == 9000) else thinsrv_port
        )
        self._udp_sock: socket.socket | None = None
        if self.udp_forward_addr is not None:
            self._udp_sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            self._udp_sock.setblocking(False)
            self._udp_sock.bind(("0.0.0.0", 0))

        self.mac_sim: "EthMacSim | None" = None
        self.tx_frames: list[bytes] = []
        self.rx_frames: list[bytes] = []
        self.arp_table: dict[str, bytes] = {}
        self.icmp_replies: list[tuple[str, int, int, bytes]] = []
        self.last_client_mac: bytes | None = None
        self.last_client_ip_b: bytes = self.offered_ip_b
        self.last_client_port: int = 49152
        self._ip_ident = 1

    def attach(self, mac_sim: "EthMacSim") -> None:
        self.mac_sim = mac_sim

    def close(self) -> None:
        if self._udp_sock is not None:
            try:
                self._udp_sock.close()
            except OSError:
                pass
            self._udp_sock = None

    def _emit_rx(self, frame: bytes) -> None:
        if self.mac_sim is not None:
            self.rx_frames.append(frame)
            self.mac_sim.enqueue_rx(frame)

    def _build_eth_ipv4(self, dst_mac: bytes, src_mac: bytes, proto: int, src_ip: bytes, dst_ip: bytes, payload: bytes) -> bytes:
        tot_len = 20 + len(payload)
        ident = self._ip_ident
        self._ip_ident = (self._ip_ident + 1) & 0xFFFF
        ip_hdr_no_chk = struct.pack(
            "!BBHHHBBH4s4s",
            0x45, 0x00, tot_len, ident, 0x4000, 64, proto, 0, src_ip, dst_ip,
        )
        ip_chk = _eth_inet_checksum(ip_hdr_no_chk)
        ip_hdr = struct.pack(
            "!BBHHHBBH4s4s",
            0x45, 0x00, tot_len, ident, 0x4000, 64, proto, ip_chk, src_ip, dst_ip,
        )
        eth_hdr = dst_mac + src_mac + b"\x08\x00"
        return eth_hdr + ip_hdr + payload

    def _build_udp_frame(self, dst_mac: bytes, dst_ip: bytes, dst_port: int, src_port: int, udp_payload: bytes, src_ip: bytes | None = None) -> bytes:
        sip = src_ip if src_ip is not None else self.gw_ip_b
        udp_hdr = struct.pack("!HHHH", src_port & 0xFFFF, dst_port & 0xFFFF, 8 + len(udp_payload), 0)
        return self._build_eth_ipv4(dst_mac, self.gw_mac, 17, sip, dst_ip, udp_hdr + udp_payload)

    def send_server_udp(self, raw_thins_pkt: bytes, src_port: int | None = None) -> None:
        dst_mac = self.last_client_mac if self.last_client_mac is not None else (
            self.mac_sim.mac_bytes() if self.mac_sim is not None else b"\x02\x4D\x52\x34\x00\x01"
        )
        sport = self.thinsrv_port if src_port is None else src_port
        frame = self._build_udp_frame(
            dst_mac, self.last_client_ip_b, self.last_client_port, sport, raw_thins_pkt
        )
        self._emit_rx(frame)

    def inject_arp_request(self, target_ip: str, sender_ip: str | None = None, sender_mac: bytes | None = None) -> None:
        smac = sender_mac or self.gw_mac
        sip = _eth_ip_bytes(sender_ip) if sender_ip else self.gw_ip_b
        tip = _eth_ip_bytes(target_ip)
        eth = b"\xFF\xFF\xFF\xFF\xFF\xFF" + smac + b"\x08\x06"
        arp = struct.pack("!HHBBH6s4s6s4s", 1, 0x0800, 6, 4, 1, smac, sip, b"\x00" * 6, tip)
        self._emit_rx(eth + arp)

    def inject_icmp_ping(self, dst_ip: str, dst_mac: bytes, ident: int = 0x1234, seq: int = 1, data: bytes = b"mr4ping!") -> None:
        icmp_no_chk = struct.pack("!BBHHH", 8, 0, 0, ident & 0xFFFF, seq & 0xFFFF) + data
        chk = _eth_inet_checksum(icmp_no_chk)
        icmp = struct.pack("!BBHHH", 8, 0, chk, ident & 0xFFFF, seq & 0xFFFF) + data
        frame = self._build_eth_ipv4(dst_mac, self.gw_mac, 1, self.gw_ip_b, _eth_ip_bytes(dst_ip), icmp)
        self._emit_rx(frame)

    def poll_host_udp(self) -> None:
        if self._udp_sock is None:
            return
        while True:
            try:
                data, _addr = self._udp_sock.recvfrom(4096)
            except BlockingIOError:
                break
            except OSError:
                break
            if data:
                self.send_server_udp(data)

    def _handle_dhcp(self, src_mac: bytes, bootp: bytes) -> None:
        if not self.dhcp_enabled or len(bootp) < 240:
            return
        if bootp[236:240] != b"\x63\x82\x53\x63":
            return
        xid = bootp[4:8]
        chaddr = bootp[28:34]
        opts = bootp[240:]
        msg_type = 0
        pos = 0
        while pos < len(opts):
            code = opts[pos]
            if code == 255:
                break
            if code == 0:
                pos += 1
                continue
            if pos + 1 >= len(opts):
                break
            olen = opts[pos + 1]
            oval = opts[pos + 2 : pos + 2 + olen]
            if code == 53 and len(oval) >= 1:
                msg_type = oval[0]
            pos += 2 + olen
        if msg_type == 1:
            reply_type = 2  # DHCPOFFER
        elif msg_type == 3:
            reply_type = 5  # DHCPACK
        else:
            return

        hdr = bytearray(236)
        hdr[0] = 2  # BOOTREPLY
        hdr[1] = 1  # Ethernet
        hdr[2] = 6
        hdr[4:8] = xid
        hdr[16:20] = self.offered_ip_b   # yiaddr
        hdr[20:24] = self.gw_ip_b        # siaddr
        hdr[28:34] = chaddr
        reply_opts = bytes([
            53, 1, reply_type,
            1, 4, *self.netmask_b,
            3, 4, *self.gw_ip_b,
            54, 4, *self.gw_ip_b,
            51, 4, 0x00, 0x01, 0x51, 0x80,
            255,
        ])
        dhcp_pkt = bytes(hdr) + b"\x63\x82\x53\x63" + reply_opts
        frame = self._build_udp_frame(src_mac, b"\xFF\xFF\xFF\xFF", 68, 67, dhcp_pkt)
        self._emit_rx(frame)

    def on_client_tx(self, frame: bytes) -> None:
        if len(frame) < 14:
            return
        self.tx_frames.append(frame)
        src_mac = frame[6:12]
        ethertype = struct.unpack_from("!H", frame, 12)[0]
        if ethertype == 0x0806 and len(frame) >= 42:
            htype, ptype, hlen, plen, oper = struct.unpack_from("!HHBBH", frame, 14)
            if htype == 1 and ptype == 0x0800 and hlen == 6 and plen == 4:
                sha = frame[22:28]
                spa = frame[28:32]
                tpa = frame[38:42]
                self.arp_table[_eth_bytes_ip(spa)] = sha
                if oper == 1 and tpa == self.gw_ip_b:
                    eth = sha + self.gw_mac + b"\x08\x06"
                    arp = struct.pack("!HHBBH6s4s6s4s", 1, 0x0800, 6, 4, 2, self.gw_mac, self.gw_ip_b, sha, spa)
                    self._emit_rx(eth + arp)
            return

        if ethertype != 0x0800 or len(frame) < 34:
            return
        ip_pkt = frame[14:]
        ver_ihl = ip_pkt[0]
        if (ver_ihl >> 4) != 4:
            return
        ihl = (ver_ihl & 0x0F) * 4
        ip_tot = struct.unpack_from("!H", ip_pkt, 2)[0]
        if ihl < 20 or ip_tot < ihl or ip_tot > len(ip_pkt):
            return
        proto = ip_pkt[9]
        src_ip = ip_pkt[12:16]
        dst_ip = ip_pkt[16:20]
        ip_body = ip_pkt[ihl:ip_tot]

        if proto == 1 and len(ip_body) >= 8:  # ICMP
            itype, icode, _ichk, ident, seq = struct.unpack_from("!BBHHH", ip_body, 0)
            payload = ip_body[8:]
            if itype == 8 and dst_ip == self.gw_ip_b:
                r_nochk = struct.pack("!BBHHH", 0, 0, 0, ident, seq) + payload
                rchk = _eth_inet_checksum(r_nochk)
                r_icmp = struct.pack("!BBHHH", 0, 0, rchk, ident, seq) + payload
                self._emit_rx(self._build_eth_ipv4(src_mac, self.gw_mac, 1, self.gw_ip_b, src_ip, r_icmp))
            elif itype == 0:
                self.icmp_replies.append((_eth_bytes_ip(src_ip), ident, seq, payload))
            return

        if proto == 17 and len(ip_body) >= 8:  # UDP
            sport, dport, ulen, _uchk = struct.unpack_from("!HHHH", ip_body, 0)
            if ulen < 8 or ulen > len(ip_body):
                return
            udp_pay = ip_body[8:ulen]
            if dport == 67:
                self._handle_dhcp(src_mac, udp_pay)
                return
            is_thinsrv_port = (dport == self.thinsrv_port) or (
                self.udp_forward_addr is not None and dport in (9000, self.udp_forward_addr[1])
            )
            if is_thinsrv_port:
                if (not self.discovery_enabled) and len(udp_pay) >= 2 and udp_pay[1] == 0x01 and dst_ip == b"\xFF\xFF\xFF\xFF":
                    return
                self.last_client_mac = src_mac
                self.last_client_ip_b = src_ip
                self.last_client_port = sport
                if self.mock_thinserver is not None:
                    for reply in self.mock_thinserver.handle_packet(udp_pay):
                        self._emit_rx(
                            self._build_udp_frame(src_mac, src_ip, sport, self.thinsrv_port, reply)
                        )
                elif self._udp_sock is not None and self.udp_forward_addr is not None:
                    self._udp_sock.sendto(udp_pay, self.udp_forward_addr)


class EthMacSim:
    """Simulated MicroRISC4 RGMII MAC MMIO peripheral (0x0048..0x004F)."""

    def __init__(self, lan: VirtualEthLan | None = None, phy_addr: int = 1):
        self.lan = lan if lan is not None else VirtualEthLan()
        self.phy = Rtl8211fdMdioSim(
            phy_addr=phy_addr, link_up=self.lan.link_up, speed_mbps=self.lan.speed_mbps
        )
        self.lan.attach(self)
        self.mac_regs = [0x4D02, 0x3452, 0x0100]  # 02:4D:52:34:00:01
        self.mac_en = 1
        self.speed_1000 = 1
        self.promisc = 0
        self.tx_ovf = 0
        self.rx_ovf = 0
        self.tx_words: list[int] = []
        self.rx_queue: deque[bytes] = deque()
        self.rx_word_idx = 0

    def mac_bytes(self) -> bytes:
        return struct.pack("<HHH", self.mac_regs[0], self.mac_regs[1], self.mac_regs[2])

    def enqueue_rx(self, frame: bytes) -> None:
        if not self.mac_en or not self.phy.link_up:
            return
        if len(frame) < 14 or len(frame) > 1514:
            return
        dst = frame[:6]
        if not self.promisc and dst != b"\xFF\xFF\xFF\xFF\xFF\xFF" and dst != self.mac_bytes():
            return
        if len(frame) < 60:
            frame = frame + (b"\x00" * (60 - len(frame)))
        if len(self.rx_queue) >= 16:
            self.rx_ovf = 1
            return
        self.rx_queue.append(frame)

    def read_reg(self, addr: int) -> int:
        if addr == ADDR_ETH_CTRL_STAT:
            self.lan.poll_host_udp()
            spd_est = 1 if (self.phy.link_up and self.phy.speed_mbps == 1000) else 0
            rx_avail = 1 if self.rx_queue else 0
            return (
                (spd_est << 15)
                | (self.tx_ovf << 3)
                | (self.rx_ovf << 2)
                | (1 << 1)  # tx_rdy = 1
                | rx_avail
            )
        if addr == ADDR_ETH_RX_LEN:
            self.lan.poll_host_udp()
            return len(self.rx_queue[0]) if self.rx_queue else 0
        if addr == ADDR_ETH_DATA:
            if not self.rx_queue:
                return 0
            frame = self.rx_queue[0]
            off = self.rx_word_idx * 2
            lo = frame[off] if off < len(frame) else 0
            hi = frame[off + 1] if (off + 1) < len(frame) else 0
            self.rx_word_idx += 1
            if self.rx_word_idx >= ((len(frame) + 1) // 2):
                self.rx_queue.popleft()
                self.rx_word_idx = 0
            return lo | (hi << 8)
        if addr == ADDR_ETH_TX_LEN:
            return 0
        if addr == ADDR_ETH_MAC0:
            return self.mac_regs[0] & 0xFFFF
        if addr == ADDR_ETH_MAC1:
            return self.mac_regs[1] & 0xFFFF
        if addr == ADDR_ETH_MAC2:
            return self.mac_regs[2] & 0xFFFF
        if addr == ADDR_ETH_MDIO:
            return self.phy.read_mmio() & 0xFFFF
        return 0

    def write_reg(self, addr: int, val: int) -> None:
        val &= 0xFFFF
        if addr == ADDR_ETH_CTRL_STAT:
            self.mac_en = val & 1
            self.speed_1000 = (val >> 1) & 1
            self.promisc = (val >> 2) & 1
            if val & 0x8000:
                self.tx_words.clear()
                self.rx_queue.clear()
                self.rx_word_idx = 0
                self.tx_ovf = 0
                self.rx_ovf = 0
        elif addr == ADDR_ETH_RX_LEN:
            if self.rx_queue:
                self.rx_queue.popleft()
                self.rx_word_idx = 0
        elif addr == ADDR_ETH_DATA:
            if len(self.tx_words) < 768:
                self.tx_words.append(val)
            else:
                self.tx_ovf = 1
        elif addr == ADDR_ETH_TX_LEN:
            raw = b"".join(struct.pack("<H", w) for w in self.tx_words)
            self.tx_words.clear()
            if 14 <= val <= 1514 and self.mac_en and self.phy.link_up:
                speed_match = (self.speed_1000 == 1) == (self.phy.speed_mbps == 1000)
                if speed_match:
                    pkt = raw[:val]
                    if len(pkt) < val:
                        pkt = pkt + (b"\x00" * (val - len(pkt)))
                    if len(pkt) < 60:
                        pkt = pkt + (b"\x00" * (60 - len(pkt)))
                    self.lan.on_client_tx(pkt)
        elif addr == ADDR_ETH_MAC0:
            self.mac_regs[0] = val
        elif addr == ADDR_ETH_MAC1:
            self.mac_regs[1] = val
        elif addr == ADDR_ETH_MAC2:
            self.mac_regs[2] = val
        elif addr == ADDR_ETH_MDIO:
            self.phy.write_mmio(val)

# === Multi-Core NoC & Priority MBOX Simulator ===
ADDR_NOC_TX_DATA    = 0x0020  # W: push payload word to selected local ch (NOC_SEL_CH)
ADDR_NOC_SEL_CH     = 0x0021  # R/W: select local channel index [0..num_ch-1]
ADDR_NOC_RX_DATA    = 0x0022  # R: FIFO.R (pop from selected local RX channel FIFO)
ADDR_NOC_RX_STAT    = 0x0023  # R: FIFO.STAT (b0=not_empty, b1=full, b2=tx_ready, b[15:8]=rx_count)
ADDR_NOC_RX_TRYR    = 0x0024  # R: FIFO.TRYR (non-blocking pop; returns 0x0000 if empty)
ADDR_NOC_MBOX_SEND  = 0x0025  # W: send priority MBOX word to mapped (dst_core, dst_ch)
ADDR_NOC_MBOX_DATA  = 0x0026  # R: pop oldest incoming MBOX payload word (0x0000 if none)
ADDR_NOC_MBOX_SRC   = 0x0027  # R: {src_core[7:0], src_ch[7:0]} of last/queued MBOX
ADDR_NOC_CFG_CH_IDX = 0x0028  # W: select channel table entry local_ch to configure
ADDR_NOC_CFG_CH_MAP = 0x0029  # R/W: {dst_core[7:0], dst_ch[7:0]} for selected local_ch
ADDR_NOC_INFO       = 0x002A  # R: {num_channels[7:0], num_cores[7:0]} topology discovery

class NocPacket:
    __slots__ = ("pkt_type", "src_core", "src_ch", "dst_core", "dst_ch", "payload", "hops", "_stage_node")
    def __init__(self, pkt_type: int, src_core: int, src_ch: int,
                 dst_core: int, dst_ch: int, payload: int, hops: int = 0):
        self.pkt_type = pkt_type      # 0 = DATA, 1 = MBOX (priority)
        self.src_core = src_core & 0xFF
        self.src_ch = src_ch & 0xFF
        self.dst_core = dst_core & 0xFF
        self.dst_ch = dst_ch & 0xFF
        self.payload = payload & WORD_MASK
        self.hops = hops
        self._stage_node = None

class CoreNetworkInterface:
    """Per-core NI with channel table, per-channel RX FIFOs, and priority MBOX queue."""
    def __init__(self, core_id: int, num_ch: int = 8, fifo_depth: int = 32,
                 mbox_trap_vec_offset: int = 0x0E, num_cores: int = 1):
        self.core_id = core_id
        self.num_cores = num_cores
        self.num_ch = num_ch
        self.fifo_depth = fifo_depth
        self.mbox_trap_vec_offset = mbox_trap_vec_offset & 0x0F

        self.sel_ch = 0
        self.cfg_ch_idx = 0
        # channel_table[local_ch] = (dst_core, dst_ch, valid)
        self.channel_table = [(core_id, ch % num_ch, False) for ch in range(num_ch)]

        self.rx_fifos = [deque() for _ in range(num_ch)]
        self.tx_outbox = deque()          # DATA packets waiting for local router injection
        self.mbox_outbox = deque()        # Priority MBOX packets waiting for local router
        self.mbox_inbox = deque()         # Delivered (src_core, src_ch, payload) tuples
        self.last_mbox_src = 0
        self.pending_mbox_trap = False

    def set_route(self, local_ch: int, dst_core: int, dst_ch: int, valid: bool = True):
        if 0 <= local_ch < self.num_ch:
            self.channel_table[local_ch] = (dst_core & 0xFF, dst_ch & 0xFF, bool(valid))

    def rx_stat(self, ch: int | None = None) -> int:
        idx = (self.sel_ch if ch is None else ch) % self.num_ch
        q = self.rx_fifos[idx]
        not_empty = 1 if len(q) > 0 else 0
        full = 1 if len(q) >= self.fifo_depth else 0
        tx_ready = 1 if len(self.tx_outbox) < self.fifo_depth else 0
        cnt = min(len(q), 0xFF) << 8
        return cnt | (tx_ready << 2) | (full << 1) | not_empty

    def fifo_r(self, ch: int | None = None) -> int:
        idx = (self.sel_ch if ch is None else ch) % self.num_ch
        q = self.rx_fifos[idx]
        if hasattr(self, "_rx_meta") and self._rx_meta[idx]:
            self._rx_meta[idx].popleft()
        return q.popleft() if q else 0x0000

    def fifo_tryr(self, ch: int | None = None) -> int:
        # Per spec: non-blocking read returns 0x0000 when empty
        return self.fifo_r(ch)

    def send_data(self, payload: int, ch: int | None = None) -> bool:
        idx = (self.sel_ch if ch is None else ch) % self.num_ch
        if len(self.tx_outbox) >= self.fifo_depth:
            return False
        dst_core, dst_ch, valid = self.channel_table[idx]
        if not valid:
            dst_core, dst_ch = self.core_id, idx
        self.tx_outbox.append(NocPacket(0, self.core_id, idx, dst_core, dst_ch, payload))
        return True

    def send_mbox(self, payload: int, ch: int | None = None) -> bool:
        idx = (self.sel_ch if ch is None else ch) % self.num_ch
        if len(self.mbox_outbox) >= self.fifo_depth:
            return False
        dst_core, dst_ch, valid = self.channel_table[idx]
        if not valid:
            dst_core, dst_ch = self.core_id, idx
        self.mbox_outbox.append(NocPacket(1, self.core_id, idx, dst_core, dst_ch, payload))
        return True

    def accept_packet(self, pkt: NocPacket) -> bool:
        if pkt.pkt_type == 1:
            self.mbox_inbox.append((pkt.src_core, pkt.src_ch, pkt.payload))
            self.last_mbox_src = ((pkt.src_core & 0xFF) << 8) | (pkt.src_ch & 0xFF)
            self.pending_mbox_trap = True
            return True
        ch = pkt.dst_ch % self.num_ch
        q = self.rx_fifos[ch]
        if len(q) >= self.fifo_depth:
            return False  # backpressure / hold in router
        q.append(pkt.payload)
        if not hasattr(self, "_rx_meta"):
            self._rx_meta = [deque() for _ in range(self.num_ch)]
        self._rx_meta[ch].append((pkt.src_core, pkt.src_ch))
        return True

    def pop_mbox(self) -> int:
        if self.mbox_inbox:
            _, _, payload = self.mbox_inbox.popleft()
            return payload
        return 0x0000

    def get_sel(self) -> int:
        return self.sel_ch

    def set_sel(self, val: int):
        self.sel_ch = val % self.num_ch

    def noc_info(self) -> int:
        return ((self.num_ch & 0xFF) << 8) | (self.num_cores & 0xFF)


class LeanNocNI:
    """Exact software mirror of hardware NocRouterNi (hdl/mr4/lib/noc_router.dart).

    Models the direct-addressed Lean Elastic Ring (`0x0020`-`0x002A`):
    - Shared finite RX FIFO (default 16 words)
    - 1-entry registered TX flit with real backpressure (`tx_ready` bit 2 in `NOC_STAT`)
    - 1-entry registered Doorbell/MBOX (`mbox_valid` bit 4 in `NOC_STAT`) with
      one-shot Hardware Trap 14 (re-armed when `NOC_MBOX_DATA` is read)
    - Direct `NOC_DST_CORE` (`0x0021`) with bounds check (`< num_cores`)
    - `NOC_INFO` (`0x002A`) = `(fifo_depth << 8) | num_cores`
    """
    def __init__(self, core_id: int, num_cores: int, fifo_depth: int = 16,
                 fabric: "LeanNocFabric | None" = None, sim: "MicroRISC4Sim | None" = None,
                 mesh_w: int = 0, mesh_h: int = 0):
        self.core_id = core_id
        self.num_cores = num_cores
        self.fifo_depth = fifo_depth
        self.mesh_w = mesh_w
        self.mesh_h = mesh_h
        self.fabric = fabric
        self.sim = sim

        self.dst_core = core_id % max(num_cores, 1)
        self.dst_valid = self.dst_core < num_cores
        self.rx_fifo: deque[int] = deque()
        # 1-entry TX holding register when destination is full: (is_mbox, dst_core, payload)
        self.tx_pending: tuple[bool, int, int] | None = None
        self.mbox_valid = False
        self.mbox_data = 0
        self.last_mbox_src = 0
        self.mbox_trap_inflight = False
        # Compatibility attributes for legacy read/write helpers
        self.sel_ch = self.dst_core
        self.cfg_ch_idx = 0
        self.num_ch = 1
        self.channel_table = [(self.dst_core, 0, True)]

    def get_sel(self) -> int:
        return self.dst_core

    def set_sel(self, val: int):
        val &= WORD_MASK
        self.dst_valid = val < self.num_cores
        mask = (1 << max(1, (self.num_cores - 1).bit_length())) - 1
        self.dst_core = val & mask
        self.sel_ch = self.dst_core

    def noc_info(self) -> int:
        if self.mesh_w >= 2 and self.mesh_h >= 2:
            return (((self.mesh_h & 0x0F) << 12) | ((self.mesh_w & 0x0F) << 8) | (self.num_cores & 0xFF))
        return ((self.fifo_depth & 0xFF) << 8) | (self.num_cores & 0xFF)

    def _try_deliver_tx(self) -> bool:
        if self.tx_pending is None or self.fabric is None:
            return True
        is_mbox, dst, payload = self.tx_pending
        if self.fabric.deliver(self.core_id, dst, is_mbox, payload):
            self.tx_pending = None
            return True
        return False

    def rx_stat(self) -> int:
        if self.tx_pending is not None:
            self._try_deliver_tx()
        rx_not_empty = 1 if len(self.rx_fifo) > 0 else 0
        rx_full = 1 if len(self.rx_fifo) >= self.fifo_depth else 0
        tx_empty = 1 if self.tx_pending is None else 0
        tx_ready = tx_empty
        mbox_v = 1 if self.mbox_valid else 0
        cnt = min(len(self.rx_fifo), 0xFF) << 8
        return cnt | (mbox_v << 4) | (tx_empty << 3) | (tx_ready << 2) | (rx_full << 1) | rx_not_empty

    def fifo_r(self) -> int:
        val = self.rx_fifo.popleft() if self.rx_fifo else 0x0000
        if self.fabric is not None:
            self.fabric.flush_pending()
        return val

    def fifo_tryr(self) -> int:
        return self.fifo_r()

    def send_data(self, payload: int) -> bool:
        if self.tx_pending is not None and not self._try_deliver_tx():
            return False  # Matches hardware: write dropped when tx_ready == 0
        if not self.dst_valid:
            return False
        payload &= WORD_MASK
        if self.fabric is not None and self.fabric.deliver(self.core_id, self.dst_core, False, payload):
            return True
        self.tx_pending = (False, self.dst_core, payload)
        return True

    def send_mbox(self, payload: int) -> bool:
        if self.tx_pending is not None and not self._try_deliver_tx():
            return False  # Matches hardware: write dropped when tx_ready == 0
        if not self.dst_valid:
            return False
        payload &= WORD_MASK
        if self.fabric is not None and self.fabric.deliver(self.core_id, self.dst_core, True, payload):
            return True
        self.tx_pending = (True, self.dst_core, payload)
        return True

    def pop_mbox(self) -> int:
        val = self.mbox_data if self.mbox_valid else 0x0000
        self.mbox_valid = False
        self.mbox_trap_inflight = False
        if self.fabric is not None:
            self.fabric.flush_pending()
        return val


class LeanNocFabric:
    """Connects N LeanNocNI instances with exact finite-FIFO & MBOX backpressure."""
    def __init__(self, sims: list["MicroRISC4Sim"], fifo_depth: int = 16,
                 mesh_w: int = 0, mesh_h: int = 0):
        max_cid = max((s.core_id for s in sims), default=0)
        self.num_cores = max(len(sims), max_cid + 1)
        self.fifo_depth = fifo_depth
        self.mesh_w = mesh_w
        self.mesh_h = mesh_h
        self.nis: dict[int, LeanNocNI] = {}
        for s in sims:
            ni = LeanNocNI(
                core_id=s.core_id,
                num_cores=self.num_cores,
                fifo_depth=fifo_depth,
                fabric=self,
                sim=s,
                mesh_w=mesh_w,
                mesh_h=mesh_h,
            )
            s.noc_ni = ni
            self.nis[s.core_id] = ni

    def deliver(self, src_cid: int, dst_cid: int, is_mbox: bool, payload: int) -> bool:
        dst = self.nis.get(dst_cid)
        if dst is None:
            return True  # Drop unpopulated core ID cleanly
        if is_mbox:
            if dst.mbox_valid:
                return False
            dst.mbox_valid = True
            dst.mbox_data = payload & WORD_MASK
            dst.last_mbox_src = src_cid & WORD_MASK
            if dst.sim is not None and not dst.sim.halted and not dst.mbox_trap_inflight:
                dst.mbox_trap_inflight = True
                dst.sim.pending_traps.append(14)
            return True
        if len(dst.rx_fifo) >= dst.fifo_depth:
            return False
        dst.rx_fifo.append(payload & WORD_MASK)
        return True

    def flush_pending(self):
        progressed = True
        while progressed:
            progressed = False
            for ni in self.nis.values():
                if ni.tx_pending is not None:
                    if ni._try_deliver_tx():
                        progressed = True

class NocCluster:
    """Registered ring or 2D-mesh multi-core simulator (1 cycle per registered hop)."""
    def __init__(self, num_cores: int, topology: str = "ring",
                 mesh_cols: int | None = None, fifo_depth: int = 32, num_ch: int = 8,
                 mem_words: int = MEM_WORDS,
                 sdram_cache: "SdramCacheSubsystem | None" = None,
                 cache_core_id: int | None = None,
                 cache_base_addr: int | None = 0x4000,
                 cache_fetch: bool = False):
        assert num_cores >= 1
        self.num_cores = num_cores
        self.topology = topology
        if topology == "mesh":
            self.cols = mesh_cols if mesh_cols else math.ceil(math.sqrt(num_cores))
            self.rows = math.ceil(num_cores / self.cols)
        else:
            self.cols = num_cores
            self.rows = 1

        self.cores: list[MicroRISC4Sim] = []
        self.nis: list[CoreNetworkInterface] = []
        # Registered link pipeline stage (1 hop per cluster tick)
        self._in_flight: list[NocPacket] = []
        self.completed_packets: list[NocPacket] = []
        self.cluster_cycles = 0

        self.sdram_cache = sdram_cache
        for cid in range(num_cores):
            ni = CoreNetworkInterface(cid, num_ch=num_ch, fifo_depth=fifo_depth, num_cores=num_cores)
            use_cache = (sdram_cache is not None) and (cache_core_id is None or cid == cache_core_id)
            sim = MicroRISC4Sim(
                core_id=cid,
                noc_ni=ni,
                mem_words=mem_words,
                sdram_cache=sdram_cache if use_cache else None,
                cache_base_addr=cache_base_addr if use_cache else None,
                cache_fetch=cache_fetch if use_cache else False,
            )
            self.nis.append(ni)
            self.cores.append(sim)

    def configure_route(self, src_core: int, local_ch: int, dst_core: int, dst_ch: int):
        self.nis[src_core].set_route(local_ch, dst_core, dst_ch, valid=True)

    def _next_hop(self, curr_core: int, dst_core: int) -> int:
        if curr_core == dst_core:
            return dst_core
        if self.topology == "ring":
            # Shortest direction on ring (CW vs CCW)
            cw_dist = (dst_core - curr_core) % self.num_cores
            ccw_dist = (curr_core - dst_core) % self.num_cores
            if cw_dist <= ccw_dist:
                return (curr_core + 1) % self.num_cores
            return (curr_core - 1) % self.num_cores
        elif self.topology == "mesh":
            # Dimension-ordered XY routing on 2D mesh
            cx, cy = curr_core % self.cols, curr_core // self.cols
            dx, dy = dst_core % self.cols, dst_core // self.cols
            if cx != dx:
                nx = cx + (1 if dx > cx else -1)
                return cy * self.cols + nx
            if cy != dy:
                ny = cy + (1 if dy > cy else -1)
                return ny * self.cols + cx
            return dst_core
        raise ValueError(f"Unknown NoC topology: {self.topology}")

    def tick_noc(self):
        """Advance registered router stages by 1 clock cycle (MBOX prioritized)."""
        self.cluster_cycles += 1
        next_flight: list[NocPacket] = []

        # 1. Advance packets currently on registered inter-router links
        for pkt in self._in_flight:
            pkt.hops += 1
            if pkt.dst_core == pkt._stage_node:
                accepted = self.nis[pkt.dst_core].accept_packet(pkt)
                if accepted:
                    self.completed_packets.append(pkt)
                else:
                    next_flight.append(pkt)
            else:
                hop_to = self._next_hop(pkt._stage_node, pkt.dst_core)
                pkt._stage_node = hop_to
                next_flight.append(pkt)

        # 2. Inject from each core's NI (MBOX priority ahead of DATA)
        for cid, ni in enumerate(self.nis):
            pkt = None
            if ni.mbox_outbox:
                pkt = ni.mbox_outbox.popleft()
            elif ni.tx_outbox:
                pkt = ni.tx_outbox.popleft()

            if pkt is not None:
                if pkt.dst_core == cid:
                    pkt.hops += 1
                    if not self.nis[cid].accept_packet(pkt):
                        # Re-queue at head if full
                        if pkt.pkt_type == 1:
                            ni.mbox_outbox.appendleft(pkt)
                        else:
                            ni.tx_outbox.appendleft(pkt)
                    else:
                        self.completed_packets.append(pkt)
                else:
                    pkt._stage_node = self._next_hop(cid, pkt.dst_core)
                    next_flight.append(pkt)

        self._in_flight = next_flight

        # 3. Trigger priority MBOX trap on destination cores if pending
        for cid, (sim, ni) in enumerate(zip(self.cores, self.nis)):
            if ni.pending_mbox_trap and not sim.halted:
                ni.pending_mbox_trap = False
                sim.trigger_trap(ni.mbox_trap_vec_offset)

    def step_cycle(self):
        """Step each active core, advance background SDRAM write-behind, and tick the NoC."""
        for sim in self.cores:
            if not sim.halted:
                sim.step()
        if self.sdram_cache is not None:
            self.sdram_cache.tick(1)
        self.tick_noc()


class ExecutionProfiler:
    """Dynamic instruction mix, load-use hazard, and hardware CPI profiler.

    Models exact cycle counts of the current multi-cycle `CpuCore` FSM
    (local BRAM) alongside analytical projections for the Track C.3 4-stage
    in-order pipeline (`IF -> ID/RF -> EX -> WB`) on both 2-cycle ECP5 BRAM
    and 1-cycle ASIC SRAM.
    """
    CATEGORIES = (
        "alu",
        "shift_rot_inc_dec",
        "move_ldi4",
        "nop",
        "push8",
        "load_peek",
        "load_pop",
        "store_poke",
        "store_push",
        "branch_taken",
        "branch_not_taken",
        "jmp",
        "link",
        "trap",
        "xchg",
    )

    def __init__(self):
        self.reset()

    def reset(self):
        self.counts = {k: 0 for k in self.CATEGORIES}
        self.total_insts = 0
        self.slot0_insts = 0
        self.slot1_insts = 0
        # Exact current CpuCore FSM cycles (local BRAM)
        self.hw_cycles = 0
        self.hw_load_stall_cycles = 0
        self.hw_branch_flush_cycles = 0
        self.hw_push8_bubble_cycles = 0
        # Dependency tracking for 4-stage pipeline projections
        self._load_dest_1 = None  # dest reg of load 1 slot ago
        self._load_dest_2 = None  # dest reg of load 2 slots ago
        self.load_use_dist1 = 0
        self.load_use_dist2 = 0
        self.pipe_1cyc_sram_cycles = 0
        self.pipe_2cyc_bram_cycles = 0
        # Track G.2: 5-stage pipeline + exact 16/32-entry 2-bit IF-BTB model
        self.pipe5_1cyc_nobtb_cycles = 0
        self.pipe5_2cyc_nobtb_cycles = 0
        self.pipe5_1cyc_btb16_cycles = 0
        self.pipe5_2cyc_btb16_cycles = 0
        self.pipe5_2cyc_btb32_cycles = 0
        self.btb16_hits = 0
        self.btb16_misses = 0
        self.btb32_hits = 0
        self.btb32_misses = 0
        # BTB entry: [valid, tag, slot, target, cnt(0..3)]
        self._btb16 = [[False, 0, 0, 0, 0] for _ in range(16)]
        self._btb32 = [[False, 0, 0, 0, 0] for _ in range(32)]
        self.async_traps = 0

    def _step_btb(self, table, aw: int, pc: int, slot: int, is_branch: bool, taken: bool, target: int) -> bool:
        """Exact mirror of CpuCore IF-BTB 2-bit saturating predictor.
        Returns True iff this instruction causes a branch misprediction flush."""
        mask = (1 << aw) - 1
        idx = pc & mask
        tag = pc >> aw
        ent = table[idx]
        pred_taken = ent[0] and (ent[1] == tag) and (ent[2] == slot) and ((ent[4] >> 1) == 1)
        pred_target = ent[3]
        if is_branch:
            mispredict = (taken != pred_taken) or (taken and pred_taken and target != pred_target)
            if taken:
                ent[0] = True
                ent[1] = tag
                ent[2] = slot
                ent[3] = target
                ent[4] = 3 if pred_taken else 2
            elif pred_taken:
                ent[4] = 2 if ent[4] == 3 else 1
            return mispredict
        elif taken:
            # TRAP / ERET / slot-1 fault: always flushes, never allocates BTB
            return True
        elif pred_taken:
            ent[0] = False
            ent[4] = 0
            return True
        return False

    def record_async_trap(self):
        self.async_traps += 1
        self.counts["trap"] += 1
        self.hw_cycles += 3
        self.hw_branch_flush_cycles += 3
        self.pipe_1cyc_sram_cycles += 3
        self.pipe_2cyc_bram_cycles += 4
        self.pipe5_1cyc_nobtb_cycles += 4
        self.pipe5_2cyc_nobtb_cycles += 5
        self.pipe5_1cyc_btb16_cycles += 4
        self.pipe5_2cyc_btb16_cycles += 5
        self.pipe5_2cyc_btb32_cycles += 5
        self._load_dest_2 = None
        self._load_dest_1 = None

    def _src_regs(self, opcode: int, rr: int, rl: int):
        if opcode == OP_LD_REG:
            return () if ((rr == 0 and rl == 0) or (rr == 3 and rl == 3)) else (rl,)
        if opcode == OP_LD_IMM4:
            return ()
        if opcode == OP_LD_PEEK or opcode == OP_LD_POP:
            return (rl,)
        if opcode == OP_LD_POKE or opcode == OP_LD_PUSH:
            return (rr, rl)
        if opcode in (OP_ADD, OP_SUB, OP_OR, OP_XOR, OP_AND):
            return (rr, rl)
        if opcode == OP_SHIFT or opcode == OP_ROT_INC_DEC:
            return (rl,)
        if opcode in (OP_JMP_Z, OP_JMP_M):
            return (rr, rl)
        if opcode == OP_JMP_SPECIAL:
            return (rl,)
        return ()

    def record(self, opcode: int, rr: int, rl: int, slot: int, branch_taken: bool, pc: int = 0, target: int = 0):
        self.total_insts += 1
        if slot == 0:
            self.slot0_insts += 1
        else:
            self.slot1_insts += 1

        srcs = self._src_regs(opcode, rr, rl)
        hit1 = self._load_dest_1 is not None and self._load_dest_1 in srcs
        hit2 = (not hit1) and (self._load_dest_2 is not None and self._load_dest_2 in srcs)
        if hit1:
            self.load_use_dist1 += 1
        elif hit2:
            self.load_use_dist2 += 1

        # Classify instruction + exact hardware cycles
        is_load = False
        load_dest = None
        taken_cf = False
        hw_cyc = 1
        p1_cyc = 1 + (1 if hit1 else 0)
        p2_cyc = 1 + (2 if hit1 else (1 if hit2 else 0))

        if opcode == OP_LD_REG:
            if rr == 0 and rl == 0:
                self.counts["nop"] += 1
            elif rr == 3 and rl == 3:
                self.counts["jmp"] += 1
                taken_cf = True
                hw_cyc = 4
                self.hw_branch_flush_cycles += 3
            else:
                self.counts["move_ldi4"] += 1
        elif opcode == OP_LD_IMM4:
            self.counts["move_ldi4"] += 1
        elif opcode == OP_LD_PEEK:
            self.counts["load_peek"] += 1
            is_load = True
            load_dest = rr
            hw_cyc = 4
            self.hw_load_stall_cycles += 3
        elif opcode == OP_LD_POKE:
            self.counts["store_poke"] += 1
        elif opcode == OP_LD_POP:
            self.counts["load_pop"] += 1
            is_load = True
            load_dest = rr
            hw_cyc = 4
            self.hw_load_stall_cycles += 3
        elif opcode == OP_LD_PUSH:
            self.counts["store_push"] += 1
        elif opcode in (OP_ADD, OP_SUB, OP_OR, OP_XOR, OP_AND):
            self.counts["alu"] += 1
        elif opcode == OP_SHIFT:
            if rr == SUB_SHIFT_XCHG:
                self.counts["xchg"] += 1
            else:
                self.counts["shift_rot_inc_dec"] += 1
        elif opcode == OP_ROT_INC_DEC:
            self.counts["shift_rot_inc_dec"] += 1
        elif opcode in (OP_JMP_Z, OP_JMP_M):
            if branch_taken:
                self.counts["branch_taken"] += 1
                taken_cf = True
                hw_cyc = 4
                self.hw_branch_flush_cycles += 3
            else:
                self.counts["branch_not_taken"] += 1
        elif opcode == OP_JMP_SPECIAL:
            if rr == SUB_JMP:
                self.counts["jmp"] += 1
                taken_cf = True
                hw_cyc = 4
                self.hw_branch_flush_cycles += 3
            elif rr == SUB_LINK:
                self.counts["link"] += 1
                taken_cf = True
                hw_cyc = 4
                self.hw_branch_flush_cycles += 3
            elif rr == SUB_PUSH8:
                self.counts["push8"] += 1
                hw_cyc = 2
                self.hw_push8_bubble_cycles += 1
            elif rr == SUB_TRAP:
                self.counts["trap"] += 1
                taken_cf = True
                hw_cyc = 4
                self.hw_branch_flush_cycles += 3

        is_btb_branch = (
            opcode in (OP_JMP_Z, OP_JMP_M)
            or (opcode == OP_JMP_SPECIAL and rr in (SUB_JMP, SUB_LINK))
        )
        mis16 = self._step_btb(self._btb16, 4, pc, slot, is_btb_branch, taken_cf, target)
        mis32 = self._step_btb(self._btb32, 5, pc, slot, is_btb_branch, taken_cf, target)
        if is_btb_branch:
            if mis16:
                self.btb16_misses += 1
            else:
                self.btb16_hits += 1
            if mis32:
                self.btb32_misses += 1
            else:
                self.btb32_hits += 1

        # Base load-use stall cycles for 5-stage (load launches in M, +1 cycle vs 4-stage)
        p5_1_base = 1 + (2 if hit1 else (1 if hit2 else 0))
        p5_2_base = 1 + (3 if hit1 else (2 if hit2 else 0))

        if taken_cf:
            p1_cyc += 3
            p2_cyc += 4

        self.hw_cycles += hw_cyc
        self.pipe_1cyc_sram_cycles += p1_cyc
        self.pipe_2cyc_bram_cycles += p2_cyc
        self.pipe5_1cyc_nobtb_cycles += p5_1_base + (4 if taken_cf else 0)
        self.pipe5_2cyc_nobtb_cycles += p5_2_base + (5 if taken_cf else 0)
        self.pipe5_1cyc_btb16_cycles += p5_1_base + (4 if mis16 else 0)
        self.pipe5_2cyc_btb16_cycles += p5_2_base + (5 if mis16 else 0)
        self.pipe5_2cyc_btb32_cycles += p5_2_base + (5 if mis32 else 0)

        if taken_cf:
            self._load_dest_2 = None
            self._load_dest_1 = None
        else:
            self._load_dest_2 = self._load_dest_1
            self._load_dest_1 = load_dest if is_load else None

    def summary(self) -> dict:
        n = max(1, self.total_insts)
        loads = self.counts["load_peek"] + self.counts["load_pop"]
        stores = self.counts["store_poke"] + self.counts["store_push"]
        cf_taken = (
            self.counts["branch_taken"]
            + self.counts["jmp"]
            + self.counts["link"]
            + self.counts["trap"]
        )
        cpi_cur = self.hw_cycles / n
        cpi_p2 = self.pipe_2cyc_bram_cycles / n
        cpi_p1 = self.pipe_1cyc_sram_cycles / n
        cpi_p5_2_no = self.pipe5_2cyc_nobtb_cycles / n
        cpi_p5_2_b16 = self.pipe5_2cyc_btb16_cycles / n
        cpi_p5_2_b32 = self.pipe5_2cyc_btb32_cycles / n
        cpi_p5_1_b16 = self.pipe5_1cyc_btb16_cycles / n
        br_total = max(1, self.btb16_hits + self.btb16_misses)
        return {
            "total_insts": self.total_insts,
            "slot0_insts": self.slot0_insts,
            "slot1_insts": self.slot1_insts,
            "counts": dict(self.counts),
            "loads": loads,
            "stores": stores,
            "cf_taken": cf_taken,
            "load_use_dist1": self.load_use_dist1,
            "load_use_dist2": self.load_use_dist2,
            "load_use_dist1_pct": (100.0 * self.load_use_dist1 / loads) if loads else 0.0,
            "hw_cycles": self.hw_cycles,
            "hw_cpi": cpi_cur,
            "hw_load_stall_pct": 100.0 * self.hw_load_stall_cycles / max(1, self.hw_cycles),
            "hw_branch_flush_pct": 100.0 * self.hw_branch_flush_cycles / max(1, self.hw_cycles),
            "hw_push8_bubble_pct": 100.0 * self.hw_push8_bubble_cycles / max(1, self.hw_cycles),
            "hw_nop_pct": 100.0 * self.counts["nop"] / max(1, self.hw_cycles),
            "pipe_2cyc_bram_cpi": cpi_p2,
            "pipe_2cyc_bram_ipc_gain": cpi_cur / cpi_p2 if cpi_p2 else 1.0,
            "pipe_1cyc_sram_cpi": cpi_p1,
            "pipe_1cyc_sram_ipc_gain": cpi_cur / cpi_p1 if cpi_p1 else 1.0,
            "pipe5_2cyc_nobtb_cpi": cpi_p5_2_no,
            "pipe5_2cyc_btb16_cpi": cpi_p5_2_b16,
            "pipe5_2cyc_btb32_cpi": cpi_p5_2_b32,
            "pipe5_1cyc_btb16_cpi": cpi_p5_1_b16,
            "btb16_acc_pct": 100.0 * self.btb16_hits / br_total,
            "btb32_acc_pct": 100.0 * self.btb32_hits / br_total,
        }

    def format_report(self, title: str = "MicroRISC4 Execution Profile") -> str:
        s = self.summary()
        n = max(1, s["total_insts"])
        c = s["counts"]
        lines = [
            f"=== {title} ===",
            f"Dynamic slots: {s['total_insts']:,} (Slot0: {s['slot0_insts']:,}, Slot1: {s['slot1_insts']:,})",
            f"Current CpuCore FSM (local BRAM): {s['hw_cycles']:,} cycles | CPI = {s['hw_cpi']:.3f}",
            f"  Cycle breakdown: Load stalls {s['hw_load_stall_pct']:.1f}% | Branch flushes {s['hw_branch_flush_pct']:.1f}% | PUSH8 bubbles {s['hw_push8_bubble_pct']:.1f}% | NOP slots {s['hw_nop_pct']:.1f}%",
            f"Load-Use Hazards: dist-1 = {s['load_use_dist1']:,} ({s['load_use_dist1_pct']:.1f}% of loads), dist-2 = {s['load_use_dist2']:,}",
            f"4-Stage Pipeline (2-cyc BRAM, no BTB)  : CPI = {s['pipe_2cyc_bram_cpi']:.3f} ({s['pipe_2cyc_bram_ipc_gain']:.2f}x vs FSM)",
            f"4-Stage Pipeline (1-cyc SRAM, no BTB)  : CPI = {s['pipe_1cyc_sram_cpi']:.3f} ({s['pipe_1cyc_sram_ipc_gain']:.2f}x vs FSM)",
            f"5-Stage Pipeline (2-cyc BRAM, no BTB)  : CPI = {s['pipe5_2cyc_nobtb_cpi']:.3f}",
            f"5-Stage Pipeline (2-cyc BRAM, BTB-16)  : CPI = {s['pipe5_2cyc_btb16_cpi']:.3f} (BTB-16 acc {s['btb16_acc_pct']:.1f}%)",
            f"5-Stage Pipeline (2-cyc BRAM, BTB-32)  : CPI = {s['pipe5_2cyc_btb32_cpi']:.3f} (BTB-32 acc {s['btb32_acc_pct']:.1f}%)",
            f"5-Stage Pipeline (1-cyc SRAM, BTB-16)  : CPI = {s['pipe5_1cyc_btb16_cpi']:.3f}",
            "Instruction mix:",
        ]
        for k in self.CATEGORIES:
            if c[k]:
                lines.append(f"  {k:18s}: {c[k]:10,d} ({100.0 * c[k] / n:5.1f}%)")
        return "\n".join(lines)


class ConveyorRing:
    """Zero-copy rotating Memory Conveyor ring shared across participating cores."""

    def __init__(self, sims: list["MicroRISC4Sim"], words: int = DEFAULT_CONVEYOR_WORDS):
        self.sims = list(sims)
        self.n = len(self.sims)
        self.words = words
        self.offset = 0
        self.slots = [[0] * words for _ in range(self.n)]
        for idx, s in enumerate(self.sims):
            s.enable_conveyor = True
            s.conveyor_words = words
            s.conveyor_ring = self
            s.conveyor_idx = idx
            s.conv_ready_q = False
            s.conv_step_pulse = False
            s.conv_epoch = 0

    def slot_for(self, idx: int) -> int:
        return (idx - self.offset) % self.n

    def reset(self) -> None:
        self.offset = 0
        for s in self.sims:
            s.conv_ready_q = False
            s.conv_step_pulse = False
            s.conv_epoch = 0

    def try_advance(self) -> bool:
        if self.n < 2:
            return False
        if all(s.conv_ready_q for s in self.sims):
            self.offset = (self.offset + 1) % self.n
            for s in self.sims:
                s.conv_ready_q = False
                s.conv_step_pulse = True
                s.conv_epoch = (s.conv_epoch + 1) & WORD_MASK
            return True
        return False


class MicroRISC4Sim:
    def __init__(self, trace: bool = False, core_id: int = 0, noc_ni: "CoreNetworkInterface | None" = None, mem_words: int = MEM_WORDS, sdram_cache: "SdramCacheSubsystem | None" = None, cache_base_addr: int | None = None, cache_fetch: bool = False, profile: bool = False):
        assert 1 <= mem_words <= MEM_WORDS, "Per-core memory capped at 64K words (128K bytes)"
        self.mem_words = mem_words
        self.mem = [0] * mem_words
        self.sdram_cache = sdram_cache
        self.cache_base_addr = cache_base_addr
        self.cache_fetch = cache_fetch
        self.cache_stall_cycles = 0
        self.r = [0] * 4
        self.shadow_r = [0] * 4
        self.pc = 0
        self.epc = 0
        self.trap_base = 0x0100
        self.core_id = core_id & 0xFFFF
        self.noc_ni = noc_ni if noc_ni is not None else CoreNetworkInterface(self.core_id)
        self.enable_cpuid = True
        self.enable_uart = True
        self.enable_math = False
        self.math_a_lo = 0
        self.math_a_hi = 0
        self.math_b_lo = 0
        self.math_b_hi = 0
        self.math_res_lo = 0
        self.math_res_hi = 0
        self.math_div_by_zero = 0
        self.enable_fpu = False
        self.fpu_a = 0
        self.fpu_b = 0
        self.fpu_res = 0
        self.fpu_flags = 0  # {NV(4), DZ(3), OF(2), UF(1), NX(0)}
        self.enable_fp4 = False
        self.fp4_a = 0
        self.fp4_b = 0
        self.fp4_res = 0
        self.fp4_acc = 0
        self.enable_fp8 = False
        self.fp8_a = 0
        self.fp8_b = 0
        self.fp8_res = 0
        self.fp8_acc = 0
        self.enable_bf16 = False
        self.bf16_a = 0
        self.bf16_b = 0
        self.bf16_res = 0
        self.bf16_flags = 0
        self.enable_vec = False
        self.vec_dst = 0
        self.vec_src_a = 0
        self.vec_src_b = 0
        self.vec_len = 0
        self.vec_acc = 0
        self.vec_stride = 0x0101
        self.vec_dst_stride = 0x0001
        self.eth_mac = None
        self.enable_eth = False
        self.enable_sleep = False
        self.sleeping = False
        self.wake_mask = 0
        self.last_wake_src = 0
        self.wake_timer = False
        self.sleep_cycles = 0
        self.enable_conveyor = False
        self.conveyor_words = DEFAULT_CONVEYOR_WORDS
        self.conveyor_ring = None
        self.conveyor_idx = 0
        self.conv_ready_q = False
        self.conv_step_pulse = False
        self.conv_epoch = 0
        self.enable_banking = False
        self.bank_count = DEFAULT_BANK_CNT
        self.bank_sel = [0, 1, 2, 3]
        self.bank_mem = None
        self.enable_audio = False
        self.audio_ctrl = AUDIO_CTRL_EN
        self.audio_stat = AUDIO_STAT_EMPTY | AUDIO_STAT_WM
        self.audio_div = 0
        self.audio_samples: list[int] = []
        self.audio_sample_rate = DEFAULT_AUDIO_RATE
        self.slot = 0          # 0 = Slot 0 [7:0], 1 = Slot 1 [15:8]
        self.trace = trace
        self.running = True
        self.halted = False
        self.rx_queue = deque()
        self.sd_card = None
        self.cycles = 0
        self.profiler = ExecutionProfiler() if profile else None

        # Optional inter-core FIFO (0x000A/0x000B) & Mailbox (0x000C) bus
        self.fifo_in_queue = None
        self.fifo_out_queue = None
        self.mailbox_handler = None
        self.pending_traps = deque()
        self._safe_trap_boundary = False

        # Debugger state
        self.breakpoints = set()
        self.watchpoints = set()
        self.sym_to_addr = {}
        self.addr_to_sym = {}

    def load_binary(self, filename: str, offset: int = 0):
        """Loads a binary file into 16-bit word memory (little-endian: Slot 0 low, Slot 1 high)."""
        with open(filename, "rb") as f:
            data = f.read()
        if len(data) % 2 != 0:
            data += b"\x00"
        words = len(data) // 2
        for i in range(words):
            slot0 = data[i * 2]
            slot1 = data[i * 2 + 1]
            addr = (offset + i) & ADDR_MASK
            self.mem[addr] = (slot1 << 8) | slot0

    def load_symbols(self, lst_filename: str):
        """Parses an assembler listing file (.lst) to resolve symbolic labels."""
        if not os.path.exists(lst_filename):
            return
        with open(lst_filename, "r", encoding="utf-8", errors="ignore") as f:
            for line in f:
                parts = line.strip().split()
                if len(parts) >= 2:
                    try:
                        addr = int(parts[0], 16)
                        token = parts[1]
                        if token.endswith(":"):
                            label = token[:-1]
                            self.sym_to_addr[label] = addr
                            self.addr_to_sym[addr] = label
                    except ValueError:
                        continue

    def parse_addr_or_symbol(self, token: str):
        """Resolves a hex address, decimal address, or symbol string to a 16-bit address."""
        if token in self.sym_to_addr:
            return self.sym_to_addr[token]
        try:
            return int(token, 0) & ADDR_MASK
        except ValueError:
            return None

    def _uses_sdram_cache(self, addr: int) -> bool:
        if self.sdram_cache is None:
            return False
        if self.cache_base_addr is not None:
            return (addr & ADDR_MASK) >= (self.cache_base_addr & ADDR_MASK)
        return False

    def _fp16_norm_round(self, sign: int, exp: int, sig: int) -> tuple[int, int]:
        """Exact mirror of Fpu16Accelerator _stNorm + _stRound (IEEE-754 binary16 RNE).
        sig is 15-bit {carry(14), unit(13), frac[9:0](12:3), G(2), R(1), S(0)}."""
        FLAG_NX, FLAG_UF, FLAG_OF = 1, 2, 4
        if sig == 0:
            return ((sign & 1) << 15), 0
        while sig & (1 << 14):
            sig = (sig >> 1) | (sig & 1)
            exp += 1
        if exp <= 0:
            if exp < -14:
                sig = 1
                exp = 1
            else:
                while exp <= 0:
                    sig = (sig >> 1) | (sig & 1)
                    exp += 1
        else:
            while (sig & (1 << 13)) == 0 and exp > 1:
                sig <<= 1
                exp -= 1
        unit = (sig >> 13) & 1
        frac = (sig >> 3) & 0x3FF
        g, r, s = (sig >> 2) & 1, (sig >> 1) & 1, sig & 1
        inexact = g | r | s
        rnd_up = g & (r | s | (frac & 1))
        sum12 = ((unit << 10) | frac) + rnd_up
        carry = (sum12 >> 11) & 1
        exp_cand = exp + 1 if carry else exp
        is_sub = (not carry) and (exp == 1) and (((sum12 >> 10) & 1) == 0)
        final_frac = (sum12 >> 1) & 0x3FF if carry else (sum12 & 0x3FF)
        flags = 0
        if exp_cand >= 31:
            packed = ((sign & 1) << 15) | (31 << 10)
            flags |= FLAG_OF | FLAG_NX
        elif is_sub:
            packed = ((sign & 1) << 15) | final_frac
            if inexact:
                flags |= FLAG_UF | FLAG_NX
        else:
            packed = ((sign & 1) << 15) | ((exp_cand & 0x1F) << 10) | final_frac
            if inexact:
                flags |= FLAG_NX
        return packed & 0xFFFF, flags

    def _exec_fpu_cmd(self, cmd_word: int):
        """Exact mirror of hardware Fpu16Accelerator (0x0030-0x0034, IEEE-754 binary16)."""
        FLAG_NX, FLAG_UF, FLAG_OF, FLAG_DZ, FLAG_NV = 1, 2, 4, 8, 16
        QNAN = 0x7E00
        if cmd_word & 0x8000:
            self.fpu_flags = 0
        q15_mode = bool(cmd_word & 0x4000)
        cmd = cmd_word & 0x0F
        a = self.fpu_a & 0xFFFF
        b = self.fpu_b & 0xFFFF

        def unpack(v: int):
            sgn = (v >> 15) & 1
            e = (v >> 10) & 0x1F
            f = v & 0x3FF
            is_zero = (e == 0 and f == 0)
            is_inf = (e == 31 and f == 0)
            is_nan = (e == 31 and f != 0)
            is_snan = is_nan and ((f & 0x200) == 0)
            sig = ((1 if e != 0 else 0) << 10) | f
            eb = 1 if e == 0 else e
            return sgn, e, f, is_zero, is_inf, is_nan, is_snan, sig, eb

        a_s, a_e, a_f, a_z, a_inf, a_nan, a_snan, a_sig, a_eb = unpack(a)
        b_s, b_e, b_f, b_z, b_inf, b_nan, b_snan, b_sig, b_eb = unpack(b)
        res = self.fpu_res
        fl = 0

        if cmd in (0x0, 0x1):  # FADD / FSUB
            b_se = b_s ^ (1 if cmd == 0x1 else 0)
            if a_nan or b_nan:
                res = QNAN
                if a_snan or b_snan:
                    fl |= FLAG_NV
            elif a_inf and b_inf:
                if a_s ^ b_se:
                    res = QNAN
                    fl |= FLAG_NV
                else:
                    res = (a_s << 15) | 0x7C00
            elif a_inf:
                res = (a_s << 15) | 0x7C00
            elif b_inf:
                res = (b_se << 15) | 0x7C00
            elif a_z and b_z:
                res = ((a_s & b_se) << 15)
            elif a_z:
                res = (b_se << 15) | (b & 0x7FFF)
            elif b_z:
                res = a
            else:
                a_ge_b = (a_eb > b_eb) or (a_eb == b_eb and a_sig >= b_sig)
                big_s, big_e, big_sig = (a_s, a_eb, a_sig) if a_ge_b else (b_se, b_eb, b_sig)
                sml_e, sml_sig = (b_eb, b_sig) if a_ge_b else (a_eb, a_sig)
                diff = big_e - sml_e
                big_ext = big_sig << 3
                sml_ext = sml_sig << 3
                if diff >= 15:
                    sml_al = 1 if sml_sig else 0
                else:
                    lost = 1 if (diff > 0 and (sml_ext & ((1 << diff) - 1))) else 0
                    sml_al = (sml_ext >> diff) | lost
                eff_sub = a_s ^ b_se
                if eff_sub:
                    r_sig = big_ext - sml_al
                    if r_sig == 0:
                        res = 0x0000
                    else:
                        res, fl = self._fp16_norm_round(big_s, big_e, r_sig)
                else:
                    res, fl = self._fp16_norm_round(big_s, big_e, big_ext + sml_al)
        elif cmd == 0x2:  # FMUL
            if a_nan or b_nan:
                res = QNAN
                if a_snan or b_snan:
                    fl |= FLAG_NV
            elif (a_inf and b_z) or (b_inf and a_z):
                res = QNAN
                fl |= FLAG_NV
            elif a_inf or b_inf:
                res = ((a_s ^ b_s) << 15) | 0x7C00
            elif a_z or b_z:
                res = (a_s ^ b_s) << 15
            else:
                while (a_sig & 0x400) == 0:
                    a_sig <<= 1
                    a_eb -= 1
                while (b_sig & 0x400) == 0:
                    b_sig <<= 1
                    b_eb -= 1
                prod = a_sig * b_sig
                sticky = 1 if (prod & 0xFF) else 0
                r_sig = ((prod >> 8) << 1) | sticky
                res, fl = self._fp16_norm_round(a_s ^ b_s, a_eb + b_eb - 15, r_sig)
        elif cmd == 0x3:  # FDIV
            if a_nan or b_nan:
                res = QNAN
                if a_snan or b_snan:
                    fl |= FLAG_NV
            elif (a_z and b_z) or (a_inf and b_inf):
                res = QNAN
                fl |= FLAG_NV
            elif b_z:
                res = ((a_s ^ b_s) << 15) | 0x7C00
                if not a_inf:
                    fl |= FLAG_DZ
            elif a_inf:
                res = ((a_s ^ b_s) << 15) | 0x7C00
            elif a_z or b_inf:
                res = (a_s ^ b_s) << 15
            else:
                while (a_sig & 0x400) == 0:
                    a_sig <<= 1
                    a_eb -= 1
                while (b_sig & 0x400) == 0:
                    b_sig <<= 1
                    b_eb -= 1
                if a_sig < b_sig:
                    rem = a_sig << 1
                    r_exp = a_eb - b_eb + 14
                else:
                    rem = a_sig
                    r_exp = a_eb - b_eb + 15
                quot = 0
                for _ in range(13):
                    if rem >= b_sig:
                        rem -= b_sig
                        quot = (quot << 1) | 1
                    else:
                        quot <<= 1
                    rem <<= 1
                sticky = 1 if rem != 0 else 0
                res, fl = self._fp16_norm_round(a_s ^ b_s, r_exp, (quot << 1) | sticky)
        elif cmd == 0x4:  # FSQRT
            if a_nan:
                res = QNAN
                if a_snan:
                    fl |= FLAG_NV
            elif a_z:
                res = a_s << 15
            elif a_s:
                res = QNAN
                fl |= FLAG_NV
            elif a_inf:
                res = 0x7C00
            else:
                while (a_sig & 0x400) == 0:
                    a_sig <<= 1
                    a_eb -= 1
                unb = a_eb - 15
                r_exp = (unb >> 1) + 15
                rad = (a_sig << 15) if (unb & 1) else (a_sig << 14)
                root = math.isqrt(rad)
                sticky = 1 if (root * root != rad) else 0
                res, fl = self._fp16_norm_round(0, r_exp, (root << 1) | sticky)
        elif cmd in (0x5, 0x6):  # ITOF / UTOF
            if a == 0:
                res = 0x0000
            else:
                sgn = 1 if (cmd == 0x5 and (a & 0x8000)) else 0
                mag = (-a) & 0xFFFF if sgn else a
                r_exp = 30
                while (mag & 0x8000) == 0:
                    mag <<= 1
                    r_exp -= 1
                sticky = 1 if (mag & 0x7) else 0
                r_sig = ((mag >> 3) << 1) | sticky
                res, fl = self._fp16_norm_round(sgn, r_exp, r_sig)
        elif cmd in (0x7, 0x8):  # FTOI / FTOU
            signed_out = (cmd == 0x7)
            if a_nan:
                res = 0
                fl |= FLAG_NV
            elif a_inf:
                if signed_out:
                    res = 0x8000 if a_s else 0x7FFF
                else:
                    res = 0x0000 if a_s else 0xFFFF
                fl |= FLAG_NV
            elif a_e < 15:
                res = 0
                if not a_z:
                    fl |= FLAG_NX
            else:
                unb = a_e - 15
                sig16 = (1 << 10) | a_f
                if unb >= 10:
                    mag = sig16 << (unb - 10)
                    lost = False
                else:
                    sh = 10 - unb
                    mag = sig16 >> sh
                    lost = (sig16 & ((1 << sh) - 1)) != 0
                if signed_out:
                    if a_s:
                        if mag > 0x8000:
                            res = 0x8000
                            fl |= FLAG_NV
                        else:
                            res = (-mag) & 0xFFFF
                            if lost:
                                fl |= FLAG_NX
                    else:
                        if mag > 0x7FFF:
                            res = 0x7FFF
                            fl |= FLAG_NV
                        else:
                            res = mag & 0xFFFF
                            if lost:
                                fl |= FLAG_NX
                else:
                    if a_s:
                        res = 0
                        fl |= FLAG_NV
                    else:
                        res = mag & 0xFFFF
                        if lost:
                            fl |= FLAG_NX
        elif cmd == 0x9:  # FCMP
            any_nan = a_nan or b_nan
            both_z = a_z and b_z
            if any_nan:
                res = 0x0008
                if a_snan or b_snan:
                    fl |= FLAG_NV
            elif both_z or a == b:
                res = 0x0002
            else:
                a_lt = (
                    (a_s and not b_s)
                    or (not a_s and not b_s and (a & 0x7FFF) < (b & 0x7FFF))
                    or (a_s and b_s and (a & 0x7FFF) > (b & 0x7FFF))
                )
                res = 0x0001 if a_lt else 0x0004
        elif cmd == 0xA:  # FABS
            res = a & 0x7FFF
        elif cmd == 0xB:  # FNEG
            res = a ^ 0x8000
        elif cmd in (0xC, 0xD):  # FMIN / FMAX
            if a_snan or b_snan:
                fl |= FLAG_NV
            if a_nan and b_nan:
                res = QNAN
            elif a_nan:
                res = b
            elif b_nan:
                res = a
            elif a_z and b_z:
                if cmd == 0xC:
                    res = 0x8000 if (a_s or b_s) else 0x0000
                else:
                    res = 0x8000 if (a_s and b_s) else 0x0000
            else:
                a_lt = (
                    (a_s and not b_s)
                    or (not a_s and not b_s and (a & 0x7FFF) < (b & 0x7FFF))
                    or (a_s and b_s and (a & 0x7FFF) > (b & 0x7FFF))
                )
                if cmd == 0xC:
                    res = a if a_lt else b
                else:
                    res = b if a_lt else a
        elif cmd == 0xE:  # FMAC: RES = RES + A * B
            prev_res = self.fpu_res
            saved_a, saved_b = self.fpu_a, self.fpu_b
            self._exec_fpu_cmd(0x2)  # FMUL
            prod = self.fpu_res
            self.fpu_a, self.fpu_b = prod, prev_res
            self._exec_fpu_cmd(0x0)  # FADD
            self.fpu_a, self.fpu_b = saved_a, saved_b
            return
        elif cmd == 0xF:  # FSAT: symmetric clamp A to [-|B|, +|B|] (or [-1.0, +1.0] if B==0)
            if a_snan or b_snan:
                fl |= FLAG_NV
            if a_nan or b_nan:
                res = QNAN
            else:
                lim = 0x3C00 if b_z else (b & 0x7FFF)
                if (a & 0x7FFF) > lim:
                    res = (a_s << 15) | lim
                else:
                    res = a
        if q15_mode and cmd == 0x5:
            # ITOF Q1.15: int16 / 32768.0
            import struct as _st
            s_val = a - 0x10000 if a >= 0x8000 else a
            res = _st.unpack("<H", _st.pack("<e", s_val / 32768.0))[0]
        elif q15_mode and cmd == 0x7:
            # FTOI Q1.15: f16 * 32768.0 saturating
            import struct as _st
            fa = _st.unpack("<e", _st.pack("<H", a))[0] * 32768.0
            if math.isnan(fa):
                res, fl = 0, FLAG_NV
            elif fa >= 32767.0:
                res, fl = 0x7FFF, (FLAG_NV if fa > 32767.0 else 0)
            elif fa <= -32768.0:
                res, fl = 0x8000, (FLAG_NV if fa < -32768.0 else 0)
            else:
                iv = int(math.trunc(fa))
                res = iv & 0xFFFF
                fl = FLAG_NX if float(iv) != fa else 0
        self.fpu_res = res & 0xFFFF
        self.fpu_flags = (self.fpu_flags | fl) & 0x1F

    @staticmethod
    def _fp4_quant_mag4_rne(m4: int) -> int:
        if m4 <= 1:
            return 0
        if m4 <= 2:
            return 1
        if m4 <= 5:
            return 2
        if m4 <= 6:
            return 3
        if m4 <= 10:
            return 4
        if m4 <= 13:
            return 5
        if m4 <= 20:
            return 6
        return 7

    @staticmethod
    def _fp4_f16_to_nib(f16: int) -> int:
        sgn = (f16 >> 15) & 1
        abs15 = f16 & 0x7FFF
        if abs15 > 0x7C00:
            return 0  # NaN -> +0.0
        if abs15 <= 0x3400:
            mag = 0
        elif abs15 < 0x3A00:
            mag = 1
        elif abs15 <= 0x3D00:
            mag = 2
        elif abs15 < 0x3F00:
            mag = 3
        elif abs15 <= 0x4100:
            mag = 4
        elif abs15 < 0x4300:
            mag = 5
        elif abs15 <= 0x4500:
            mag = 6
        else:
            mag = 7
        return (sgn << 3) | mag

    @staticmethod
    def _fp4_dot4_to_f16(dot4: int) -> int:
        if dot4 == 0:
            return 0x0000
        sgn = 1 if dot4 < 0 else 0
        mag = -dot4 if sgn else dot4  # 1..576 (units of 0.25)
        k = mag.bit_length() - 1      # 0..9
        exp_val = 13 + k
        frac10 = ((mag & ((1 << k) - 1)) << (10 - k)) if k > 0 else 0
        return (sgn << 15) | (exp_val << 10) | frac10

    def _fp4_f16_add_rne(self, a: int, b: int) -> int:
        a &= 0xFFFF
        b &= 0xFFFF
        a_s, a_e, a_f = (a >> 15) & 1, (a >> 10) & 0x1F, a & 0x3FF
        b_s, b_e, b_f = (b >> 15) & 1, (b >> 10) & 0x1F, b & 0x3FF
        a_z, b_z = (a_e == 0 and a_f == 0), (b_e == 0 and b_f == 0)
        a_inf, b_inf = (a_e == 31 and a_f == 0), (b_e == 31 and b_f == 0)
        a_nan, b_nan = (a_e == 31 and a_f != 0), (b_e == 31 and b_f != 0)
        if a_nan or b_nan:
            return 0x7E00
        if a_inf and b_inf:
            return 0x7E00 if (a_s ^ b_s) else ((a_s << 15) | 0x7C00)
        if a_inf:
            return (a_s << 15) | 0x7C00
        if b_inf:
            return (b_s << 15) | 0x7C00
        if a_z and b_z:
            return (a_s & b_s) << 15
        if a_z:
            return b
        if b_z:
            return a
        a_sig = ((1 if a_e != 0 else 0) << 10) | a_f
        b_sig = ((1 if b_e != 0 else 0) << 10) | b_f
        a_eb = 1 if a_e == 0 else a_e
        b_eb = 1 if b_e == 0 else b_e
        a_ge_b = (a_eb > b_eb) or (a_eb == b_eb and a_sig >= b_sig)
        big_s, big_e, big_sig = (a_s, a_eb, a_sig) if a_ge_b else (b_s, b_eb, b_sig)
        sml_e, sml_sig = (b_eb, b_sig) if a_ge_b else (a_eb, a_sig)
        diff = big_e - sml_e
        big_ext = big_sig << 3
        sml_ext = sml_sig << 3
        if diff >= 15:
            sml_al = 1 if sml_sig else 0
        else:
            lost = 1 if (diff > 0 and (sml_ext & ((1 << diff) - 1)) != 0) else 0
            sml_al = (sml_ext >> diff) | lost
        if a_s ^ b_s:
            r_sig = big_ext - sml_al
            if r_sig == 0:
                return 0x0000
        else:
            r_sig = big_ext + sml_al
        res, _ = self._fp16_norm_round(big_s, big_e, r_sig)
        return res

    @staticmethod
    def _fp8_to_f16_bits(byte: int, fmt: int) -> int:
        b = byte & 0xFF
        s = (b >> 7) & 1
        if fmt == 1:  # OCP E5M2
            e = (b >> 2) & 0x1F
            m = b & 0x3
            if e == 31 and m != 0:
                return (s << 15) | 0x7E00
            return (s << 15) | (e << 10) | (m << 8)
        # OCP E4M3FN
        e = (b >> 3) & 0xF
        m = b & 0x7
        if e == 0xF and m == 0x7:
            return (s << 15) | 0x7E00
        if e == 0 and m == 0:
            return s << 15
        if e == 0:
            mag = m
            shift = 0
            while (mag & 0x8) == 0:
                mag <<= 1
                shift += 1
            return (s << 15) | ((9 - shift) << 10) | ((mag & 0x7) << 7)
        return (s << 15) | ((e + 8) << 10) | (m << 7)

    @staticmethod
    def _f16_bits_to_double(bits: int) -> float:
        u = bits & 0xFFFF
        s = (u >> 15) & 1
        e = (u >> 10) & 0x1F
        m = u & 0x3FF
        sign = -1.0 if s else 1.0
        if e == 0:
            return sign * (2.0 ** -14) * (m / 1024.0)
        if e == 31:
            return sign * float("inf") if m == 0 else float("nan")
        return sign * (2.0 ** (e - 15)) * (1.0 + m / 1024.0)

    @staticmethod
    def _double_to_f16_bits(x: float) -> int:
        import math
        if math.isnan(x):
            return 0x7E00
        s = 1 if math.copysign(1.0, x) < 0 else 0
        ax = abs(x)
        if math.isinf(ax):
            return (s << 15) | 0x7C00
        if ax == 0.0:
            return s << 15
        if ax < (2.0 ** -14):
            scaled = ax * (2.0 ** 24)
            mant = int(math.floor(scaled))
            frac = scaled - mant
            if frac > 0.5 or (frac == 0.5 and (mant & 1) == 1):
                mant += 1
            if mant >= 1024:
                return (s << 15) | (1 << 10)
            return (s << 15) | mant
        exp = 0
        norm = ax
        while norm >= 2.0:
            norm *= 0.5
            exp += 1
        while norm < 1.0:
            norm *= 2.0
            exp -= 1
        biased = exp + 15
        if biased >= 31:
            return (s << 15) | 0x7C00
        scaled = (norm - 1.0) * 1024.0
        mant = int(math.floor(scaled))
        frac = scaled - mant
        if frac > 0.5 or (frac == 0.5 and (mant & 1) == 1):
            mant += 1
            if mant == 1024:
                mant = 0
                biased += 1
                if biased >= 31:
                    return (s << 15) | 0x7C00
        return (s << 15) | (biased << 10) | mant

    @classmethod
    def _f16_to_fp8_bits(cls, f16: int, fmt: int) -> int:
        import math
        u = f16 & 0xFFFF
        s = (u >> 15) & 1
        e = (u >> 10) & 0x1F
        m = u & 0x3FF
        if fmt == 1:  # E5M2
            if e == 31:
                return (s << 7) | (0x7E if m != 0 else 0x7C)
            top = (e << 2) | (m >> 8)
            rem = m & 0xFF
            rounded = top + (1 if (rem > 0x80 or (rem == 0x80 and (top & 1) == 1)) else 0)
            return (s << 7) | 0x7C if rounded >= (31 << 2) else (s << 7) | rounded
        # E4M3FN
        if e == 31:
            return (s << 7) | (0x7F if m != 0 else 0x7E)
        val = abs(cls._f16_bits_to_double(u))
        if val == 0.0:
            return s << 7
        if val >= 448.0:
            return (s << 7) | 0x7E
        if val < (2.0 ** -6):
            scaled = val * (2.0 ** 9)
            mant = int(math.floor(scaled))
            frac = scaled - mant
            if frac > 0.5 or (frac == 0.5 and (mant & 1) == 1):
                mant += 1
            return (s << 7) | (1 << 3) if mant >= 8 else (s << 7) | mant
        exp = 0
        norm = val
        while norm >= 2.0:
            norm *= 0.5
            exp += 1
        while norm < 1.0:
            norm *= 2.0
            exp -= 1
        biased = exp + 7
        scaled = (norm - 1.0) * 8.0
        mant = int(math.floor(scaled))
        frac = scaled - mant
        if frac > 0.5 or (frac == 0.5 and (mant & 1) == 1):
            mant += 1
            if mant == 8:
                mant = 0
                biased += 1
        if biased > 15 or (biased == 15 and mant >= 7):
            return (s << 7) | 0x7E
        return (s << 7) | (biased << 3) | mant

    def _exec_fp8_cmd(self, cmd_word: int):
        """Exact mirror of hardware Fp8x2Accelerator (0x0050-0x0054, OCP E4M3FN/E5M2)."""
        cmd = cmd_word & 0x0F
        lane = (cmd_word >> 4) & 0x01
        fmt = (cmd_word >> 6) & 0x01
        a = self.fp8_a & 0xFFFF
        b = self.fp8_b & 0xFFFF
        a0, a1 = a & 0xFF, (a >> 8) & 0xFF
        b0, b1 = b & 0xFF, (b >> 8) & 0xFF
        qnan = 0x7E if fmt == 1 else 0x7F

        def is_nan(x: int) -> bool:
            return (((x >> 2) & 0x1F) == 31 and (x & 3) != 0) if fmt == 1 else (((x >> 3) & 0xF) == 15 and (x & 7) == 7)

        def binop(x: int, y: int, fn) -> int:
            if is_nan(x) or is_nan(y):
                return qnan
            r = fn(self._f16_bits_to_double(self._fp8_to_f16_bits(x, fmt)),
                   self._f16_bits_to_double(self._fp8_to_f16_bits(y, fmt)))
            return self._f16_to_fp8_bits(self._double_to_f16_bits(r), fmt)

        def minmax(x: int, y: int, want_max: bool) -> int:
            if is_nan(x) and is_nan(y):
                return qnan
            if is_nan(x):
                return y
            if is_nan(y):
                return x
            fx = self._f16_bits_to_double(self._fp8_to_f16_bits(x, fmt))
            fy = self._f16_bits_to_double(self._fp8_to_f16_bits(y, fmt))
            if fx == 0.0 and fy == 0.0:
                if want_max:
                    return x if (x & 0x80) == 0 else y
                return x if (x & 0x80) != 0 else y
            return x if (fx >= fy if want_max else fx <= fy) else y

        if cmd == 0x0:
            self.fp8_res = (binop(a1, b1, lambda x, y: x + y) << 8) | binop(a0, b0, lambda x, y: x + y)
        elif cmd == 0x1:
            self.fp8_res = (binop(a1, b1, lambda x, y: x - y) << 8) | binop(a0, b0, lambda x, y: x - y)
        elif cmd == 0x2:
            self.fp8_res = (binop(a1, b1, lambda x, y: x * y) << 8) | binop(a0, b0, lambda x, y: x * y)
        elif cmd == 0x3:
            self.fp8_res = (minmax(a1, b1, False) << 8) | minmax(a0, b0, False)
        elif cmd == 0x4:
            self.fp8_res = (minmax(a1, b1, True) << 8) | minmax(a0, b0, True)
        elif cmd == 0x5:
            self.fp8_res = ((a1 & 0x7F) << 8) | (a0 & 0x7F)
        elif cmd == 0x6:
            self.fp8_res = (((a1 ^ 0x80) & 0xFF) << 8) | ((a0 ^ 0x80) & 0xFF)
        elif cmd in (0x7, 0x8):
            d0 = self._f16_bits_to_double(self._fp8_to_f16_bits(a0, fmt)) * self._f16_bits_to_double(self._fp8_to_f16_bits(b0, fmt))
            d1 = self._f16_bits_to_double(self._fp8_to_f16_bits(a1, fmt)) * self._f16_bits_to_double(self._fp8_to_f16_bits(b1, fmt))
            base = self._f16_bits_to_double(self.fp8_acc) if cmd == 0x8 else 0.0
            res = self._double_to_f16_bits(base + d0 + d1)
            self.fp8_res = res
            if cmd == 0x8:
                self.fp8_acc = res
        elif cmd == 0x9:
            self.fp8_res = self._f16_to_fp8_bits(a, fmt)
        elif cmd == 0xA:
            self.fp8_res = self._fp8_to_f16_bits(a1 if (b & 1) else a0, fmt)
        elif cmd == 0xB:
            q = self._f16_to_fp8_bits(a, fmt)
            self.fp8_res = ((q << 8) | (self.fp8_res & 0x00FF)) if lane else q
        elif cmd == 0xC:
            self.fp8_res = a1 if (b & 1) else a0

    @staticmethod
    def _bf16_bits_to_double(bits: int) -> float:
        u = bits & 0xFFFF
        s = (u >> 15) & 1
        e = (u >> 7) & 0xFF
        m = u & 0x7F
        sign = -1.0 if s else 1.0
        if e == 0:
            return sign * (2.0 ** -126) * (m / 128.0)
        if e == 255:
            return sign * float("inf") if m == 0 else float("nan")
        return sign * (2.0 ** (e - 127)) * (1.0 + m / 128.0)

    @staticmethod
    def _double_to_bf16_bits(x: float):
        import math
        if math.isnan(x):
            return 0x7FC0, 0
        s = 1 if math.copysign(1.0, x) < 0 else 0
        ax = abs(x)
        if math.isinf(ax):
            return (s << 15) | 0x7F80, 0
        if ax == 0.0:
            return s << 15, 0
        flags = 0
        if ax < (2.0 ** -126):
            scaled = ax * (2.0 ** 133)
            mant = int(math.floor(scaled))
            frac = scaled - mant
            if frac != 0.0:
                flags |= 0x3  # NX | UF
            if frac > 0.5 or (frac == 0.5 and (mant & 1) == 1):
                mant += 1
            if mant >= 128:
                return (s << 15) | (1 << 7), flags
            return (s << 15) | mant, flags
        exp = 0
        norm = ax
        while norm >= 2.0:
            norm *= 0.5
            exp += 1
        while norm < 1.0:
            norm *= 2.0
            exp -= 1
        biased = exp + 127
        if biased >= 255:
            return (s << 15) | 0x7F80, 0x5  # OF | NX
        scaled = (norm - 1.0) * 128.0
        mant = int(math.floor(scaled))
        frac = scaled - mant
        if frac != 0.0:
            flags |= 0x1  # NX
        if frac > 0.5 or (frac == 0.5 and (mant & 1) == 1):
            mant += 1
            if mant == 128:
                mant = 0
                biased += 1
                if biased >= 255:
                    return (s << 15) | 0x7F80, 0x5  # OF | NX
        return (s << 15) | (biased << 7) | mant, flags

    def _exec_bf16_cmd(self, cmd_word: int):
        """Exact mirror of hardware Bf16Accelerator (0x0058-0x005C, RNE)."""
        import math
        cmd = cmd_word & 0x0F
        q15_mode = bool(cmd_word & 0x4000)
        if cmd_word & 0x8000:
            self.bf16_flags = 0
        ua, ub = self.bf16_a & 0xFFFF, self.bf16_b & 0xFFFF
        fa, fb = self._bf16_bits_to_double(ua), self._bf16_bits_to_double(ub)
        is_nan = lambda u: (((u >> 7) & 0xFF) == 255 and (u & 0x7F) != 0)
        is_inf = lambda u: (((u >> 7) & 0xFF) == 255 and (u & 0x7F) == 0)
        is_zero = lambda u: (u & 0x7FFF) == 0
        nf = 0
        if cmd == 0x0:
            if is_nan(ua) or is_nan(ub):
                res = 0x7FC0
            elif is_inf(ua) and is_inf(ub) and ((ua ^ ub) & 0x8000) != 0:
                res, nf = 0x7FC0, 0x10
            else:
                res, nf = self._double_to_bf16_bits(fa + fb)
        elif cmd == 0x1:
            if is_nan(ua) or is_nan(ub):
                res = 0x7FC0
            elif is_inf(ua) and is_inf(ub) and ((ua ^ ub) & 0x8000) == 0:
                res, nf = 0x7FC0, 0x10
            else:
                res, nf = self._double_to_bf16_bits(fa - fb)
        elif cmd == 0x2:
            if is_nan(ua) or is_nan(ub):
                res = 0x7FC0
            elif (is_inf(ua) and is_zero(ub)) or (is_zero(ua) and is_inf(ub)):
                res, nf = 0x7FC0, 0x10
            else:
                res, nf = self._double_to_bf16_bits(fa * fb)
        elif cmd == 0x3:
            if is_nan(ua) or is_nan(ub):
                res = 0x7FC0
            elif (is_zero(ua) and is_zero(ub)) or (is_inf(ua) and is_inf(ub)):
                res, nf = 0x7FC0, 0x10
            elif is_zero(ub):
                res, nf = ((ua ^ ub) & 0x8000) | 0x7F80, 0x8
            else:
                res, nf = self._double_to_bf16_bits(fa / fb)
        elif cmd == 0x4:
            if is_nan(ua):
                res = 0x7FC0
            elif fa < 0.0:
                res, nf = 0x7FC0, 0x10
            else:
                res, nf = self._double_to_bf16_bits(math.sqrt(fa))
        elif cmd == 0x5:
            signed = ua - 0x10000 if ua >= 0x8000 else ua
            res, nf = self._double_to_bf16_bits(signed / 32768.0 if q15_mode else float(signed))
        elif cmd == 0x6:
            res, nf = self._double_to_bf16_bits(float(ua))
        elif cmd == 0x7:
            val = fa * 32768.0 if q15_mode else fa
            if is_nan(ua):
                res, nf = (0, 0x10) if q15_mode else (0x7FFF, 0x10)
            elif val >= 32767.0:
                res, nf = 0x7FFF, (0x10 if val > 32767.0 else 0)
            elif val <= -32768.0:
                res, nf = 0x8000, (0x10 if val < -32768.0 else 0)
            else:
                iv = int(math.trunc(val))
                res, nf = iv & 0xFFFF, (0x1 if float(iv) != val else 0)
        elif cmd == 0x8:
            if is_nan(ua) or fa < 0.0:
                res, nf = 0, 0x10
            elif fa >= 65535.0:
                res, nf = 0xFFFF, (0x10 if fa > 65535.0 else 0)
            else:
                uv = int(math.trunc(fa))
                res, nf = uv & 0xFFFF, (0x1 if float(uv) != fa else 0)
        elif cmd == 0x9:
            res = 0x8 if (is_nan(ua) or is_nan(ub)) else (0x1 if fa < fb else (0x2 if fa == fb else 0x4))
        elif cmd == 0xA:
            res = ua & 0x7FFF
        elif cmd == 0xB:
            res = ua ^ 0x8000
        elif cmd == 0xC:
            if is_nan(ua) and is_nan(ub):
                res = 0x7FC0
            elif is_nan(ua):
                res = ub
            elif is_nan(ub):
                res = ua
            elif fa == 0.0 and fb == 0.0:
                res = ua if (ua & 0x8000) != 0 else ub
            else:
                res = ua if fa <= fb else ub
        elif cmd == 0xD:
            if is_nan(ua) and is_nan(ub):
                res = 0x7FC0
            elif is_nan(ua):
                res = ub
            elif is_nan(ub):
                res = ua
            elif fa == 0.0 and fb == 0.0:
                res = ua if (ua & 0x8000) == 0 else ub
            else:
                res = ua if fa >= fb else ub
        elif cmd == 0xE:
            res, nf = self._double_to_bf16_bits(self._f16_bits_to_double(ua))
        elif cmd == 0xF:
            res = self._double_to_f16_bits(fa)
        else:
            res = 0
        self.bf16_res = res & 0xFFFF
        self.bf16_flags = (self.bf16_flags | nf) & 0x1F

    def _exec_fp4_cmd(self, cmd_word: int):
        """Exact mirror of hardware Fp4x4Accelerator (0x0038-0x003C, OCP MXFP4 E2M1)."""
        MAG2 = (0, 1, 2, 3, 4, 6, 8, 12)
        F16_POS = (0x0000, 0x3800, 0x3C00, 0x3E00, 0x4000, 0x4200, 0x4400, 0x4600)
        cmd = cmd_word & 0x0F
        pack_lane = (cmd_word >> 4) & 0x03
        a = self.fp4_a & 0xFFFF
        b = self.fp4_b & 0xFFFF

        if cmd in (0x0, 0x1, 0x2, 0x3, 0x4, 0x5, 0x6):
            out = 0
            for lane in range(4):
                an = (a >> (lane * 4)) & 0xF
                bn = (b >> (lane * 4)) & 0xF
                sa, ma = (an >> 3) & 1, an & 7
                sb, mb = (bn >> 3) & 1, bn & 7
                if cmd in (0x0, 0x1):
                    eff_sb = sb ^ (1 if cmd == 0x1 else 0)
                    vma, vmb = MAG2[ma], MAG2[mb]
                    if sa == eff_sb:
                        rs, rm2 = sa, vma + vmb
                    elif vma > vmb:
                        rs, rm2 = sa, vma - vmb
                    elif vmb > vma:
                        rs, rm2 = eff_sb, vmb - vma
                    else:
                        rs, rm2 = 0, 0
                    rn = (rs << 3) | self._fp4_quant_mag4_rne(rm2 * 2)
                elif cmd == 0x2:
                    rs = sa ^ sb
                    rn = (rs << 3) | self._fp4_quant_mag4_rne(MAG2[ma] * MAG2[mb])
                elif cmd in (0x3, 0x4):
                    a_lt = (
                        (sa and not sb)
                        or (not sa and not sb and ma < mb)
                        or (sa and sb and ma > mb)
                    )
                    rn = (bn if a_lt else an) if cmd == 0x4 else (an if a_lt else bn)
                elif cmd == 0x5:
                    rn = ma
                else:  # 0x6 NEG
                    rn = an ^ 0x8
                out |= (rn & 0xF) << (lane * 4)
            self.fp4_res = out & 0xFFFF
        elif cmd in (0x7, 0x8):
            dot4 = 0
            for lane in range(4):
                an = (a >> (lane * 4)) & 0xF
                bn = (b >> (lane * 4)) & 0xF
                prod = MAG2[an & 7] * MAG2[bn & 7]
                if ((an ^ bn) >> 3) & 1:
                    dot4 -= prod
                else:
                    dot4 += prod
            dot_f16 = self._fp4_dot4_to_f16(dot4)
            if cmd == 0x7:
                self.fp4_res = dot_f16
            else:
                acc_new = self._fp4_f16_add_rne(self.fp4_acc, dot_f16)
                self.fp4_acc = acc_new
                self.fp4_res = acc_new
        elif cmd == 0x9:
            self.fp4_res = self._fp4_f16_to_nib(a)
        elif cmd == 0xA:
            nib = (a >> ((b & 3) * 4)) & 0xF
            self.fp4_res = ((nib & 8) << 12) | F16_POS[nib & 7]
        elif cmd == 0xB:
            nib = self._fp4_f16_to_nib(a)
            sh = pack_lane * 4
            self.fp4_res = ((self.fp4_res & ~(0xF << sh)) | (nib << sh)) & 0xFFFF
        elif cmd == 0xC:
            self.fp4_res = (a >> ((b & 3) * 4)) & 0xF

    def _vec_f16_mul_rne(self, a: int, b: int) -> int:
        a &= 0xFFFF
        b &= 0xFFFF
        a_s, a_e, a_f = (a >> 15) & 1, (a >> 10) & 0x1F, a & 0x3FF
        b_s, b_e, b_f = (b >> 15) & 1, (b >> 10) & 0x1F, b & 0x3FF
        sgn = a_s ^ b_s
        a_z, b_z = (a_e == 0 and a_f == 0), (b_e == 0 and b_f == 0)
        a_inf, b_inf = (a_e == 31 and a_f == 0), (b_e == 31 and b_f == 0)
        a_nan, b_nan = (a_e == 31 and a_f != 0), (b_e == 31 and b_f != 0)
        if a_nan or b_nan or (a_z and b_inf) or (b_z and a_inf):
            return 0x7E00
        if a_inf or b_inf:
            return (sgn << 15) | 0x7C00
        if a_z or b_z:
            return sgn << 15
        sig_a = ((1 if a_e != 0 else 0) << 10) | a_f
        sig_b = ((1 if b_e != 0 else 0) << 10) | b_f
        eff_ea = 1 if a_e == 0 else a_e
        eff_eb = 1 if b_e == 0 else b_e
        prod = sig_a * sig_b
        msb = prod.bit_length() - 1
        exp_b = eff_ea + eff_eb + msb - 35  # true biased exponent
        norm22 = prod << (21 - msb)
        sig14 = ((norm22 >> 9) & 0x1FFF) << 1
        if (norm22 & 0x1FF) != 0:
            sig14 |= 1
        res, _ = self._fp16_norm_round(sgn, exp_b, sig14)
        return res

    def _vec_fp4_elem(self, cmd: int, a: int, b: int) -> int:
        MAG2 = (0, 1, 2, 3, 4, 6, 8, 12)
        out = 0
        for lane in range(4):
            an = (a >> (lane * 4)) & 0xF
            bn = (b >> (lane * 4)) & 0xF
            sa, ma = (an >> 3) & 1, an & 7
            sb, mb = (bn >> 3) & 1, bn & 7
            if cmd in (0x0, 0x1):
                eff_sb = sb ^ (1 if cmd == 0x1 else 0)
                vma, vmb = MAG2[ma], MAG2[mb]
                if sa == eff_sb:
                    rs, rm2 = sa, vma + vmb
                elif vma > vmb:
                    rs, rm2 = sa, vma - vmb
                elif vmb > vma:
                    rs, rm2 = eff_sb, vmb - vma
                else:
                    rs, rm2 = 0, 0
                rn = (rs << 3) | self._fp4_quant_mag4_rne(rm2 * 2)
            elif cmd in (0x2, 0x5):
                rs = sa ^ sb
                rn = (rs << 3) | self._fp4_quant_mag4_rne(MAG2[ma] * MAG2[mb])
            else:  # 0x3 MIN, 0x4 MAX, 0x7 RELU (b == 0)
                a_lt = (
                    (sa and not sb)
                    or (not sa and not sb and ma < mb)
                    or (sa and sb and ma > mb)
                )
                rn = (an if a_lt else bn) if cmd == 0x3 else (bn if a_lt else an)
            out |= (rn & 0xF) << (lane * 4)
        return out & 0xFFFF

    def _exec_vec_cmd(self, cmd_word: int):
        """Exact mirror of hardware VectorEngine DMA (0x0040-0x0047, CAP_VEC = b12)."""
        MAG2 = (0, 1, 2, 3, 4, 6, 8, 12)
        F16_POS = (0x0000, 0x3800, 0x3C00, 0x3E00, 0x4000, 0x4200, 0x4400, 0x4600)
        if cmd_word & 0x8000:
            self.vec_acc = 0
        length = self.vec_len & 0xFFFF
        if length == 0:
            return
        cmd = cmd_word & 0x0F
        ptr_a = self.vec_src_a & 0xFFFF
        ptr_b = self.vec_src_b & 0xFFFF
        ptr_d = self.vec_dst & 0xFFFF
        st_a = self.vec_stride & 0xFF
        st_b = (self.vec_stride >> 8) & 0xFF
        st_d = self.vec_dst_stride & 0xFF
        mw = self.mem_words

        for _ in range(length):
            if cmd == 0xE:  # VEC_F16_QUANT_FP4: 4 f16 -> 1 fp4x4
                packed = 0
                for lane in range(4):
                    h = self.mem[ptr_a % mw]
                    ptr_a = (ptr_a + st_a) & 0xFFFF
                    packed |= self._fp4_f16_to_nib(h) << (lane * 4)
                self.mem[ptr_d % mw] = packed & 0xFFFF
                ptr_d = (ptr_d + st_d) & 0xFFFF
                continue
            if cmd == 0xF:  # VEC_FP4_DEQUANT_F16: 1 fp4x4 -> 4 f16
                w = self.mem[ptr_a % mw]
                ptr_a = (ptr_a + st_a) & 0xFFFF
                for lane in range(4):
                    nib = (w >> (lane * 4)) & 0xF
                    self.mem[ptr_d % mw] = ((nib & 8) << 12) | F16_POS[nib & 7]
                    ptr_d = (ptr_d + st_d) & 0xFFFF
                continue

            va = self.mem[ptr_a % mw]
            ptr_a = (ptr_a + st_a) & 0xFFFF
            if cmd in (0x0, 0x1, 0x2, 0x3, 0x4, 0x6, 0x8, 0x9, 0xA, 0xC):
                vb = self.mem[ptr_b % mw]
                ptr_b = (ptr_b + st_b) & 0xFFFF
            elif cmd in (0x5, 0xB):
                vb = self.vec_src_b & 0xFFFF
            else:
                vb = 0x0000

            if cmd in (0x0, 0x1, 0x2, 0x3, 0x4, 0x5, 0x7):
                self.mem[ptr_d % mw] = self._vec_fp4_elem(cmd, va, vb)
                ptr_d = (ptr_d + st_d) & 0xFFFF
            elif cmd == 0x6:  # VEC_FP4_DOT
                dot4 = 0
                for lane in range(4):
                    an = (va >> (lane * 4)) & 0xF
                    bn = (vb >> (lane * 4)) & 0xF
                    prod = MAG2[an & 7] * MAG2[bn & 7]
                    dot4 += -prod if (((an ^ bn) >> 3) & 1) else prod
                self.vec_acc = self._fp4_f16_add_rne(self.vec_acc, self._fp4_dot4_to_f16(dot4))
            elif cmd == 0x8:  # VEC_F16_ADD
                self.mem[ptr_d % mw] = self._fp4_f16_add_rne(va, vb)
                ptr_d = (ptr_d + st_d) & 0xFFFF
            elif cmd == 0x9:  # VEC_F16_SUB
                self.mem[ptr_d % mw] = self._fp4_f16_add_rne(va, vb ^ 0x8000)
                ptr_d = (ptr_d + st_d) & 0xFFFF
            elif cmd in (0xA, 0xB):  # VEC_F16_MUL / SCALE
                self.mem[ptr_d % mw] = self._vec_f16_mul_rne(va, vb)
                ptr_d = (ptr_d + st_d) & 0xFFFF
            elif cmd == 0xC:  # VEC_F16_DOT
                self.vec_acc = self._fp4_f16_add_rne(self.vec_acc, self._vec_f16_mul_rne(va, vb))
            elif cmd == 0xD:  # VEC_F16_RELU
                self.mem[ptr_d % mw] = 0x0000 if (va & 0x8000) else va
                ptr_d = (ptr_d + st_d) & 0xFFFF

    def _exec_math_cmd(self, cmd: int):
        """Exact mirror of hardware 1-DSP MathAccelerator (0x0010-0x0016)."""
        cmd &= 0x0F
        a_u = ((self.math_a_hi & 0xFFFF) << 16) | (self.math_a_lo & 0xFFFF)
        b_u = ((self.math_b_hi & 0xFFFF) << 16) | (self.math_b_lo & 0xFFFF)
        a_s = a_u - (1 << 32) if (a_u & 0x80000000) else a_u
        b_s = b_u - (1 << 32) if (b_u & 0x80000000) else b_u
        shamt = self.math_b_lo & 0x1F
        self.math_div_by_zero = 0
        res = 0
        if cmd == 0x0:      # MUL
            res = (a_u * b_u) & 0xFFFFFFFF
        elif cmd == 0x1:    # MULH
            res = ((a_s * b_s) >> 32) & 0xFFFFFFFF
        elif cmd == 0x2:    # MULHU
            res = ((a_u * b_u) >> 32) & 0xFFFFFFFF
        elif cmd == 0x3:    # MULHSU
            res = ((a_s * b_u) >> 32) & 0xFFFFFFFF
        elif cmd == 0x4:    # DIVU
            if b_u == 0:
                self.math_div_by_zero = 1
                res = 0xFFFFFFFF
            else:
                res = (a_u // b_u) & 0xFFFFFFFF
        elif cmd == 0x5:    # REMU
            if b_u == 0:
                self.math_div_by_zero = 1
                res = a_u & 0xFFFFFFFF
            else:
                res = (a_u % b_u) & 0xFFFFFFFF
        elif cmd == 0x6:    # DIV (signed, trunc toward 0)
            if b_s == 0:
                self.math_div_by_zero = 1
                res = 0xFFFFFFFF
            elif a_u == 0x80000000 and b_s == -1:
                res = 0x80000000
            else:
                q = abs(a_s) // abs(b_s)
                if (a_s < 0) ^ (b_s < 0):
                    q = -q
                res = q & 0xFFFFFFFF
        elif cmd == 0x7:    # REM (signed, sign matches dividend A)
            if b_s == 0:
                self.math_div_by_zero = 1
                res = a_u & 0xFFFFFFFF
            elif a_u == 0x80000000 and b_s == -1:
                res = 0
            else:
                r = abs(a_s) % abs(b_s)
                if a_s < 0:
                    r = -r
                res = r & 0xFFFFFFFF
        elif cmd == 0x8:    # SLL
            res = (a_u << shamt) & 0xFFFFFFFF
        elif cmd == 0x9:    # SRL
            res = (a_u >> shamt) & 0xFFFFFFFF
        elif cmd == 0xA:    # SRA
            res = (a_s >> shamt) & 0xFFFFFFFF
        self.math_res_lo = res & 0xFFFF
        self.math_res_hi = (res >> 16) & 0xFFFF

    def read_mem(self, addr: int) -> int:
        addr &= ADDR_MASK
        if addr == ADDR_UART_RX:
            self._poll_stdin()
            if self.rx_queue:
                ch = self.rx_queue.popleft()
                return 0x8000 | (ch & BYTE_MASK)
            return 0x0000
        elif addr == ADDR_UART_TX:
            return 0x0000  # UART TX status: 0x0000 = idle / ready
        if addr == 0x000A and self.fifo_in_queue is not None:
            return self.fifo_in_queue.popleft() if self.fifo_in_queue else 0x0000
        if addr == 0x000D and getattr(self, 'enable_cpuid', True):
            return getattr(self, 'core_id', 0) & 0xFFFF
        if self.enable_math and 0x0010 <= addr <= 0x0016:
            if addr == 0x0010:
                return self.math_a_lo & WORD_MASK
            if addr == 0x0011:
                return self.math_a_hi & WORD_MASK
            if addr == 0x0012:
                return self.math_b_lo & WORD_MASK
            if addr == 0x0013:
                return self.math_b_hi & WORD_MASK
            if addr == 0x0014:
                return (self.math_div_by_zero & 1) << 1
            if addr == 0x0015:
                return self.math_res_lo & WORD_MASK
            if addr == 0x0016:
                return self.math_res_hi & WORD_MASK
        if addr == 0x0018 and self.sd_card is not None:
            return (1 if self.sd_card.cs_n else 0) | ((1 if self.sd_card.fast_clk else 0) << 1)
        if addr == 0x0019 and self.sd_card is not None:
            return self.sd_card.status()
        if addr == 0x001A and self.sd_card is not None:
            v = getattr(self.sd_card, "_last_rx", 0xFF)
            self.sd_card._last_rx = 0xFF
            return v
        if self.enable_fpu and 0x0030 <= addr <= 0x0034:
            if addr == 0x0030:
                return self.fpu_a & WORD_MASK
            if addr == 0x0031:
                return self.fpu_b & WORD_MASK
            if addr == 0x0032:
                return (self.fpu_flags & 0x1F) << 1
            if addr == 0x0033:
                return self.fpu_res & WORD_MASK
            if addr == 0x0034:
                return self.fpu_flags & 0x1F
        if self.enable_fp4 and 0x0038 <= addr <= 0x003C:
            if addr == 0x0038:
                return self.fp4_a & WORD_MASK
            if addr == 0x0039:
                return self.fp4_b & WORD_MASK
            if addr == 0x003A:
                return 0x0000
            if addr == 0x003B:
                return self.fp4_res & WORD_MASK
            if addr == 0x003C:
                return self.fp4_acc & WORD_MASK
        if self.enable_fp8 and 0x0050 <= addr <= 0x0054:
            if addr == 0x0050:
                return self.fp8_a & WORD_MASK
            if addr == 0x0051:
                return self.fp8_b & WORD_MASK
            if addr == 0x0052:
                return 0x0000
            if addr == 0x0053:
                return self.fp8_res & WORD_MASK
            if addr == 0x0054:
                return self.fp8_acc & WORD_MASK
        if self.enable_bf16 and 0x0058 <= addr <= 0x005C:
            if addr == 0x0058:
                return self.bf16_a & WORD_MASK
            if addr == 0x0059:
                return self.bf16_b & WORD_MASK
            if addr == 0x005A:
                return (self.bf16_flags & 0x1F) << 1
            if addr == 0x005B:
                return self.bf16_res & WORD_MASK
            if addr == 0x005C:
                return self.bf16_flags & 0x1F
        if self.enable_vec and 0x0040 <= addr <= 0x0047:
            if addr == 0x0040:
                return self.vec_dst & WORD_MASK
            if addr == 0x0041:
                return self.vec_src_a & WORD_MASK
            if addr == 0x0042:
                return self.vec_src_b & WORD_MASK
            if addr == 0x0043:
                return self.vec_len & WORD_MASK
            if addr == 0x0044:
                return 0x0000
            if addr == 0x0045:
                return self.vec_acc & WORD_MASK
            if addr == 0x0046:
                return self.vec_stride & WORD_MASK
            if addr == 0x0047:
                return self.vec_dst_stride & WORD_MASK
        if self.enable_eth and 0x0048 <= addr <= 0x004F and self.eth_mac is not None:
            return self.eth_mac.read_reg(addr) & WORD_MASK
        if addr == ADDR_CPU_VER:
            return CPU_VERSION_WORD
        if addr == ADDR_CPU_CAPS:
            caps = CAP_SHADOW_REGS | CAP_NOC | CAP_CROSS_TRAPS | CAP_EPC_ERET
            if getattr(self, "enable_cpuid", True):
                caps |= CAP_CPUID
            if getattr(self, "enable_uart", True):
                caps |= CAP_UART
            if getattr(self, "enable_math", False):
                caps |= CAP_MATH_ACCEL
            if getattr(self, "enable_fpu", False):
                caps |= CAP_FPU
            if getattr(self, "enable_fp4", False):
                caps |= CAP_FP4
            if getattr(self, "enable_fp8", False):
                caps |= CAP_FP8
            if getattr(self, "enable_bf16", False):
                caps |= CAP_BF16
            if getattr(self, "enable_vec", False):
                caps |= CAP_VEC
            if getattr(self, "enable_eth", False):
                caps |= CAP_ETH
            if self.sd_card is not None:
                caps |= CAP_SPI
            if self.sdram_cache is not None:
                caps |= CAP_SDRAM_CACHE
            return caps & WORD_MASK
        if addr == ADDR_CPU_CAPS2:
            caps2 = 0
            if getattr(self, "enable_sleep", False):
                caps2 |= CAP2_SLEEP
            if getattr(self, "enable_conveyor", False):
                caps2 |= CAP2_CONVEYOR
            if getattr(self, "enable_banking", False):
                caps2 |= CAP2_BANKING
            if getattr(self, "enable_audio", False):
                caps2 |= CAP2_AUDIO_I2S
            return caps2
        if getattr(self, "enable_audio", False) and ADDR_AUDIO_DATA <= addr <= ADDR_AUDIO_DIV:
            if addr == ADDR_AUDIO_CTRL:
                return self.audio_ctrl & WORD_MASK
            if addr == ADDR_AUDIO_STAT:
                return self.audio_stat & WORD_MASK
            if addr == ADDR_AUDIO_DIV:
                return self.audio_div & WORD_MASK
            return 0
        if getattr(self, "enable_banking", False):
            if ADDR_BANK_SEL0 <= addr <= ADDR_BANK_SEL3:
                return self.bank_sel[addr - ADDR_BANK_SEL0] & WORD_MASK
            if addr >= 0x0200 and not (
                getattr(self, "enable_conveyor", False)
                and addr >= (0x10000 - self.conveyor_words)
            ):
                win = (addr >> 14) & 3
                bank = self.bank_sel[win]
                if bank != win and self.bank_mem is not None:
                    return self.bank_mem[bank][addr & 0x3FFF] & WORD_MASK
        if getattr(self, "enable_conveyor", False) and self.conveyor_ring is not None:
            conv_base = 0x10000 - self.conveyor_words
            if addr == ADDR_CONV_STAT:
                slot = self.conveyor_ring.slot_for(self.conveyor_idx)
                val = ((slot & 0xFF) << CONV_SLOT_SHIFT)
                if self.conv_ready_q:
                    val |= CONV_STAT_READY
                if self.conv_step_pulse:
                    val |= CONV_STAT_STEP
                    self.conv_step_pulse = False
                return val & WORD_MASK
            if addr == ADDR_CONV_BASE:
                return conv_base & WORD_MASK
            if addr == ADDR_CONV_EPOCH:
                return self.conv_epoch & WORD_MASK
            if addr >= conv_base:
                slot = self.conveyor_ring.slot_for(self.conveyor_idx)
                return self.conveyor_ring.slots[slot][addr - conv_base] & WORD_MASK
        if addr == ADDR_PWR_CTRL:
            if not getattr(self, "enable_sleep", False):
                return 0x0000
            return (((self.last_wake_src & 0xF) << PWR_LAST_WAKE_SH) |
                    ((self.wake_mask & 0xF) << 1)) & WORD_MASK
        if addr == ADDR_EPC:
            return self.epc & WORD_MASK
        if addr == ADDR_NOC_SEL_CH:
            return self.noc_ni.get_sel() & WORD_MASK
        if addr == ADDR_NOC_RX_DATA:
            return self.noc_ni.fifo_r() & WORD_MASK
        if addr == ADDR_NOC_RX_STAT:
            return self.noc_ni.rx_stat() & WORD_MASK
        if addr == ADDR_NOC_RX_TRYR:
            return self.noc_ni.fifo_tryr() & WORD_MASK
        if addr == ADDR_NOC_MBOX_DATA:
            return self.noc_ni.pop_mbox() & WORD_MASK
        if addr == ADDR_NOC_MBOX_SRC:
            return self.noc_ni.last_mbox_src & WORD_MASK
        if addr == ADDR_NOC_CFG_CH_IDX:
            return self.noc_ni.cfg_ch_idx & WORD_MASK
        if addr == ADDR_NOC_CFG_CH_MAP:
            dst_c, dst_ch, _ = self.noc_ni.channel_table[self.noc_ni.cfg_ch_idx % self.noc_ni.num_ch]
            return ((dst_c & 0xFF) << 8) | (dst_ch & 0xFF)
        if addr == ADDR_NOC_INFO:
            return self.noc_ni.noc_info() & WORD_MASK
        if self._uses_sdram_cache(addr):
            val, lat = self.sdram_cache.read_data_word(addr)
            if lat > 1:
                self.cache_stall_cycles += (lat - 1)
                self.cycles += (lat - 1)
            return val & WORD_MASK
        return self.mem[addr % self.mem_words]

    def write_mem(self, addr: int, val: int):
        addr &= ADDR_MASK
        val &= WORD_MASK
        if addr in self.watchpoints:
            print(f"\n[WATCHPOINT] Write to 0x{addr:04X}: Old=0x{self.mem[addr]:04X}, New=0x{val:04X}")
            self.interactive_cli()

        if addr == ADDR_UART_TX:
            char = chr(val & BYTE_MASK)
            sys.stdout.write(char)
            sys.stdout.flush()
        elif addr == 0x000B and self.fifo_out_queue is not None:
            if callable(self.fifo_out_queue):
                self.fifo_out_queue(val)
            else:
                self.fifo_out_queue.append(val)
            self.mem[addr] = val
        elif addr == 0x000C and self.mailbox_handler is not None:
            self.mem[addr] = val
            self.mailbox_handler(val)
        elif self.enable_math and 0x0010 <= addr <= 0x0016:
            if addr == 0x0010:
                self.math_a_lo = val
            elif addr == 0x0011:
                self.math_a_hi = val
            elif addr == 0x0012:
                self.math_b_lo = val
            elif addr == 0x0013:
                self.math_b_hi = val
            elif addr == 0x0014:
                self._exec_math_cmd(val)
            return
        elif self.enable_fpu and 0x0030 <= addr <= 0x0034:
            if addr == 0x0030:
                self.fpu_a = val & WORD_MASK
            elif addr == 0x0031:
                self.fpu_b = val & WORD_MASK
            elif addr == 0x0032:
                self._exec_fpu_cmd(val)
            elif addr == 0x0034:
                self.fpu_flags = val & 0x1F
            return
        elif self.enable_fp4 and 0x0038 <= addr <= 0x003C:
            if addr == 0x0038:
                self.fp4_a = val & WORD_MASK
            elif addr == 0x0039:
                self.fp4_b = val & WORD_MASK
            elif addr == 0x003A:
                self._exec_fp4_cmd(val)
            elif addr == 0x003C:
                self.fp4_acc = val & WORD_MASK
            return
        elif self.enable_fp8 and 0x0050 <= addr <= 0x0054:
            if addr == 0x0050:
                self.fp8_a = val & WORD_MASK
            elif addr == 0x0051:
                self.fp8_b = val & WORD_MASK
            elif addr == 0x0052:
                self._exec_fp8_cmd(val)
            elif addr == 0x0054:
                self.fp8_acc = val & WORD_MASK
            return
        elif self.enable_bf16 and 0x0058 <= addr <= 0x005C:
            if addr == 0x0058:
                self.bf16_a = val & WORD_MASK
            elif addr == 0x0059:
                self.bf16_b = val & WORD_MASK
            elif addr == 0x005A:
                self._exec_bf16_cmd(val)
            elif addr == 0x005C:
                self.bf16_flags = val & 0x1F
            return
        elif self.enable_vec and 0x0040 <= addr <= 0x0047:
            if addr == 0x0040:
                self.vec_dst = val & WORD_MASK
            elif addr == 0x0041:
                self.vec_src_a = val & WORD_MASK
            elif addr == 0x0042:
                self.vec_src_b = val & WORD_MASK
            elif addr == 0x0043:
                self.vec_len = val & WORD_MASK
            elif addr == 0x0044:
                self._exec_vec_cmd(val)
            elif addr == 0x0045:
                self.vec_acc = val & WORD_MASK
            elif addr == 0x0046:
                self.vec_stride = val & WORD_MASK
            elif addr == 0x0047:
                self.vec_dst_stride = val & WORD_MASK
            return
        elif self.enable_eth and 0x0048 <= addr <= 0x004F and self.eth_mac is not None:
            self.eth_mac.write_reg(addr, val)
            return
        elif addr == 0x0018 and self.sd_card is not None:
            self.sd_card.set_ctrl(val)
            self.mem[addr] = val
        elif addr == 0x001A and self.sd_card is not None:
            self.sd_card._last_rx = self.sd_card.xfer(val)
        elif addr in (ADDR_CPU_VER, ADDR_CPU_CAPS, ADDR_CPU_CAPS2):
            return  # Read-only CPU info constants
        elif addr == ADDR_EPC:
            self.epc = val
            self.mem[addr] = val
        elif addr == ADDR_PWR_CTRL:
            if getattr(self, "enable_sleep", False):
                self.wake_mask = (val >> 1) & 0xF
                if val & PWR_SLEEP_REQ:
                    wv = self._compute_wake_vector()
                    if wv:
                        self.last_wake_src = wv
                        self.sleeping = False
                    else:
                        self.sleeping = True
            return
        elif getattr(self, "enable_conveyor", False) and self.conveyor_ring is not None and addr == ADDR_CONV_CTRL:
            if val & CONV_CTRL_RESET:
                self.conv_ready_q = False
                self.conv_step_pulse = False
                self.conveyor_ring.reset()
            elif val & CONV_CTRL_READY:
                self.conv_ready_q = True
                self.conveyor_ring.try_advance()
            return
        elif getattr(self, "enable_conveyor", False) and self.conveyor_ring is not None and addr >= (0x10000 - self.conveyor_words):
            slot = self.conveyor_ring.slot_for(self.conveyor_idx)
            self.conveyor_ring.slots[slot][addr - (0x10000 - self.conveyor_words)] = val & WORD_MASK
            return
        elif getattr(self, "enable_audio", False) and ADDR_AUDIO_DATA <= addr <= ADDR_AUDIO_DIV:
            if addr == ADDR_AUDIO_DATA:
                sample = (val ^ 0x8000) if (self.audio_ctrl & AUDIO_CTRL_OFFSET_BIN) else val
                # Convert unsigned 16-bit word to signed 16-bit PCM
                if sample >= 0x8000:
                    sample -= 0x10000
                self.audio_samples.append(sample)
            elif addr == ADDR_AUDIO_CTRL:
                if val & AUDIO_CTRL_RESET:
                    self.audio_samples.clear()
                    self.audio_stat = AUDIO_STAT_EMPTY | AUDIO_STAT_WM
                self.audio_ctrl = val & (~AUDIO_CTRL_RESET & WORD_MASK)
            elif addr == ADDR_AUDIO_STAT:
                # Write-1-to-clear sticky underrun flag
                if val & AUDIO_STAT_UNDERRUN:
                    self.audio_stat &= ~AUDIO_STAT_UNDERRUN
            elif addr == ADDR_AUDIO_DIV:
                self.audio_div = val & WORD_MASK
            return
        elif getattr(self, "enable_banking", False) and ADDR_BANK_SEL0 <= addr <= ADDR_BANK_SEL3:
            if self.bank_mem is None:
                self.bank_mem = [[0] * BANK_WIN_WORDS for _ in range(self.bank_count)]
            self.bank_sel[addr - ADDR_BANK_SEL0] = val % self.bank_count
            return
        elif getattr(self, "enable_banking", False) and addr >= 0x0200 and not (
            getattr(self, "enable_conveyor", False)
            and addr >= (0x10000 - self.conveyor_words)
        ):
            win = (addr >> 14) & 3
            bank = self.bank_sel[win]
            if bank != win:
                if self.bank_mem is None:
                    self.bank_mem = [[0] * BANK_WIN_WORDS for _ in range(self.bank_count)]
                self.bank_mem[bank][addr & 0x3FFF] = val & WORD_MASK
            else:
                self.mem[addr % self.mem_words] = val & WORD_MASK
            return
        elif addr == ADDR_NOC_TX_DATA:
            self.noc_ni.send_data(val)
            self.mem[addr] = val
        elif addr == ADDR_NOC_SEL_CH:
            self.noc_ni.set_sel(val)
            self.mem[addr] = self.noc_ni.get_sel()
        elif addr == ADDR_NOC_MBOX_SEND:
            self.noc_ni.send_mbox(val)
            self.mem[addr] = val
        elif addr == ADDR_NOC_CFG_CH_IDX:
            self.noc_ni.cfg_ch_idx = val % self.noc_ni.num_ch
            self.mem[addr] = self.noc_ni.cfg_ch_idx
        elif addr == ADDR_NOC_CFG_CH_MAP:
            dst_c = (val >> 8) & 0xFF
            dst_ch = val & 0xFF
            self.noc_ni.set_route(self.noc_ni.cfg_ch_idx, dst_c, dst_ch, valid=True)
            self.mem[addr] = val
        elif self._uses_sdram_cache(addr):
            _, lat = self.sdram_cache.write_data_word(addr, val)
            if lat > 1:
                self.cache_stall_cycles += (lat - 1)
                self.cycles += (lat - 1)
        else:
            self.mem[addr % self.mem_words] = val

    def _poll_stdin(self):
        """Polls host terminal for incoming characters."""
        if IS_WINDOWS:
            while msvcrt.kbhit():
                ch = msvcrt.getch()
                self.rx_queue.append(ord(ch))
        else:
            r, _, _ = select.select([sys.stdin], [], [], 0)
            if r:
                data = os.read(sys.stdin.fileno(), 1024)
                for b in data:
                    self.rx_queue.append(b)

    def _branch_to(self, target_word_addr: int):
        self.pc = target_word_addr & ADDR_MASK
        self.slot = 0

    def trigger_trap(self, vec: int):
        """Enter direct-stride hardware trap slot (matches cpu_core.dart ext_trap_req).

        Always latches interrupted return PC into hardware EPC (0x001E).
        Hardware async Trap 14 preserves R0 completely (return via ERET);
        legacy software-mailbox traps (e.g. Trap 1 in MR4OS) also set R0 for
        backwards compatibility until Track B.3 migrates MR4OS to Lean Ring.
        """
        target_slot = (self.trap_base + ((vec & 0x0F) << 4)) & ADDR_MASK
        ret_pc = (self.pc if self.slot == 0 else (self.pc + 1)) & ADDR_MASK
        self.epc = ret_pc
        if (vec & 0x0F) != 14:
            self.r[0] = ret_pc
        self._branch_to(target_slot)

    def _compute_wake_vector(self):
        """Return 4-bit enabled wake source vector {timer, uart_rx, trap14, noc_rx}."""
        m = self.wake_mask & 0xF
        wv = 0
        if (m & 0x1) and self.noc_ni is not None and (self.noc_ni.rx_stat() & 1):
            wv |= 0x1
        if (m & 0x2) and (14 in self.pending_traps):
            wv |= 0x2
        if (m & 0x4) and getattr(self, "enable_uart", True) and len(self.rx_queue) > 0:
            wv |= 0x4
        if (m & 0x8) and getattr(self, "wake_timer", False):
            wv |= 0x8
        return wv

    def step(self):
        """Executes a single instruction slot."""
        if self.halted:
            return

        if getattr(self, "enable_sleep", False) and self.sleeping:
            wv = self._compute_wake_vector()
            if wv:
                self.sleeping = False
                self.last_wake_src = wv
            else:
                self.sleep_cycles += 1
                self.cycles += 1
                return

        if self.pending_traps:
            next_vec = self.pending_traps[0]
            if (next_vec == 14 and self.slot == 0) or self._safe_trap_boundary:
                self.pending_traps.popleft()
                self._safe_trap_boundary = False
                if self.profiler is not None:
                    self.profiler.record_async_trap()
                self.trigger_trap(next_vec)
                return

        self._safe_trap_boundary = False
        current_pc = self.pc
        current_slot = self.slot
        if self.sdram_cache is not None and (self.cache_fetch or self._uses_sdram_cache(current_pc)):
            word, flat = self.sdram_cache.fetch_inst_word(current_pc)
            if flat > 1:
                self.cache_stall_cycles += (flat - 1)
                self.cycles += (flat - 1)
        else:
            word = self.mem[current_pc % self.mem_words]

        if current_slot == 0:
            instr = word & BYTE_MASK
        else:
            instr = (word >> 8) & BYTE_MASK

        opcode = (instr >> 4) & 0x0F
        arg = instr & 0x0F
        rr = (arg >> 2) & 0x03
        rl = arg & 0x03

        if self.trace and current_slot == 0:
            sym = f" <{self.addr_to_sym[current_pc]}>" if current_pc in self.addr_to_sym else ""
            print(f"\nPC:0x{current_pc:04X}{sym} [0x{word:04X}] | R0:{self.r[0]:04X} R1:{self.r[1]:04X} R2:{self.r[2]:04X} R3:{self.r[3]:04X}")

        # Advance slot / PC tracking default
        next_pc = current_pc
        next_slot = current_slot + 1
        if next_slot > 1:
            next_slot = 0
            next_pc = (current_pc + 1) & ADDR_MASK

        self.pc = next_pc
        self.slot = next_slot
        self.cycles += 1

        # ----------------------------------------------------------------------
        # Opcode Decoding
        # ----------------------------------------------------------------------
        branch_taken = False
        if opcode == OP_LD_REG:
            if rr == 3 and rl == 3:
                # 0x0F: ERET — atomic return to hardware EPC (preserves R0..R3)
                branch_taken = True
                self._branch_to(self.epc)
            else:
                self.r[rr] = self.r[rl]

        elif opcode == OP_LD_IMM4:
            self.r[0] = arg

        elif opcode == OP_LD_PEEK:
            addr_peek = self.r[rl] & ADDR_MASK
            if addr_peek == 0x000A and self.fifo_in_queue is not None and not self.fifo_in_queue:
                # Blocking FIFO_IN pop: stall on this instruction until data arrives
                self.pc = current_pc
                self.slot = current_slot
                return
            self.r[rr] = self.read_mem(addr_peek)

        elif opcode == OP_LD_POKE:
            self.write_mem(self.r[rr], self.r[rl])

        elif opcode == OP_LD_POP:
            # LD Rr, (Rl++)
            ptr = self.r[rl]
            self.r[rr] = self.read_mem(ptr)
            self.r[rl] = (ptr + 1) & ADDR_MASK

        elif opcode == OP_LD_PUSH:
            # LD (--Rr), Rl
            ptr = (self.r[rr] - 1) & ADDR_MASK
            val_to_write = self.r[rl]
            self.r[rr] = ptr
            self.write_mem(ptr, val_to_write)

        elif opcode == OP_ADD:
            res = (self.r[rr] + self.r[rl]) & WORD_MASK
            self.r[rr] = res

        elif opcode == OP_SUB:
            res = (self.r[rr] - self.r[rl]) & WORD_MASK
            self.r[rr] = res

        elif opcode == OP_OR:
            self.r[rr] = (self.r[rr] | self.r[rl]) & WORD_MASK

        elif opcode == OP_XOR:
            self.r[rr] = (self.r[rr] ^ self.r[rl]) & WORD_MASK

        elif opcode == OP_AND:
            # Native single-cycle AND
            self.r[rr] = (self.r[rr] & self.r[rl]) & WORD_MASK

        elif opcode == OP_SHIFT:
            if rr == SUB_SHIFT_L:
                self.r[rl] = (self.r[rl] << 1) & WORD_MASK
            elif rr == SUB_SHIFT_R:
                self.r[rl] = (self.r[rl] >> 1) & WORD_MASK
            elif rr == SUB_SHIFT_AR:
                sign = self.r[rl] & 0x8000
                self.r[rl] = (self.r[rl] >> 1) | sign
            elif rr == SUB_SHIFT_XCHG:
                tmp = self.r[rl]
                self.r[rl] = self.shadow_r[rl]
                self.shadow_r[rl] = tmp

        elif opcode == OP_ROT_INC_DEC:
            if rr == SUB_ROT_L:
                msb = (self.r[rl] >> 15) & 1
                self.r[rl] = ((self.r[rl] << 1) | msb) & WORD_MASK
            elif rr == SUB_ROT_R:
                lsb = self.r[rl] & 1
                self.r[rl] = ((self.r[rl] >> 1) | (lsb << 15)) & WORD_MASK
            elif rr == SUB_INC:
                self.r[rl] = (self.r[rl] + 1) & WORD_MASK
            elif rr == SUB_DEC:
                self.r[rl] = (self.r[rl] - 1) & WORD_MASK

        elif opcode == OP_JMP_Z:
            # JMP.Z Rr, Rl -> Branch to Rr if Rl == 0
            if self.r[rl] == 0:
                branch_taken = True
                self._branch_to(self.r[rr])

        elif opcode == OP_JMP_M:
            # JMP.M Rr, Rl -> Branch to Rr if Rl is negative (bit 15 set)
            if (self.r[rl] & 0x8000) != 0:
                branch_taken = True
                self._branch_to(self.r[rr])

        elif opcode == OP_JMP_SPECIAL:
            if current_slot != 0 and rr != SUB_JMP:
                # Word-alignment fault for PUSH8, LINK, TRAP -> direct-stride Trap 15
                print(f"\n[FAULT] Slot 1 alignment violation at PC:0x{current_pc:04X}")
                self.r[0] = (current_pc + 1) & ADDR_MASK
                self.epc = self.r[0]
                self._branch_to((self.trap_base + (15 << 4)) & ADDR_MASK)
                if self.profiler is not None:
                    self.profiler.record(OP_JMP_SPECIAL, SUB_TRAP, 0, current_slot, True, current_pc, self.pc)
                return

            if rr == SUB_JMP:
                branch_taken = True
                self._branch_to(self.r[rl])
                if rl == 0:
                    self._safe_trap_boundary = True

            elif rr == SUB_LINK:
                branch_taken = True
                target = self.r[rl]
                self.r[0] = (current_pc + 1) & ADDR_MASK
                self._branch_to(target)

            elif rr == SUB_PUSH8:
                imm8 = (word >> 8) & BYTE_MASK
                self.r[rl] = ((self.r[rl] << 8) | imm8) & WORD_MASK
                self.pc = (current_pc + 1) & ADDR_MASK
                self.slot = 0

            elif rr == SUB_TRAP:
                branch_taken = True
                vec = self.r[rl] & 0x0F
                target_slot = (self.trap_base + (vec << 4)) & ADDR_MASK
                self.r[0] = (current_pc + 1) & ADDR_MASK
                self.epc = self.r[0]
                self._branch_to(target_slot)

        if self.profiler is not None:
            self.profiler.record(opcode, rr, rl, current_slot, branch_taken, current_pc, self.pc)

    def interactive_cli(self):
        """Interactive debugger command loop ((m4db))."""
        print(f"\n--- MicroRISC4 Debugger (m4db) ---")
        print(f"PC: 0x{self.pc:04X} (Slot {self.slot}), Cycles: {self.cycles}")

        while True:
            try:
                cmd_line = input("(m4db) ").strip()
            except (EOFError, KeyboardInterrupt):
                print()
                return

            if not cmd_line:
                continue

            parts = cmd_line.split()
            cmd = parts[0].lower()
            args = parts[1:]

            if cmd in ("h", "help", "?"):
                self.print_help()

            elif cmd in ("c", "cont", "continue"):
                print("Continuing execution (Press Ctrl+C to halt into debugger)...")
                return

            elif cmd in ("s", "step"):
                self.step()
                sym = f" <{self.addr_to_sym[self.pc]}>" if self.pc in self.addr_to_sym else ""
                print(f"Step -> PC: 0x{self.pc:04X}{sym} Slot:{self.slot}")

            elif cmd in ("stepw", "next", "n"):
                start_pc = self.pc
                while self.pc == start_pc and not self.halted:
                    self.step()
                sym = f" <{self.addr_to_sym[self.pc]}>" if self.pc in self.addr_to_sym else ""
                print(f"Step Word -> PC: 0x{self.pc:04X}{sym}")

            elif cmd in ("r", "regs"):
                print(f"R0: 0x{self.r[0]:04X}  R1: 0x{self.r[1]:04X}  R2: 0x{self.r[2]:04X}  R3: 0x{self.r[3]:04X}")
                print(f"s0: 0x{self.shadow_r[0]:04X}  s1: 0x{self.shadow_r[1]:04X}  s2: 0x{self.shadow_r[2]:04X}  s3: 0x{self.shadow_r[3]:04X}")
                print(f"PC: 0x{self.pc:04X}  Slot: {self.slot}  RSP: 0x{self.mem[4]:04X}  ASP: 0x{self.mem[5]:04X}")

            elif cmd in ("m", "mem", "dump"):
                if not args:
                    print("Usage: m <addr/label> [count]")
                    continue
                start = self.parse_addr_or_symbol(args[0])
                if start is None:
                    print(f"Invalid address: {args[0]}")
                    continue
                cnt = int(args[1], 0) if len(args) > 1 else 8
                for i in range(cnt):
                    addr = (start + i) & ADDR_MASK
                    val = self.mem[addr]
                    lo = val & 0xFF
                    hi = (val >> 8) & 0xFF
                    c_lo = chr(lo) if 32 <= lo <= 126 else "."
                    c_hi = chr(hi) if 32 <= hi <= 126 else "."
                    sym = f" <{self.addr_to_sym[addr]}>" if addr in self.addr_to_sym else ""
                    print(f"  0x{addr:04X}{sym:20s}: 0x{val:04X}  [{lo:02X} {hi:02X}]  '{c_lo}{c_hi}'")

            elif cmd in ("b", "break"):
                if not args:
                    print("Usage: b <addr/label>")
                    continue
                addr = self.parse_addr_or_symbol(args[0])
                if addr is None:
                    print(f"Invalid address: {args[0]}")
                    continue
                self.breakpoints.add(addr)
                print(f"Breakpoint set at 0x{addr:04X}")

            elif cmd in ("blist",):
                print(f"Active breakpoints: {[f'0x{a:04X}' for a in sorted(self.breakpoints)]}")

            elif cmd in ("bdel",):
                if not args:
                    print("Usage: bdel <addr/label>")
                    continue
                addr = self.parse_addr_or_symbol(args[0])
                if addr in self.breakpoints:
                    self.breakpoints.remove(addr)
                    print(f"Removed breakpoint at 0x{addr:04X}")

            elif cmd in ("watch",):
                if not args:
                    print("Usage: watch <addr/label>")
                    continue
                addr = self.parse_addr_or_symbol(args[0])
                if addr is not None:
                    self.watchpoints.add(addr)
                    print(f"Watchpoint set for writes to 0x{addr:04X}")

            elif cmd in ("g", "jump", "goto"):
                if not args:
                    print("Usage: g <addr/label>  or  jump <addr/label>")
                    continue
                target = self.parse_addr_or_symbol(args[0])
                if target is None:
                    print(f"Invalid target address or symbol: {args[0]}")
                    continue
                self.pc = target & ADDR_MASK
                self.slot = 0
                sym_info = f" <{self.addr_to_sym[self.pc]}>" if self.pc in self.addr_to_sym else ""
                print(f"Jumping to 0x{self.pc:04X}{sym_info} and continuing execution...")
                return

            elif cmd == "load":
                if len(args) < 2:
                    print("Usage: load <filename> <addr/label>")
                    continue

                filename = args[0]
                target_addr = self.parse_addr_or_symbol(args[1])

                if target_addr is None:
                    print(f"Error: Invalid load address or symbol '{args[1]}'")
                    continue

                if not os.path.exists(filename):
                    print(f"Error: File '{filename}' not found")
                    continue

                try:
                    with open(filename, "rb") as f:
                        raw_data = f.read()

                    # Pad to even number of bytes for 16-bit word alignment
                    if len(raw_data) % 2 != 0:
                        raw_data += b"\x00"

                    words_count = len(raw_data) // 2
                    for i in range(words_count):
                        slot0 = raw_data[i * 2]
                        slot1 = raw_data[i * 2 + 1]
                        dest_addr = (target_addr + i) & ADDR_MASK
                        self.mem[dest_addr] = (slot1 << 8) | slot0

                    end_addr = (target_addr + words_count - 1) & ADDR_MASK
                    print(f"Loaded {words_count} words ({len(raw_data)} bytes) from '{filename}' into [0x{target_addr:04X}..0x{end_addr:04X}]")

                except Exception as e:
                    print(f"Error loading file: {e}")

            elif cmd == "save":
                if len(args) < 3:
                    print("Usage: save <addr/label> <length> <filename>")
                    continue

                start_addr = self.parse_addr_or_symbol(args[0])
                if start_addr is None:
                    print(f"Error: Invalid start address or symbol '{args[0]}'")
                    continue

                try:
                    length = int(args[1], 0)
                except ValueError:
                    print(f"Error: Invalid length '{args[1]}'")
                    continue

                filename = args[2]

                try:
                    out_bytes = bytearray()
                    for i in range(length):
                        src_addr = (start_addr + i) & ADDR_MASK
                        word_val = self.mem[src_addr]
                        slot0 = word_val & BYTE_MASK
                        slot1 = (word_val >> 8) & BYTE_MASK
                        out_bytes.append(slot0)
                        out_bytes.append(slot1)

                    with open(filename, "wb") as f:
                        f.write(out_bytes)

                    end_addr = (start_addr + length - 1) & ADDR_MASK
                    print(f"Saved {length} words ({len(out_bytes)} bytes) from [0x{start_addr:04X}..0x{end_addr:04X}] to '{filename}'")

                except Exception as e:
                    print(f"Error saving file: {e}")

            elif cmd in ("q", "quit", "exit"):
                print("Exiting simulator.")
                self.running = False
                if not IS_WINDOWS and sys.stdin.isatty() and hasattr(self, "_orig_term_settings") and self._orig_term_settings is not None:
                    try:
                        termios.tcsetattr(sys.stdin, termios.TCSADRAIN, self._orig_term_settings)
                    except Exception:
                        pass
                sys.exit(0)

            else:
                print(f"Unknown command: '{cmd}'. Type 'help' for debugger commands.")

    def print_help(self):
        print("""
Execution & Stepping:
  s, step                        Step 1 instruction slot
  n, next, stepw                 Step 1 full 16-bit word
  c, cont                        Continue execution until breakpoint or Ctrl+C
  g, jump <addr/label>           Set PC to arbitrary address/label and continue

Breakpoints & Watchpoints:
  b, break <addr/label>          Set breakpoint at word address
  blist                          List all breakpoints
  bdel <addr/label>              Delete breakpoint
  watch <addr/label>             Set watchpoint on memory writes

Inspection & Memory:
  r, regs                        Display all general and shadow registers
  m, mem <addr/label> [count]    Dump memory words in hex and ASCII

File Operations:
  load <filename> <addr/label>         Load binary file into memory at address
  save <addr/label> <length> <filename> Save length words from memory to binary file

Control:
  q, quit                        Exit simulator
""")


def connect_os_workers(os_sim: MicroRISC4Sim, worker_sims: list[MicroRISC4Sim],
                       fifo_depth: int = 16, mesh_w: int = 0, mesh_h: int = 0) -> LeanNocFabric:
    """Link Core 0 (OS) and Worker Cores 1..N via the unified Hardware Lean Ring / 2D Mesh (0x0020-0x002A)."""
    return LeanNocFabric([os_sim, *worker_sims], fifo_depth=fifo_depth, mesh_w=mesh_w, mesh_h=mesh_h)


def connect_os_worker(os_sim: MicroRISC4Sim, worker_sim: MicroRISC4Sim, fifo_depth: int = 16) -> LeanNocFabric:
    """Link Core 0 (OS) and a single Worker Core via the unified Hardware Lean Ring (0x0020-0x002A)."""
    return connect_os_workers(os_sim, [worker_sim], fifo_depth=fifo_depth)


def main():
    parser = argparse.ArgumentParser(description="MicroRISC4 Instruction-Level Python Simulator (mr4sim)")
    parser.add_argument("binary", help="Path to binary file (.bin)")
    parser.add_argument("--memwords", type=lambda x: int(x, 0), default=65536, help="Physical memory capacity in words (default: 65536)")
    parser.add_argument("--core-id", type=lambda x: int(x, 0), default=0, help="Hardware Core ID (default: 0)")
    parser.add_argument("--disable-cpuid", action="store_true", help="Disable CPUID at 0x000D (treat as RAM)")
    parser.add_argument("--disable-uart", action="store_true", help="Disable UART MMIO at 0x000E/0x000F (treat as RAM)")
    parser.add_argument("--enable-math", action="store_true", help="Enable 32-bit Math Accelerator MMIO at 0x0010-0x0016 (sets CAP_MATH_ACCEL)")
    parser.add_argument("--enable-fpu", action="store_true", help="Enable IEEE-754 binary16 (fp16) FPU MMIO at 0x0030-0x0034 (sets CAP_FPU)")
    parser.add_argument("--enable-fp4", action="store_true", help="Enable OCP MXFP4 (E2M1) fp4x4 SIMD/dot MMIO at 0x0038-0x003C (sets CAP_FP4)")
    parser.add_argument("--enable-fp8", action="store_true", help="Enable OCP FP8 (E4M3FN/E5M2) fp8x2 SIMD/dot MMIO at 0x0050-0x0054 (sets CAP_FP8)")
    parser.add_argument("--enable-bf16", action="store_true", help="Enable Brain Float16 (BF16) IEEE RNE MMIO at 0x0058-0x005C (sets CAP_BF16)")
    parser.add_argument("--enable-vec", action="store_true", help="Enable SRAM-streaming VectorEngine DMA MMIO at 0x0040-0x0047 (sets CAP_VEC)")
    parser.add_argument("--enable-eth", action="store_true", help="Enable RGMII Ethernet MAC + MDIO MMIO at 0x0048-0x004F (sets CAP_ETH)")
    parser.add_argument("--enable-sleep", action="store_true", help="Enable hardware core sleep/wake MMIO (PWR_CTRL @ 0x001F, sets CPU_CAPS2.b0)")
    parser.add_argument("--enable-conveyor", action="store_true", help="Enable zero-copy rotating Memory Conveyor @ 0x002C-0x002F (sets CPU_CAPS2.b1)")
    parser.add_argument("--conveyor-words", type=lambda x: int(x, 0), default=DEFAULT_CONVEYOR_WORDS, help="Memory Conveyor window size in words (default: 1024)")
    parser.add_argument("--audio-out", default=None, help="Enable AUDIO_OUT MMIO (0x0068-0x006B, CAP2_AUDIO_I2S) and capture 16-bit PCM WAV to file")
    parser.add_argument("--sample-rate", type=int, default=DEFAULT_AUDIO_RATE, help=f"Sample rate in Hz for --audio-out WAV (default: {DEFAULT_AUDIO_RATE})")
    parser.add_argument("--eth-speed", type=int, choices=(1000, 100), default=1000, help="Simulated RTL8211FD link speed in Mbps (default: 1000)")
    parser.add_argument("--eth-link-down", action="store_true", help="Simulate unplugged Ethernet cable (PHY link down)")
    parser.add_argument("--eth-no-dhcp", action="store_true", help="Disable virtual DHCP server on VirtualEthLan")
    parser.add_argument("--eth-thinsrv-dir", default=None, help="Serve a MockThinServer sandbox directory over UDP port 9000 on the virtual LAN")
    parser.add_argument("--eth-thinsrv-udp", default=None, help="Forward ThinServer UDP port 9000 packets to a live host UDP server (HOST:PORT)")
    parser.add_argument("--trapbase", type=lambda x: int(x, 0), default=0x0100, help="Vector table base address (default: 0x0010)")
    parser.add_argument("--startaddr", type=lambda x: int(x, 0), default=None,
                        help="Starting word address (hex e.g. 0x0100). Default: reset vector at mem[0xFFF0]")
    parser.add_argument("--loadaddr", type=lambda x: int(x, 0), default=0,
                        help="Word offset at which to load the binary into memory (default: 0x0000)")
    parser.add_argument("--debug", action="store_true", help="Halt into debugger immediately before execution")
    parser.add_argument("--trace", action="store_true", help="Print PC and register state on every cycle")
    parser.add_argument("--sym", default=None, help="Assembler listing file (.lst) for symbol resolution")
    parser.add_argument("--sd-image", default=None, help="Path to FAT32 SD disk image for SPI SD card emulation")
    parser.add_argument("--worker", default=None, help="Path to worker_stub.bin to run on worker cores linked via FIFO/Mailbox")
    parser.add_argument("--workers", type=int, default=1, help="Number of worker cores to launch when --worker is set (1..15, default: 1)")
    parser.add_argument("--topology", choices=("ring", "mesh", "torus"), default="ring",
                        help="Multi-core NoC topology (ring, mesh, or torus; default: ring)")
    parser.add_argument("--mesh-w", type=int, default=0, help="2D mesh width (columns, 2..15) when --topology mesh|torus")
    parser.add_argument("--mesh-h", type=int, default=0, help="2D mesh height (rows, 2..15) when --topology mesh|torus")
    parser.add_argument("--profile", action="store_true", help="Collect and print dynamic instruction mix, load-use hazard, and CPI profile on exit")
    parser.add_argument("--max-steps", type=int, default=0, help="Stop cleanly after N simulator steps (0 = unlimited)")
    args = parser.parse_args()

    if not os.path.exists(args.binary):
        print(f"Error: Binary file '{args.binary}' not found.", file=sys.stderr)
        sys.exit(1)

    sim = MicroRISC4Sim(trace=args.trace, core_id=args.core_id, profile=args.profile)
    sim.enable_cpuid = not args.disable_cpuid
    sim.enable_uart = not args.disable_uart
    sim.enable_math = args.enable_math
    sim.enable_fpu = args.enable_fpu
    sim.enable_fp4 = args.enable_fp4
    sim.enable_fp8 = args.enable_fp8
    sim.enable_bf16 = args.enable_bf16
    sim.enable_vec = args.enable_vec
    sim.enable_sleep = args.enable_sleep
    sim.enable_conveyor = args.enable_conveyor
    sim.conveyor_words = args.conveyor_words
    if args.audio_out:
        sim.enable_audio = True
        sim.audio_sample_rate = max(1, args.sample_rate)
    if args.enable_eth or args.eth_thinsrv_dir or args.eth_thinsrv_udp:
        udp_fwd = None
        if args.eth_thinsrv_udp:
            if ":" in args.eth_thinsrv_udp:
                h, p = args.eth_thinsrv_udp.rsplit(":", 1)
                udp_fwd = (h, int(p, 0))
            else:
                udp_fwd = (args.eth_thinsrv_udp, 9000)
        mock_srv = None
        if args.eth_thinsrv_dir:
            sys.path.insert(0, str(Path(__file__).resolve().parent))
            import thinsrv_proto as tp
            mock_srv = tp.MockThinServer(Path(args.eth_thinsrv_dir), server_name="Mr4SimThinServer")
        lan = VirtualEthLan(
            speed_mbps=args.eth_speed,
            link_up=not args.eth_link_down,
            dhcp_enabled=not args.eth_no_dhcp,
            thinsrv_port=udp_fwd[1] if udp_fwd is not None else 9000,
            mock_thinserver=mock_srv,
            udp_forward_addr=udp_fwd,
        )
        sim.enable_eth = True
        sim.eth_mac = EthMacSim(lan=lan)
    sim.trap_base = args.trapbase & ADDR_MASK
    if args.sd_image:
        sim.sd_card = SpiSdCard(Path(args.sd_image).read_bytes())
    sim.load_binary(args.binary, offset=args.loadaddr)

    if args.sym:
        sim.load_symbols(args.sym)

    if args.startaddr is not None:
        sim.pc = args.startaddr & ADDR_MASK
    else:
        sim.pc = 0x0100

    worker_sims: list[MicroRISC4Sim] = []
    if args.worker or (args.topology in ("mesh", "torus") and args.mesh_w >= 2 and args.mesh_h >= 2):
        mesh_w = args.mesh_w if args.topology in ("mesh", "torus") else 0
        mesh_h = args.mesh_h if args.topology in ("mesh", "torus") else 0
        if args.worker:
            if not os.path.exists(args.worker):
                print(f"Error: Worker binary '{args.worker}' not found.", file=sys.stderr)
                sys.exit(1)
            worker_bin = args.worker
            num_workers = (mesh_w * mesh_h - 1) if (mesh_w >= 2 and mesh_h >= 2) else max(1, min(15, args.workers))
        else:
            worker_bin = args.binary
            num_workers = mesh_w * mesh_h - 1
        for cid in range(1, num_workers + 1):
            ws = MicroRISC4Sim(trace=False, core_id=cid)
            ws.enable_cpuid = not args.disable_cpuid
            ws.enable_math = args.enable_math
            ws.enable_fpu = args.enable_fpu
            ws.enable_fp4 = args.enable_fp4
            ws.enable_fp8 = args.enable_fp8
            ws.enable_bf16 = args.enable_bf16
            ws.enable_vec = args.enable_vec
            ws.enable_sleep = args.enable_sleep
            ws.enable_conveyor = args.enable_conveyor
            ws.conveyor_words = args.conveyor_words
            ws.trap_base = args.trapbase & ADDR_MASK
            ws.load_binary(worker_bin, offset=0)
            ws.pc = 0x0100
            worker_sims.append(ws)
        connect_os_workers(sim, worker_sims, mesh_w=mesh_w, mesh_h=mesh_h)
        if args.enable_conveyor and len(worker_sims) >= 2:
            ConveyorRing(worker_sims, words=args.conveyor_words)

    if args.debug:
        sim.interactive_cli()

    old_settings = termios.tcgetattr(sys.stdin) if not IS_WINDOWS and sys.stdin.isatty() else None
    sim._orig_term_settings = old_settings
    try:
        while sim.running:
            try:
                if not IS_WINDOWS and sys.stdin.isatty():
                    tty.setcbreak(sys.stdin.fileno())

                while sim.running:
                    # Fast native C99 interactive loop (~145x faster than pure Python!)
                    if (
                        not sim.breakpoints
                        and not sim.trace
                        and sim.profiler is None
                        and not sim.enable_audio
                    ):
                        try:
                            import mr4sim_accel
                            used_c = mr4sim_accel.fast_run_interactive(
                                sim,
                                workers=worker_sims,
                                max_steps=args.max_steps,
                            )
                            if used_c:
                                break
                        except ImportError:
                            pass

                    # Check breakpoints
                    if sim.slot == 0 and sim.pc in sim.breakpoints:
                        if old_settings:
                            termios.tcsetattr(sys.stdin, termios.TCSADRAIN, old_settings)
                        print(f"\n[BREAKPOINT] Reached breakpoint at 0x{sim.pc:04X}")
                        sim.interactive_cli()
                        if not IS_WINDOWS and sys.stdin.isatty():
                            tty.setcbreak(sys.stdin.fileno())

                    sim.step()
                    for ws in worker_sims:
                        if not ws.halted:
                            ws.step()
                    if args.max_steps > 0 and sim.cycles >= args.max_steps:
                        sim.running = False
                        break

            except KeyboardInterrupt:
                if old_settings:
                    termios.tcsetattr(sys.stdin, termios.TCSADRAIN, old_settings)
                print("\n[INTERRUPT] Pausing execution into debugger.")
                sim.interactive_cli()

    finally:
        if sim.eth_mac is not None:
            sim.eth_mac.lan.close()
        if args.audio_out and sim.audio_samples:
            nchannels = 2 if (sim.audio_ctrl & AUDIO_CTRL_STEREO) else 1
            samples = sim.audio_samples
            if nchannels == 2 and (len(samples) & 1):
                samples = samples[:-1]
            out_path = Path(args.audio_out)
            out_path.parent.mkdir(parents=True, exist_ok=True)
            with wave.open(str(out_path), "wb") as wf:
                wf.setnchannels(nchannels)
                wf.setsampwidth(2)
                wf.setframerate(sim.audio_sample_rate)
                wf.writeframes(struct.pack(f"<{len(samples)}h", *samples))
            frames = len(samples) // nchannels
            dur = frames / float(sim.audio_sample_rate)
            ch_label = "stereo" if nchannels == 2 else "mono"
            print(
                f"[AUDIO] Wrote {frames} {ch_label} frames ({dur:.3f}s @ {sim.audio_sample_rate} Hz) to {out_path}",
                file=sys.stderr,
            )
        elif args.audio_out:
            print(f"[AUDIO] No samples written to AUDIO_DATA (0x{ADDR_AUDIO_DATA:04X}).", file=sys.stderr)
        if old_settings:
            termios.tcsetattr(sys.stdin, termios.TCSADRAIN, old_settings)
        if args.profile and sim.profiler is not None:
            print("\n" + sim.profiler.format_report(os.path.basename(args.binary)), file=sys.stderr)


if __name__ == "__main__":
    main()



# === Lean-Core I/D-Cache & SDRAM Burst/Write-Behind Model ===
class DirectMappedCache:
    """Direct-mapped cache line model with burst refill and write-behind support."""
    def __init__(self, num_lines: int = 32, line_words: int = 8, write_back: bool = True):
        assert num_lines > 0 and (num_lines & (num_lines - 1)) == 0, "num_lines must be power of 2"
        assert line_words > 0 and (line_words & (line_words - 1)) == 0, "line_words must be power of 2"
        self.num_lines = num_lines
        self.line_words = line_words
        self.write_back = write_back
        # Each entry: dict(tag=int|None, valid=bool, dirty=bool, words=list[int])
        self.lines = [
            {"tag": None, "valid": False, "dirty": False, "words": [0] * line_words}
            for _ in range(num_lines)
        ]
        self.hits = 0
        self.misses = 0
        self.writebacks = 0

    def _split_addr(self, word_addr: int):
        offset = word_addr & (self.line_words - 1)
        idx_mask = self.num_lines - 1
        index = (word_addr >> self.line_words.bit_length() - 1) & idx_mask
        tag = word_addr >> ((self.line_words.bit_length() - 1) + (self.num_lines.bit_length() - 1))
        return tag, index, offset

    def lookup(self, word_addr: int):
        tag, index, offset = self._split_addr(word_addr)
        line = self.lines[index]
        if line["valid"] and line["tag"] == tag:
            self.hits += 1
            return True, index, offset, line["words"][offset]
        self.misses += 1
        return False, index, offset, 0

    def fill_line(self, word_addr: int, burst_words: list[int]):
        tag, index, _ = self._split_addr(word_addr)
        line = self.lines[index]
        evicted = None
        if line["valid"] and line["dirty"] and self.write_back:
            base_addr = ((line["tag"] << ((self.line_words.bit_length() - 1) + (self.num_lines.bit_length() - 1)))
                         | (index << (self.line_words.bit_length() - 1)))
            evicted = (base_addr, list(line["words"]))
            self.writebacks += 1
        padded = list(burst_words[:self.line_words])
        if len(padded) < self.line_words:
            padded.extend([0] * (self.line_words - len(padded)))
        line["tag"] = tag
        line["valid"] = True
        line["dirty"] = False
        line["words"] = padded
        return evicted

    def write_word(self, word_addr: int, val: int) -> bool:
        """Returns True if hit in cache and updated locally; False if miss."""
        tag, index, offset = self._split_addr(word_addr)
        line = self.lines[index]
        if line["valid"] and line["tag"] == tag:
            self.hits += 1
            line["words"][offset] = val & WORD_MASK
            line["dirty"] = True
            return True
        self.misses += 1
        return False

class SdramCacheSubsystem:
    """Models lean local RAM + I/D caches + SDRAM burst reads + write-behind queue."""
    def __init__(self, local_words: int = 2048, sdram_words: int = 16 * 1024 * 1024,
                 line_words: int = 8, i_lines: int = 32, d_lines: int = 32,
                 write_behind_depth: int = 16, act_cycles: int = 2,
                 cas_cycles: int = 2, pre_cycles: int = 2, refresh_interval: int = 374):
        assert 1 <= local_words <= 65536, "Core memory capped at 64K words (128K bytes)"
        self.local_words = local_words
        self.sdram = [0] * min(sdram_words, 262144)  # backing store (capped array for fast sim)
        self._sdram_full_words = sdram_words
        self.line_words = line_words
        self.icache = DirectMappedCache(num_lines=i_lines, line_words=line_words, write_back=False)
        self.dcache = DirectMappedCache(num_lines=d_lines, line_words=line_words, write_back=True)

        # Write-behind queue entries: (sdram_word_addr, val16)
        self.write_behind = deque()
        self.write_behind_depth = write_behind_depth

        # SDRAM timing parameters (in system/controller cycles)
        self.act_cycles = act_cycles
        self.cas_cycles = cas_cycles
        self.pre_cycles = pre_cycles
        self.refresh_interval = refresh_interval
        self._refresh_countdown = refresh_interval
        self._busy_cycles = 0
        self.total_cycles = 0
        self.sdram_burst_reads = 0
        self.sdram_writes = 0
        self.sdram_refreshes = 0

    def _sdram_idx(self, addr: int) -> int:
        return addr % len(self.sdram)

    def _burst_read_cycles(self) -> int:
        # ACT + CAS + 1 cycle/word burst streaming + PRE
        return self.act_cycles + self.cas_cycles + self.line_words + self.pre_cycles

    def _single_write_cycles(self) -> int:
        return self.act_cycles + 1 + self.pre_cycles

    def tick(self, n: int = 1):
        for _ in range(n):
            self.total_cycles += 1
            if self._busy_cycles > 0:
                self._busy_cycles -= 1
            self._refresh_countdown -= 1
            if self._refresh_countdown <= 0:
                self._refresh_countdown = self.refresh_interval
                self.sdram_refreshes += 1
                self._busy_cycles += (self.pre_cycles + self.act_cycles)
            # Drain one write-behind item when SDRAM is idle and no miss is active
            if self._busy_cycles == 0 and self.write_behind:
                w_addr, w_val = self.write_behind.popleft()
                self.sdram[self._sdram_idx(w_addr)] = w_val & WORD_MASK
                self.sdram_writes += 1
                self._busy_cycles += self._single_write_cycles()

    def fetch_inst_word(self, word_addr: int) -> tuple[int, int]:
        """Returns (word16, latency_cycles) via I-Cache with SDRAM burst refill on miss."""
        hit, _, _, val = self.icache.lookup(word_addr)
        if hit:
            self.tick(1)
            return val, 1
        base = word_addr & ~(self.line_words - 1)
        burst = [self.sdram[self._sdram_idx(base + i)] for i in range(self.line_words)]
        self.icache.fill_line(word_addr, burst)
        lat = self._burst_read_cycles()
        self.sdram_burst_reads += 1
        self.tick(lat)
        _, _, _, val_after = self.icache.lookup(word_addr)
        self.icache.hits -= 1  # don't double-count fill lookup as hit
        return val_after, lat

    def read_data_word(self, word_addr: int) -> tuple[int, int]:
        """Returns (word16, latency_cycles) via D-Cache (with write-behind forwarding)."""
        # Check write-behind queue for matching address (RAW hazard forwarding)
        for w_addr, w_val in reversed(self.write_behind):
            if w_addr == word_addr:
                self.tick(1)
                return w_val, 1

        hit, _, _, val = self.dcache.lookup(word_addr)
        if hit:
            self.tick(1)
            return val, 1

        base = word_addr & ~(self.line_words - 1)
        burst = [self.sdram[self._sdram_idx(base + i)] for i in range(self.line_words)]
        evicted = self.dcache.fill_line(word_addr, burst)
        lat = self._burst_read_cycles()
        self.sdram_burst_reads += 1
        if evicted is not None:
            ev_base, ev_words = evicted
            for idx_w, ew in enumerate(ev_words):
                self.write_behind.append((ev_base + idx_w, ew))
            lat += self.pre_cycles
        self.tick(lat)
        _, _, _, val_after = self.dcache.lookup(word_addr)
        self.dcache.hits -= 1
        return val_after, lat

    def write_data_word(self, word_addr: int, val: int) -> tuple[bool, int]:
        """Writes to D-Cache if hit; enqueues write-behind if queue has room. Returns (hit, lat)."""
        hit = self.dcache.write_word(word_addr, val)
        if not hit:
            # Allocate line via burst read, apply write, and enqueue write-behind if space allows
            base = word_addr & ~(self.line_words - 1)
            burst = [self.sdram[self._sdram_idx(base + i)] for i in range(self.line_words)]
            self.dcache.fill_line(word_addr, burst)
            self.dcache.write_word(word_addr, val)
            self.dcache.hits -= 1
            if len(self.write_behind) < self.write_behind_depth:
                self.write_behind.append((word_addr, val & WORD_MASK))
            lat = self._burst_read_cycles()
            self.sdram_burst_reads += 1
            self.tick(lat)
            return False, lat

        # Queue write-behind entry if not full (keeps core moving without waiting for SDRAM write)
        if len(self.write_behind) < self.write_behind_depth:
            self.write_behind.append((word_addr, val & WORD_MASK))
            self.tick(1)
            return True, 1

        # If write-behind queue is full, drain one entry first
        w_addr, w_val = self.write_behind.popleft()
        self.sdram[self._sdram_idx(w_addr)] = w_val
        self.sdram_writes += 1
        self.write_behind.append((word_addr, val & WORD_MASK))
        lat = self._single_write_cycles()
        self.tick(lat)
        return True, lat

# === SdramCacheSubsystem Integration ===


# === Multi-Client NoC Cache/Memory Service ===
# Simple 16-bit request encoding over DATA channel:
#   bits [15:14]: op (0 = READ, 1 = WRITE)
#   bits [13:0] : 14-bit word address offset (added to base_addr)
MEM_REQ_OP_READ  = 0
MEM_REQ_OP_WRITE = 1

def encode_mem_req(op: int, addr_offset: int) -> int:
    return ((op & 0x3) << 14) | (addr_offset & 0x3FFF)

def decode_mem_req(word: int) -> tuple[int, int]:
    return (word >> 14) & 0x3, word & 0x3FFF

class NocCacheServer:
    """Service loop/step helper on a server core that handles NoC memory/cache requests."""
    def __init__(self, cluster: NocCluster, server_core_id: int, req_ch: int,
                 sdram_cache: SdramCacheSubsystem, base_addr: int = 0x4000,
                 notify_mbox_ch: int | None = None):
        self.cluster = cluster
        self.server_core_id = server_core_id
        self.req_ch = req_ch
        self.sdram_cache = sdram_cache
        self.base_addr = base_addr & ADDR_MASK
        self.notify_mbox_ch = notify_mbox_ch
        self.served_reads = 0
        self.served_writes = 0
        self._pending_write_addr: int | None = None
        self._pending_write_offset: int = 0
        self._pending_write_src: tuple[int, int] | None = None

    def _emit_mbox_notify(self, ni: CoreNetworkInterface, req_src_core: int, req_src_ch: int, payload: int):
        if self.notify_mbox_ch is not None:
            m_core, m_ch, m_valid = ni.channel_table[self.notify_mbox_ch % ni.num_ch]
            if m_valid:
                ni.mbox_outbox.append(
                    NocPacket(1, self.server_core_id, self.notify_mbox_ch, m_core, m_ch, payload & WORD_MASK)
                )
                return
        # Fallback: send priority MBOX directly back to requesting core/ch
        ni.mbox_outbox.append(
            NocPacket(1, self.server_core_id, self.req_ch, req_src_core, req_src_ch, payload & WORD_MASK)
        )

    def poll_once(self) -> bool:
        """Process one request from req_ch or one write data word if awaiting write payload."""
        ni = self.cluster.nis[self.server_core_id]
        if self._pending_write_addr is not None:
            if not ni.rx_fifos[self.req_ch]:
                return False
            wdata = ni.rx_fifos[self.req_ch].popleft()
            if hasattr(ni, "_rx_meta") and ni._rx_meta[self.req_ch]:
                ni._rx_meta[self.req_ch].popleft()
            self.sdram_cache.write_data_word(self._pending_write_addr, wdata)
            w_offset = self._pending_write_offset
            w_src = self._pending_write_src or (0, self.req_ch % ni.num_ch)
            self._pending_write_addr = None
            self._pending_write_offset = 0
            self._pending_write_src = None
            self.served_writes += 1
            self._emit_mbox_notify(ni, w_src[0], w_src[1], 0x8000 | (w_offset & 0x3FFF))
            return True

        if not ni.rx_fifos[self.req_ch]:
            return False

        req_word = ni.rx_fifos[self.req_ch].popleft()
        req_src_core, req_src_ch = 0, self.req_ch % ni.num_ch
        if hasattr(ni, "_rx_meta") and ni._rx_meta[self.req_ch]:
            req_src_core, req_src_ch = ni._rx_meta[self.req_ch].popleft()
        op, offset = decode_mem_req(req_word)
        target_addr = (self.base_addr + offset) & ADDR_MASK
        # Route reply via channel_table if configured for req_ch, else back to requester's (src_core, src_ch)
        dst_core, dst_ch, valid = ni.channel_table[self.req_ch % ni.num_ch]
        if not valid:
            dst_core, dst_ch = req_src_core, req_src_ch

        if op == MEM_REQ_OP_READ:
            val, _ = self.sdram_cache.read_data_word(target_addr)
            # Push response word into server's tx_outbox using configured route
            self.cluster.nis[self.server_core_id].tx_outbox.append(
                NocPacket(0, self.server_core_id, self.req_ch, dst_core, dst_ch, val)
            )
            self.served_reads += 1
            self._emit_mbox_notify(ni, req_src_core, req_src_ch, val)
            return True

        elif op == MEM_REQ_OP_WRITE:
            self._pending_write_addr = target_addr
            self._pending_write_offset = offset
            self._pending_write_src = (req_src_core, req_src_ch)
            return True

        return False

class NocCacheClient:
    """Helper for a client core issuing cached SDRAM read/write requests over the NoC."""
    def __init__(self, cluster: NocCluster, client_core_id: int, tx_ch: int, rx_ch: int):
        self.cluster = cluster
        self.client_core_id = client_core_id
        self.tx_ch = tx_ch
        self.rx_ch = rx_ch

    def issue_write(self, addr_offset: int, val: int):
        ni = self.cluster.nis[self.client_core_id]
        ni.send_data(encode_mem_req(MEM_REQ_OP_WRITE, addr_offset), ch=self.tx_ch)
        ni.send_data(val & WORD_MASK, ch=self.tx_ch)

    def issue_read(self, addr_offset: int):
        ni = self.cluster.nis[self.client_core_id]
        ni.send_data(encode_mem_req(MEM_REQ_OP_READ, addr_offset), ch=self.tx_ch)

    def try_recv_read_data(self) -> int | None:
        q = self.cluster.nis[self.client_core_id].rx_fifos[self.rx_ch]
        return q.popleft() if q else None
