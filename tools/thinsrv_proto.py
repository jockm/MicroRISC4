#!/usr/bin/env python3
"""
tools/thinsrv_proto.py - Native Universal Thin Server (ThinServer v1) binary
protocol codec, single-UART framing, and sandboxed mock server peer.

Wire format matches github.com/jockm/ThinServer (`src/proto/constants.rs`,
`src/proto/codec.rs`, `src/core/router.rs`, `src/fs/sandbox.rs`) byte-for-byte.

Single-UART Frame Format (coexists cleanly with 7-bit ASCII local console):
    [0xFE, 0xCA, len_lo, len_hi, <raw ThinServer UDP packet (len bytes)>, chk_lo, chk_hi]
    - len: 12 <= len <= 1036, even (all ThinServer payloads are 16-bit word-aligned)
    - chk: 16-bit word Fletcher-XOR over raw packet words:
           s1 = len, s2 = 0x5A3C
           for each little-endian u16 w in raw_packet:
               s1 = (s1 + w) & 0xFFFF
               s2 = (s2 + s1) & 0xFFFF
           chk = s1 ^ s2
"""

from __future__ import annotations

import os
import struct
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable

# ------------------------------------------------------------------------------
# Native ThinServer v1 Constants (exact match with src/proto/constants.rs)
# ------------------------------------------------------------------------------
THINS_PROTO_VER = 1
THINS_DEFAULT_PORT = 9000
THINS_HEADER_BYTES = 12
THINS_MAX_PAYLOAD_BYTES = 1024
THINS_MAX_NAME_BYTES = 128
THINS_MAX_PATH_BYTES = 256
THINS_MAX_HOST_BYTES = 255
THINS_MAX_TEXT_BYTES = 128
THINS_MAX_TOOLTIP_BYTES = 128
THINS_MAX_ALT_TEXT_BYTES = 128

THINS_LIST_ENTRY_NAME_BYTES = 32
THINS_LIST_ENTRY_BYTES = 40
THINS_MAX_LIST_ENTRIES_PER_MSG = 16

# Header flags
THINS_FLAG_ACK_REQ = 1 << 0
THINS_FLAG_IS_REPLY = 1 << 1
THINS_FLAG_MORE = 1 << 2
THINS_FLAG_EOF = 1 << 3

# Message types
THINS_MSG_SERVER_HELLO = 0x01
THINS_MSG_SERVER_HELLO_RESP = 0x02

THINS_MSG_SESSION_OPEN = 0x10
THINS_MSG_SESSION_OPEN_RESP = 0x11
THINS_MSG_SESSION_CLOSE = 0x12
THINS_MSG_SESSION_PING = 0x13
THINS_MSG_SESSION_PONG = 0x14
THINS_MSG_ACK = 0x15
THINS_MSG_ERROR = 0x16

THINS_MSG_TAB_SET = 0x18
THINS_MSG_TAB_SELECT = 0x19
THINS_MSG_TAB_CLOSE = 0x1A

THINS_MSG_DISPLAY_SET = 0x20
THINS_MSG_ELEM_UPDATE = 0x21
THINS_MSG_ELEM_DELETE = 0x22
THINS_MSG_DISPLAY_CLEAR = 0x23
THINS_MSG_ELEM_UPSERT = 0x24

THINS_MSG_UI_EVT = 0x30

THINS_MSG_FILE_OPEN = 0x40
THINS_MSG_FILE_OPEN_RESP = 0x41
THINS_MSG_FILE_CLOSE = 0x42
THINS_MSG_FILE_STAT = 0x43
THINS_MSG_FILE_STAT_RESP = 0x44
THINS_MSG_FILE_READ = 0x45
THINS_MSG_FILE_READ_RESP = 0x46
THINS_MSG_FILE_WRITE = 0x47
THINS_MSG_FILE_WRITE_RESP = 0x48
THINS_MSG_FILE_LIST = 0x49
THINS_MSG_FILE_LIST_RESP = 0x4A
THINS_MSG_FILE_DELETE = 0x4B
THINS_MSG_FILE_RENAME = 0x4C
THINS_MSG_DIR_CREATE = 0x4D
THINS_MSG_FILE_SETMETA = 0x4E

THINS_MSG_TIME_GET = 0x50
THINS_MSG_TIME_GET_RESP = 0x51

THINS_MSG_NET_OPEN = 0x70
THINS_MSG_NET_OPEN_RESP = 0x71
THINS_MSG_NET_CLOSE = 0x72
THINS_MSG_NET_READ = 0x73
THINS_MSG_NET_READ_RESP = 0x74
THINS_MSG_NET_WRITE = 0x75
THINS_MSG_NET_WRITE_RESP = 0x76

THINS_NET_PROTO_TCP = 1
THINS_NET_PROTO_UDP = 2
THINS_NET_IO_HDR_BYTES = 4
THINS_NET_MAX_IO_BYTES = THINS_MAX_PAYLOAD_BYTES - THINS_NET_IO_HDR_BYTES  # 1020

THINS_MSG_CONSOLE_ATTACH = 0x80
THINS_MSG_CONSOLE_DETACH = 0x81
THINS_MSG_CONSOLE_TX = 0x82
THINS_MSG_CONSOLE_RX = 0x83

# Status codes
THINS_OK = 0
THINS_ERR_BAD_PACKET = 1
THINS_ERR_UNSUPPORTED_VER = 2
THINS_ERR_UNSUPPORTED_MSG = 3
THINS_ERR_UNAPPROVED_IP = 4
THINS_ERR_NO_SESSION = 5
THINS_ERR_SESSION_BUSY = 6
THINS_ERR_QUOTA_EXCEEDED = 7
THINS_ERR_BAD_ID = 8
THINS_ERR_BAD_HANDLE = 9
THINS_ERR_ACCESS_DENIED = 10
THINS_ERR_NOT_FOUND = 11
THINS_ERR_IO_ERROR = 12
THINS_ERR_EXISTS = 13
THINS_ERR_NOT_EMPTY = 14
THINS_ERR_IN_USE = 15
THINS_ERR_WRONG_TYPE = 16

# Capabilities
THINS_CAP_FILE_OPS = 1 << 0
THINS_CAP_TIME = 1 << 1
THINS_CAP_LONG_NAMES = 1 << 2
THINS_CAP_META = 1 << 3
THINS_CAP_HELLO = 1 << 4
THINS_CAP_NET_PROXY = 1 << 5
THINS_CAP_A11Y = THINS_CAP_NET_PROXY  # legacy alias
THINS_CAP_CONSOLE = 1 << 6

# File open/entry/list/mutate flags
THINS_OPEN_READ = 1 << 0
THINS_OPEN_WRITE = 1 << 1
THINS_OPEN_CREATE = 1 << 2
THINS_OPEN_TRUNC = 1 << 3

THINS_ENTRY_FILE = 1
THINS_ENTRY_DIR = 2
THINS_ATTR_READONLY = 1 << 0

THINS_LIST_FLAG_DIRS_ONLY = 1 << 0
THINS_LIST_FLAG_FILES_ONLY = 1 << 1
THINS_LIST_FLAG_LONG_NAMES = 1 << 2
THINS_LIST_RESP_HAS_MORE = 1 << 0

THINS_DELETE_FLAG_DIR = 1 << 0
THINS_RENAME_FLAG_REPLACE = 1 << 0
THINS_DIR_FLAG_PARENTS = 1 << 0
THINS_META_ATTR = 1 << 0
THINS_META_MTIME = 1 << 1

# UI Element types, flags, layout hints, update masks, event types
THINS_TYPE_LABEL = 1
THINS_TYPE_BUTTON = 2
THINS_TYPE_TOGGLE = 3
THINS_TYPE_CHOICE = 4
THINS_TYPE_GAUGE = 5
THINS_TYPE_SLIDER = 6
THINS_TYPE_INPUT = 7
THINS_TYPE_DIVIDER = 8
THINS_TYPE_GROUP = 9
THINS_TYPE_LOG = 10

THINS_ELEM_FLAG_DISABLED = 1 << 0
THINS_ELEM_FLAG_HIDDEN = 1 << 1
THINS_ELEM_FLAG_READONLY = 1 << 2
THINS_ELEM_FLAG_FOCUSED = 1 << 3
THINS_ELEM_FLAG_CHECKED = 1 << 4

THINS_HINT_AUTO = 0
THINS_HINT_NEW_ROW = 1
THINS_HINT_FULL_WIDTH = 2
THINS_HINT_INLINE = 3

THINS_LAYOUT_AUTO = 0
THINS_LAYOUT_COLS = 1
THINS_LAYOUT_ROWS = 2

THINS_ELEM_UPD_TEXT = 1 << 0
THINS_ELEM_UPD_VAL = 1 << 1
THINS_ELEM_UPD_FLAGS = 1 << 2
THINS_ELEM_UPD_AUX = 1 << 3
THINS_ELEM_UPD_TOOLTIP = 1 << 4
THINS_ELEM_UPD_ALT_TEXT = 1 << 5

THINS_EVT_CLICK = 1
THINS_EVT_CHANGE = 2
THINS_EVT_SUBMIT = 3
THINS_EVT_TAB_SELECT = 4
THINS_EVT_WINDOW_CLOSE = 5

# UART Frame constants
UART_FRAME_MAGIC_0 = 0xFE
UART_FRAME_MAGIC_1 = 0xCA
UART_FRAME_CHK_SEED = 0x5A3C
UART_FRAME_MAX_BYTES = THINS_HEADER_BYTES + THINS_MAX_PAYLOAD_BYTES  # 1036


# ------------------------------------------------------------------------------
# Wire Packet & UART Frame Helpers
# ------------------------------------------------------------------------------
def align2(data: bytes) -> bytes:
    return data + b"\x00" if (len(data) & 1) else data


def pack_u32_words(val: int) -> bytes:
    return struct.pack("<HH", val & 0xFFFF, (val >> 16) & 0xFFFF)


def unpack_u32_words(buf: bytes, offset: int) -> tuple[int, int]:
    lo, hi = struct.unpack_from("<HH", buf, offset)
    return ((hi << 16) | lo), offset + 4


def encode_packet(
    msg_type: int,
    flags: int,
    session_id: int,
    seq: int,
    payload: bytes = b"",
    status: int = THINS_OK,
) -> bytes:
    if len(payload) & 1:
        payload = payload + b"\x00"
    hdr = struct.pack(
        "<BBHHHHH",
        THINS_PROTO_VER,
        msg_type & 0xFF,
        flags & 0xFFFF,
        session_id & 0xFFFF,
        seq & 0xFFFF,
        len(payload) & 0xFFFF,
        status & 0xFFFF,
    )
    return hdr + payload


def decode_packet(raw: bytes) -> tuple[dict, bytes]:
    if len(raw) < THINS_HEADER_BYTES:
        raise ValueError(f"ThinServer packet too short: {len(raw)} bytes")
    ver, msg_type, flags, session_id, seq, payload_len, status = struct.unpack_from(
        "<BBHHHHH", raw, 0
    )
    if ver != THINS_PROTO_VER:
        raise ValueError(f"Unsupported ThinServer version {ver}")
    if len(raw) < THINS_HEADER_BYTES + payload_len:
        raise ValueError(
            f"Truncated payload: expected {payload_len}, have {len(raw) - THINS_HEADER_BYTES}"
        )
    return (
        {
            "version": ver,
            "msg_type": msg_type,
            "flags": flags,
            "session_id": session_id,
            "seq": seq,
            "payload_len": payload_len,
            "status": status,
        },
        raw[THINS_HEADER_BYTES : THINS_HEADER_BYTES + payload_len],
    )


def frame_checksum(raw_pkt: bytes) -> int:
    """16-bit word Fletcher-XOR checksum matching os_thinserver.a4."""
    if len(raw_pkt) & 1:
        raw_pkt = raw_pkt + b"\x00"
    s1 = len(raw_pkt) & 0xFFFF
    s2 = UART_FRAME_CHK_SEED
    for (w,) in struct.iter_unpack("<H", raw_pkt):
        s1 = (s1 + w) & 0xFFFF
        s2 = (s2 + s1) & 0xFFFF
    return (s1 ^ s2) & 0xFFFF


def encode_uart_frame(raw_pkt: bytes) -> bytes:
    if len(raw_pkt) & 1:
        raw_pkt = raw_pkt + b"\x00"
    chk = frame_checksum(raw_pkt)
    return (
        bytes([UART_FRAME_MAGIC_0, UART_FRAME_MAGIC_1])
        + struct.pack("<H", len(raw_pkt))
        + raw_pkt
        + struct.pack("<H", chk)
    )


class UartFrameDemuxer:
    """Demultiplexes plain ASCII console bytes and 0xFE 0xCA ThinServer frames."""

    def __init__(
        self,
        on_console_byte: Callable[[int], None] | None = None,
        on_frame: Callable[[bytes], None] | None = None,
    ):
        self.on_console_byte = on_console_byte
        self.on_frame = on_frame
        self._state = 0  # 0=idle, 1=got FE, 2=len_lo, 3=len_hi, 4=body+chk
        self._expected_len = 0
        self._buf = bytearray()
        self.bad_frames = 0

    def feed_byte(self, b: int) -> None:
        b &= 0xFF
        if self._state == 0:
            if b == UART_FRAME_MAGIC_0:
                self._state = 1
            elif self.on_console_byte is not None:
                self.on_console_byte(b)
            return

        if self._state == 1:
            if b == UART_FRAME_MAGIC_1:
                self._state = 2
            else:
                self._state = 0
                if self.on_console_byte is not None:
                    self.on_console_byte(UART_FRAME_MAGIC_0)
                self.feed_byte(b)
            return

        if self._state == 2:
            self._expected_len = b
            self._state = 3
            return

        if self._state == 3:
            self._expected_len |= b << 8
            if (
                self._expected_len < THINS_HEADER_BYTES
                or self._expected_len > UART_FRAME_MAX_BYTES
                or (self._expected_len & 1) != 0
            ):
                self.bad_frames += 1
                self._state = 0
                return
            self._buf.clear()
            self._state = 4
            return

        # State 4: collecting raw_pkt (expected_len) + 2-byte checksum
        self._buf.append(b)
        if len(self._buf) == self._expected_len + 2:
            raw = bytes(self._buf[: self._expected_len])
            got_chk = struct.unpack_from("<H", self._buf, self._expected_len)[0]
            self._state = 0
            if got_chk == frame_checksum(raw):
                if self.on_frame is not None:
                    self.on_frame(raw)
            else:
                self.bad_frames += 1

    def feed(self, data: bytes) -> None:
        for b in data:
            self.feed_byte(b)


# ------------------------------------------------------------------------------
# Sandboxed Mock ThinServer v1 Peer (matches src/core/router.rs & sandbox.rs)
# ------------------------------------------------------------------------------
@dataclass
class _OpenHandle:
    session_id: int
    path: Path
    fh: object
    writable: bool


@dataclass
class _MockNetSocket:
    session_id: int
    proto: int
    host: str
    port: int
    handler: Callable | None
    rx_buf: bytearray = field(default_factory=bytearray)
    udp_queue: list[bytes] = field(default_factory=list)
    eof: bool = False
    would_block_polls: int = 0
    tx_log: bytearray = field(default_factory=bytearray)


@dataclass
class _UiElement:
    elem_id: int
    elem_type: int
    elem_flags: int
    layout_hint: int
    val: int
    aux0: int
    aux1: int
    text: str
    tooltip: str = ""
    alt_text: str = ""


@dataclass
class _SessionState:
    session_id: int
    title: str
    win_w: int = 800
    win_h: int = 600
    active_tab: int = 1
    tabs: dict[int, dict] = field(default_factory=dict)
    console_attached: bool = False
    console_tx_log: bytearray = field(default_factory=bytearray)


class MockThinServer:
    """In-process ThinServer v1 protocol peer backed by a host sandbox directory."""

    def __init__(
        self,
        root_dir: str | Path,
        *,
        server_name: str = "MockThinServer",
        port: int = THINS_DEFAULT_PORT,
        read_only: bool = False,
        fixed_time_secs: int | None = None,
        tz_west: int = 1,
        tz_minutes: int = 480,
        dst: int = 0,
        enable_net_proxy: bool = True,
        max_open_sockets: int = 8,
        net_endpoints: dict[tuple[int, str, int], Callable] | None = None,
    ):
        self.root = Path(root_dir).resolve()
        self.root.mkdir(parents=True, exist_ok=True)
        self.server_name = server_name
        self.port = port
        self.read_only = read_only
        self.fixed_time_secs = fixed_time_secs
        self.tz_west = tz_west
        self.tz_minutes = tz_minutes
        self.dst = dst
        self.enable_net_proxy = enable_net_proxy
        self.max_open_sockets = max_open_sockets
        self.net_endpoints: dict[tuple[int, str, int], Callable] = dict(net_endpoints or {})

        self.sessions: dict[int, _SessionState] = {}
        self.handles: dict[int, _OpenHandle] = {}
        self.net_sockets: dict[int, _MockNetSocket] = {}
        self._next_handle = 1
        self._next_net_handle = 1
        self._next_server_seq = 1
        self.packets_seen: list[tuple[int, int, int]] = []  # (msg_type, sid, seq)

    @property
    def capabilities(self) -> int:
        caps = (
            THINS_CAP_FILE_OPS
            | THINS_CAP_TIME
            | THINS_CAP_LONG_NAMES
            | THINS_CAP_META
            | THINS_CAP_HELLO
            | THINS_CAP_CONSOLE
        )
        if self.enable_net_proxy:
            caps |= THINS_CAP_NET_PROXY
        return caps

    def alloc_server_seq(self) -> int:
        seq = self._next_server_seq
        self._next_server_seq = (self._next_server_seq + 1) & 0xFFFF
        if self._next_server_seq == 0:
            self._next_server_seq = 1
        return seq

    def close_all(self) -> None:
        for h in list(self.handles.values()):
            try:
                h.fh.close()
            except Exception:
                pass
        self.handles.clear()
        self.net_sockets.clear()

    def _resolve_path(self, rel_path: str, allow_missing_leaf: bool) -> Path:
        if (
            not rel_path
            or len(rel_path) > THINS_MAX_PATH_BYTES
            or "\x00" in rel_path
            or rel_path.startswith("/")
            or rel_path.startswith("\\")
        ):
            raise PermissionError(THINS_ERR_ACCESS_DENIED)
        parts = [p for p in rel_path.replace("\\", "/").split("/") if p and p != "."]
        if any(p == ".." for p in parts):
            raise PermissionError(THINS_ERR_ACCESS_DENIED)
        candidate = self.root.joinpath(*parts)
        if candidate.exists():
            canon = candidate.resolve()
            if canon != self.root and self.root not in canon.parents:
                raise PermissionError(THINS_ERR_ACCESS_DENIED)
            return canon
        if allow_missing_leaf:
            parent = candidate.parent
            if parent.exists():
                canon_parent = parent.resolve()
                if canon_parent != self.root and self.root not in canon_parent.parents:
                    raise PermissionError(THINS_ERR_ACCESS_DENIED)
                return canon_parent / candidate.name
        raise FileNotFoundError(THINS_ERR_NOT_FOUND)

    def _resolve_mutating_target(self, rel_path: str) -> Path:
        if self.read_only:
            raise PermissionError(THINS_ERR_ACCESS_DENIED)
        if (
            not rel_path
            or len(rel_path) > THINS_MAX_PATH_BYTES
            or "\x00" in rel_path
            or rel_path in (".", "/")
            or rel_path.startswith("/")
            or rel_path.startswith("\\")
        ):
            raise PermissionError(THINS_ERR_ACCESS_DENIED)
        parts = [p for p in rel_path.replace("\\", "/").split("/") if p and p != "."]
        if not parts or any(p == ".." for p in parts):
            raise PermissionError(THINS_ERR_ACCESS_DENIED)
        target = self.root.joinpath(*parts)
        if target == self.root:
            raise PermissionError(THINS_ERR_ACCESS_DENIED)
        return target

    def _is_path_open(self, target: Path) -> bool:
        tp = target.resolve() if target.exists() else target
        for h in self.handles.values():
            hp = h.path.resolve() if h.path.exists() else h.path
            if hp == tp or tp in hp.parents:
                return True
        return False

    def _reply(
        self,
        msg_type: int,
        sid: int,
        seq: int,
        payload: bytes = b"",
        *,
        status: int = THINS_OK,
        extra_flags: int = 0,
    ) -> bytes:
        return encode_packet(
            msg_type,
            THINS_FLAG_IS_REPLY | extra_flags,
            sid,
            seq,
            payload,
            status=status,
        )

    def _error(self, sid: int, seq: int, status: int) -> bytes:
        return self._reply(THINS_MSG_ERROR, sid, seq, b"", status=status)

    def _read_padded_str(self, payload: bytes, off: int, slen: int) -> tuple[str, int]:
        padded = (slen + 1) & ~1
        if off + padded > len(payload):
            raise ValueError(THINS_ERR_BAD_PACKET)
        text = payload[off : off + slen].decode("utf-8", errors="replace")
        return text, off + padded

    def _decode_element(self, payload: bytes, off: int) -> tuple[_UiElement, int]:
        if off + 18 > len(payload):
            raise ValueError(THINS_ERR_BAD_PACKET)
        elem_id, elem_type, elem_flags, layout_hint, val_lo, val_hi, aux0, aux1, tlen = (
            struct.unpack_from("<HHHHHHHHH", payload, off)
        )
        off += 18
        if elem_id == 0:
            raise ValueError(THINS_ERR_BAD_ID)
        text, off = self._read_padded_str(payload, off, tlen)
        return (
            _UiElement(
                elem_id=elem_id,
                elem_type=elem_type,
                elem_flags=elem_flags,
                layout_hint=layout_hint,
                val=(val_hi << 16) | val_lo,
                aux0=aux0,
                aux1=aux1,
                text=text,
            ),
            off,
        )

    def handle_packet(self, raw: bytes) -> list[bytes]:
        try:
            hdr, payload = decode_packet(raw)
        except ValueError:
            return [self._error(0, 0, THINS_ERR_BAD_PACKET)]

        mtype = hdr["msg_type"]
        sid = hdr["session_id"]
        seq = hdr["seq"]
        self.packets_seen.append((mtype, sid, seq))

        if mtype == THINS_MSG_ACK:
            return []

        if mtype == THINS_MSG_SERVER_HELLO:
            name_b = self.server_name.encode("utf-8")
            pl = struct.pack(
                "<HHHH", THINS_PROTO_VER, self.capabilities, self.port, len(name_b)
            ) + align2(name_b)
            return [self._reply(THINS_MSG_SERVER_HELLO_RESP, 0, seq, pl)]

        if mtype == THINS_MSG_TIME_GET:
            if self.fixed_time_secs is not None:
                secs = self.fixed_time_secs
                millis = 250
            else:
                now = time.time()
                secs = int(now)
                millis = int((now - secs) * 1000) % 1000
            pl = (
                pack_u32_words(secs & 0xFFFFFFFF)
                + struct.pack("<HHHH", millis, self.tz_west, self.tz_minutes, self.dst)
            )
            return [self._reply(THINS_MSG_TIME_GET_RESP, sid, seq, pl)]

        if mtype == THINS_MSG_SESSION_OPEN:
            if sid == 0 or len(payload) < 8:
                return [self._error(sid, seq, THINS_ERR_BAD_PACKET)]
            _sflags, win_w, win_h, tlen = struct.unpack_from("<HHHH", payload, 0)
            try:
                title, _ = self._read_padded_str(payload, 8, tlen)
            except ValueError:
                return [self._error(sid, seq, THINS_ERR_BAD_PACKET)]
            sess = _SessionState(
                session_id=sid,
                title=title,
                win_w=win_w,
                win_h=win_h,
                active_tab=1,
                tabs={1: {"title": "Main", "layout_mode": 0, "layout_arg0": 0, "elements": {}}},
            )
            self.sessions[sid] = sess
            pl = struct.pack("<HHHH", 8, 64, 1, self.capabilities)
            return [self._reply(THINS_MSG_SESSION_OPEN_RESP, sid, seq, pl)]

        # All remaining messages require an active session
        sess = self.sessions.get(sid)
        if sess is None:
            return [self._error(sid, seq, THINS_ERR_NO_SESSION)]

        if mtype == THINS_MSG_SESSION_PING:
            return [self._reply(THINS_MSG_SESSION_PONG, sid, seq)]

        if mtype == THINS_MSG_SESSION_CLOSE:
            for hid in [k for k, v in self.handles.items() if v.session_id == sid]:
                try:
                    self.handles[hid].fh.close()
                except Exception:
                    pass
                del self.handles[hid]
            for nhid in [k for k, v in self.net_sockets.items() if v.session_id == sid]:
                del self.net_sockets[nhid]
            del self.sessions[sid]
            return [self._reply(THINS_MSG_ACK, sid, seq)]

        # --- Console messages (0x80..0x82) ---
        if mtype == THINS_MSG_CONSOLE_ATTACH:
            if len(payload) < 2:
                return [self._error(sid, seq, THINS_ERR_BAD_PACKET)]
            (reset_flag,) = struct.unpack_from("<H", payload, 0)
            sess.console_attached = True
            if reset_flag & 1:
                sess.console_tx_log.clear()
            return [self._reply(THINS_MSG_ACK, sid, seq)]

        if mtype == THINS_MSG_CONSOLE_DETACH:
            sess.console_attached = False
            return [self._reply(THINS_MSG_ACK, sid, seq)]

        if mtype == THINS_MSG_CONSOLE_TX:
            if len(payload) < 4:
                return [self._error(sid, seq, THINS_ERR_BAD_PACKET)]
            dlen, _res = struct.unpack_from("<HH", payload, 0)
            padded = (dlen + 1) & ~1
            if 4 + padded > len(payload):
                return [self._error(sid, seq, THINS_ERR_BAD_PACKET)]
            sess.console_tx_log.extend(payload[4 : 4 + dlen])
            return [self._reply(THINS_MSG_ACK, sid, seq)]

        # --- UI Display-List messages (0x18..0x24) ---
        if mtype == THINS_MSG_TAB_SET:
            if len(payload) < 10:
                return [self._error(sid, seq, THINS_ERR_BAD_PACKET)]
            tab_id, tab_flags, lmode, larg0, tlen = struct.unpack_from("<HHHHH", payload, 0)
            try:
                title, _ = self._read_padded_str(payload, 10, tlen)
            except ValueError:
                return [self._error(sid, seq, THINS_ERR_BAD_PACKET)]
            tab = sess.tabs.setdefault(
                tab_id, {"title": title, "layout_mode": lmode, "layout_arg0": larg0, "elements": {}}
            )
            tab["title"] = title
            tab["layout_mode"] = lmode
            tab["layout_arg0"] = larg0
            if tab_flags & 2:
                tab["elements"].clear()
            if tab_flags & 1:
                sess.active_tab = tab_id
            return [self._reply(THINS_MSG_ACK, sid, seq)]

        if mtype == THINS_MSG_TAB_SELECT:
            if len(payload) < 2:
                return [self._error(sid, seq, THINS_ERR_BAD_PACKET)]
            (tab_id,) = struct.unpack_from("<H", payload, 0)
            sess.active_tab = tab_id
            return [self._reply(THINS_MSG_ACK, sid, seq)]

        if mtype == THINS_MSG_TAB_CLOSE:
            if len(payload) < 2:
                return [self._error(sid, seq, THINS_ERR_BAD_PACKET)]
            (tab_id,) = struct.unpack_from("<H", payload, 0)
            sess.tabs.pop(tab_id, None)
            return [self._reply(THINS_MSG_ACK, sid, seq)]

        if mtype == THINS_MSG_DISPLAY_SET:
            if len(payload) < 8:
                return [self._error(sid, seq, THINS_ERR_BAD_PACKET)]
            tab_id, lmode, larg0, count = struct.unpack_from("<HHHH", payload, 0)
            off = 8
            elems: dict[int, _UiElement] = {}
            try:
                for _ in range(count):
                    el, off = self._decode_element(payload, off)
                    elems[el.elem_id] = el
            except ValueError as exc:
                code = exc.args[0] if exc.args and isinstance(exc.args[0], int) else THINS_ERR_BAD_PACKET
                return [self._error(sid, seq, code)]
            tab = sess.tabs.setdefault(
                tab_id, {"title": f"Tab {tab_id}", "layout_mode": lmode, "layout_arg0": larg0, "elements": {}}
            )
            tab["layout_mode"] = lmode
            tab["layout_arg0"] = larg0
            tab["elements"] = elems
            return [self._reply(THINS_MSG_ACK, sid, seq)]

        if mtype == THINS_MSG_ELEM_UPSERT:
            if len(payload) < 20:
                return [self._error(sid, seq, THINS_ERR_BAD_PACKET)]
            (tab_id,) = struct.unpack_from("<H", payload, 0)
            try:
                el, _ = self._decode_element(payload, 2)
            except ValueError as exc:
                code = exc.args[0] if exc.args and isinstance(exc.args[0], int) else THINS_ERR_BAD_PACKET
                return [self._error(sid, seq, code)]
            tab = sess.tabs.setdefault(
                tab_id, {"title": f"Tab {tab_id}", "layout_mode": 0, "layout_arg0": 0, "elements": {}}
            )
            tab["elements"][el.elem_id] = el
            return [self._reply(THINS_MSG_ACK, sid, seq)]

        if mtype == THINS_MSG_ELEM_UPDATE:
            if len(payload) < 18:
                return [self._error(sid, seq, THINS_ERR_BAD_PACKET)]
            tab_id, elem_id, mask, val_lo, val_hi, aux0, aux1, eflags, tlen = struct.unpack_from(
                "<HHHHHHHHH", payload, 0
            )
            tab = sess.tabs.get(tab_id)
            if tab is None or elem_id not in tab["elements"]:
                return [self._error(sid, seq, THINS_ERR_BAD_ID)]
            el = tab["elements"][elem_id]
            if tlen > THINS_MAX_TEXT_BYTES:
                return [self._error(sid, seq, THINS_ERR_BAD_PACKET)]
            off = 18
            try:
                text, off = self._read_padded_str(payload, off, tlen)
            except ValueError:
                return [self._error(sid, seq, THINS_ERR_BAD_PACKET)]
            if mask & THINS_ELEM_UPD_TEXT:
                el.text = text
            if mask & THINS_ELEM_UPD_VAL:
                el.val = (val_hi << 16) | val_lo
            if mask & THINS_ELEM_UPD_FLAGS:
                el.elem_flags = eflags
            if mask & THINS_ELEM_UPD_AUX:
                el.aux0 = aux0
                el.aux1 = aux1
            return [self._reply(THINS_MSG_ACK, sid, seq)]

        if mtype == THINS_MSG_ELEM_DELETE:
            if len(payload) < 4:
                return [self._error(sid, seq, THINS_ERR_BAD_PACKET)]
            tab_id, count = struct.unpack_from("<HH", payload, 0)
            tab = sess.tabs.get(tab_id)
            if tab is not None:
                for i in range(count):
                    if 4 + 2 * i + 2 <= len(payload):
                        (eid,) = struct.unpack_from("<H", payload, 4 + 2 * i)
                        tab["elements"].pop(eid, None)
            return [self._reply(THINS_MSG_ACK, sid, seq)]

        if mtype == THINS_MSG_DISPLAY_CLEAR:
            if len(payload) < 2:
                return [self._error(sid, seq, THINS_ERR_BAD_PACKET)]
            (tab_id,) = struct.unpack_from("<H", payload, 0)
            tab = sess.tabs.get(tab_id)
            if tab is not None:
                tab["elements"].clear()
            return [self._reply(THINS_MSG_ACK, sid, seq)]

        # --- File Operations (0x40..0x4E) ---
        if mtype == THINS_MSG_FILE_OPEN:
            if len(payload) < 4:
                return [self._error(sid, seq, THINS_ERR_BAD_PACKET)]
            open_flags, plen = struct.unpack_from("<HH", payload, 0)
            try:
                rel, _ = self._read_padded_str(payload, 4, plen)
                want_read = bool(open_flags & THINS_OPEN_READ) or open_flags == 0
                want_write = bool(open_flags & THINS_OPEN_WRITE)
                want_create = bool(open_flags & THINS_OPEN_CREATE)
                want_trunc = bool(open_flags & THINS_OPEN_TRUNC)
                if (want_write or want_create or want_trunc) and self.read_only:
                    return [self._error(sid, seq, THINS_ERR_ACCESS_DENIED)]
                target = self._resolve_path(rel, want_create)
                if target.exists() and target.is_dir():
                    return [self._error(sid, seq, THINS_ERR_ACCESS_DENIED)]
                flags = 0
                if want_read and want_write:
                    flags |= os.O_RDWR
                elif want_write:
                    flags |= os.O_WRONLY
                else:
                    flags |= os.O_RDONLY
                if want_create:
                    flags |= os.O_CREAT
                if want_trunc:
                    flags |= os.O_TRUNC
                fd_os = os.open(str(target), flags, 0o644)
                fh = os.fdopen(fd_os, "r+b" if (want_read and want_write) else ("wb" if want_write else "rb"))
                size = target.stat().st_size & 0xFFFFFFFF
                handle = self._next_handle
                self._next_handle = (self._next_handle % 65534) + 1
                self.handles[handle] = _OpenHandle(sid, target, fh, want_write)
                pl = struct.pack("<HH", handle, 0) + pack_u32_words(size)
                return [self._reply(THINS_MSG_FILE_OPEN_RESP, sid, seq, pl)]
            except PermissionError:
                return [self._error(sid, seq, THINS_ERR_ACCESS_DENIED)]
            except FileNotFoundError:
                return [self._error(sid, seq, THINS_ERR_NOT_FOUND)]
            except OSError:
                return [self._error(sid, seq, THINS_ERR_IO_ERROR)]

        if mtype == THINS_MSG_FILE_CLOSE:
            if len(payload) < 2:
                return [self._error(sid, seq, THINS_ERR_BAD_PACKET)]
            (handle,) = struct.unpack_from("<H", payload, 0)
            entry = self.handles.get(handle)
            if entry is None or entry.session_id != sid:
                return [self._error(sid, seq, THINS_ERR_BAD_HANDLE)]
            try:
                entry.fh.close()
            except Exception:
                pass
            del self.handles[handle]
            return [self._reply(THINS_MSG_ACK, sid, seq)]

        if mtype == THINS_MSG_FILE_STAT:
            if len(payload) < 2:
                return [self._error(sid, seq, THINS_ERR_BAD_PACKET)]
            (plen,) = struct.unpack_from("<H", payload, 0)
            try:
                rel, _ = self._read_padded_str(payload, 2, plen)
                target = self._resolve_path(rel, False)
                st = target.stat()
                etype = THINS_ENTRY_DIR if target.is_dir() else THINS_ENTRY_FILE
                attr = THINS_ATTR_READONLY if self.read_only else 0
                sz = 0 if etype == THINS_ENTRY_DIR else (st.st_size & 0xFFFFFFFF)
                mtime = int(st.st_mtime) & 0xFFFFFFFF
                pl = struct.pack("<HH", etype, attr) + pack_u32_words(sz) + pack_u32_words(mtime)
                return [self._reply(THINS_MSG_FILE_STAT_RESP, sid, seq, pl)]
            except PermissionError:
                return [self._error(sid, seq, THINS_ERR_ACCESS_DENIED)]
            except FileNotFoundError:
                return [self._error(sid, seq, THINS_ERR_NOT_FOUND)]
            except OSError:
                return [self._error(sid, seq, THINS_ERR_IO_ERROR)]

        if mtype == THINS_MSG_FILE_READ:
            if len(payload) < 8:
                return [self._error(sid, seq, THINS_ERR_BAD_PACKET)]
            handle, req_len = struct.unpack_from("<HH", payload, 0)
            offset, _ = unpack_u32_words(payload, 4)
            entry = self.handles.get(handle)
            if entry is None or entry.session_id != sid:
                return [self._error(sid, seq, THINS_ERR_BAD_HANDLE)]
            cap = min(req_len, THINS_MAX_PAYLOAD_BYTES - 16)
            try:
                entry.fh.seek(offset)
                data = entry.fh.read(cap)
            except OSError:
                return [self._error(sid, seq, THINS_ERR_IO_ERROR)]
            eof_flag = THINS_FLAG_EOF if len(data) < cap else 0
            pl = struct.pack("<HH", handle, len(data)) + pack_u32_words(offset) + align2(data)
            return [
                self._reply(
                    THINS_MSG_FILE_READ_RESP, sid, seq, pl, extra_flags=eof_flag
                )
            ]

        if mtype == THINS_MSG_FILE_WRITE:
            if len(payload) < 8:
                return [self._error(sid, seq, THINS_ERR_BAD_PACKET)]
            handle, dlen = struct.unpack_from("<HH", payload, 0)
            offset, _ = unpack_u32_words(payload, 4)
            padded = (dlen + 1) & ~1
            if 8 + padded > len(payload):
                return [self._error(sid, seq, THINS_ERR_BAD_PACKET)]
            entry = self.handles.get(handle)
            if entry is None or entry.session_id != sid:
                return [self._error(sid, seq, THINS_ERR_BAD_HANDLE)]
            if not entry.writable or self.read_only:
                return [self._error(sid, seq, THINS_ERR_ACCESS_DENIED)]
            data = payload[8 : 8 + dlen]
            try:
                entry.fh.seek(offset)
                written = entry.fh.write(data)
                entry.fh.flush()
            except OSError:
                return [self._error(sid, seq, THINS_ERR_IO_ERROR)]
            pl = struct.pack("<HH", handle, written) + pack_u32_words(offset)
            return [self._reply(THINS_MSG_FILE_WRITE_RESP, sid, seq, pl)]

        if mtype == THINS_MSG_FILE_LIST:
            if len(payload) < 8:
                return [self._error(sid, seq, THINS_ERR_BAD_PACKET)]
            start_idx, max_entries, list_flags, plen = struct.unpack_from("<HHHH", payload, 0)
            try:
                rel, _ = self._read_padded_str(payload, 8, plen)
                dpath = self._resolve_path(rel, False)
                if not dpath.is_dir():
                    return [self._error(sid, seq, THINS_ERR_ACCESS_DENIED)]
                items: list[tuple[str, int, int]] = []
                dirs_only = bool(list_flags & THINS_LIST_FLAG_DIRS_ONLY)
                files_only = bool(list_flags & THINS_LIST_FLAG_FILES_ONLY)
                long_mode = bool(list_flags & THINS_LIST_FLAG_LONG_NAMES)
                for p in dpath.iterdir():
                    if p.is_dir():
                        et, sz = THINS_ENTRY_DIR, 0
                    elif p.is_file():
                        et, sz = THINS_ENTRY_FILE, p.stat().st_size & 0xFFFFFFFF
                    else:
                        continue
                    if dirs_only and et != THINS_ENTRY_DIR:
                        continue
                    if files_only and et != THINS_ENTRY_FILE:
                        continue
                    items.append((p.name, et, sz))
                items.sort(key=lambda x: x[0])

                max_by_pl = THINS_MAX_PAYLOAD_BYTES - 6
                req_cap = len(items) if max_entries == 0 else max_entries
                if not long_mode:
                    req_cap = min(req_cap, THINS_MAX_LIST_ENTRIES_PER_MSG, max_by_pl // THINS_LIST_ENTRY_BYTES)

                out = bytearray()
                written = 0
                idx = start_idx
                attr = THINS_ATTR_READONLY if self.read_only else 0
                while idx < len(items) and written < req_cap:
                    name, et, sz = items[idx]
                    nb = name.encode("utf-8")
                    if long_mode:
                        padded_len = (len(nb) + 1) & ~1
                        if len(out) + 10 + padded_len > max_by_pl:
                            break
                        out.extend(struct.pack("<HH", et, attr))
                        out.extend(pack_u32_words(sz))
                        out.extend(struct.pack("<H", len(nb)))
                        out.extend(align2(nb))
                    else:
                        if len(out) + THINS_LIST_ENTRY_BYTES > max_by_pl:
                            break
                        out.extend(struct.pack("<HH", et, attr))
                        out.extend(pack_u32_words(sz))
                        nb32 = nb[:THINS_LIST_ENTRY_NAME_BYTES].ljust(THINS_LIST_ENTRY_NAME_BYTES, b"\x00")
                        out.extend(nb32)
                    written += 1
                    idx += 1
                has_more = THINS_LIST_RESP_HAS_MORE if idx < len(items) else 0
                pl = struct.pack("<HHH", idx & 0xFFFF, written, has_more) + bytes(out)
                return [self._reply(THINS_MSG_FILE_LIST_RESP, sid, seq, pl)]
            except PermissionError:
                return [self._error(sid, seq, THINS_ERR_ACCESS_DENIED)]
            except FileNotFoundError:
                return [self._error(sid, seq, THINS_ERR_NOT_FOUND)]
            except OSError:
                return [self._error(sid, seq, THINS_ERR_IO_ERROR)]

        if mtype == THINS_MSG_FILE_DELETE:
            if len(payload) < 4:
                return [self._error(sid, seq, THINS_ERR_BAD_PACKET)]
            dflags, plen = struct.unpack_from("<HH", payload, 0)
            try:
                rel, _ = self._read_padded_str(payload, 4, plen)
                target = self._resolve_mutating_target(rel)
                if not target.exists():
                    return [self._error(sid, seq, THINS_ERR_NOT_FOUND)]
                if self._is_path_open(target):
                    return [self._error(sid, seq, THINS_ERR_IN_USE)]
                if dflags & THINS_DELETE_FLAG_DIR:
                    if not target.is_dir():
                        return [self._error(sid, seq, THINS_ERR_WRONG_TYPE)]
                    if any(target.iterdir()):
                        return [self._error(sid, seq, THINS_ERR_NOT_EMPTY)]
                    target.rmdir()
                else:
                    if target.is_dir():
                        return [self._error(sid, seq, THINS_ERR_WRONG_TYPE)]
                    target.unlink()
                return [self._reply(THINS_MSG_ACK, sid, seq)]
            except PermissionError:
                return [self._error(sid, seq, THINS_ERR_ACCESS_DENIED)]
            except OSError:
                return [self._error(sid, seq, THINS_ERR_IO_ERROR)]

        if mtype == THINS_MSG_FILE_RENAME:
            if len(payload) < 8:
                return [self._error(sid, seq, THINS_ERR_BAD_PACKET)]
            rflags, flen, tlen, _res = struct.unpack_from("<HHHH", payload, 0)
            try:
                from_rel, off = self._read_padded_str(payload, 8, flen)
                to_rel, _ = self._read_padded_str(payload, off, tlen)
                fp = self._resolve_mutating_target(from_rel)
                tp = self._resolve_mutating_target(to_rel)
                if not fp.exists():
                    return [self._error(sid, seq, THINS_ERR_NOT_FOUND)]
                if self._is_path_open(fp):
                    return [self._error(sid, seq, THINS_ERR_IN_USE)]
                if tp.exists():
                    if not (rflags & THINS_RENAME_FLAG_REPLACE) or tp.is_dir():
                        return [self._error(sid, seq, THINS_ERR_EXISTS)]
                    tp.unlink()
                fp.rename(tp)
                return [self._reply(THINS_MSG_ACK, sid, seq)]
            except PermissionError:
                return [self._error(sid, seq, THINS_ERR_ACCESS_DENIED)]
            except OSError:
                return [self._error(sid, seq, THINS_ERR_IO_ERROR)]

        if mtype == THINS_MSG_DIR_CREATE:
            if len(payload) < 4:
                return [self._error(sid, seq, THINS_ERR_BAD_PACKET)]
            dflags, plen = struct.unpack_from("<HH", payload, 0)
            try:
                rel, _ = self._read_padded_str(payload, 4, plen)
                target = self._resolve_mutating_target(rel)
                if target.exists():
                    if not target.is_dir():
                        return [self._error(sid, seq, THINS_ERR_WRONG_TYPE)]
                    if dflags & THINS_DIR_FLAG_PARENTS:
                        return [self._reply(THINS_MSG_ACK, sid, seq)]
                    return [self._error(sid, seq, THINS_ERR_EXISTS)]
                if dflags & THINS_DIR_FLAG_PARENTS:
                    target.mkdir(parents=True, exist_ok=True)
                else:
                    if not target.parent.exists():
                        return [self._error(sid, seq, THINS_ERR_NOT_FOUND)]
                    target.mkdir()
                return [self._reply(THINS_MSG_ACK, sid, seq)]
            except PermissionError:
                return [self._error(sid, seq, THINS_ERR_ACCESS_DENIED)]
            except OSError:
                return [self._error(sid, seq, THINS_ERR_IO_ERROR)]

        if mtype == THINS_MSG_FILE_SETMETA:
            return [self._reply(THINS_MSG_ACK, sid, seq)]

        # --- Network Proxy Operations (0x70..0x76) ---
        if mtype == THINS_MSG_NET_OPEN:
            if not self.enable_net_proxy:
                return [self._error(sid, seq, THINS_ERR_UNSUPPORTED_MSG)]
            if len(payload) < 8:
                return [self._error(sid, seq, THINS_ERR_BAD_PACKET)]
            proto, remote_port, net_flags, host_len = struct.unpack_from("<HHHH", payload, 0)
            if (
                net_flags != 0
                or remote_port == 0
                or host_len == 0
                or host_len > THINS_MAX_HOST_BYTES
                or proto not in (THINS_NET_PROTO_TCP, THINS_NET_PROTO_UDP)
            ):
                return [self._error(sid, seq, THINS_ERR_BAD_PACKET)]
            try:
                host, _ = self._read_padded_str(payload, 8, host_len)
            except ValueError:
                return [self._error(sid, seq, THINS_ERR_BAD_PACKET)]
            if "\x00" in host:
                return [self._error(sid, seq, THINS_ERR_BAD_PACKET)]
            open_cnt = sum(1 for s in self.net_sockets.values() if s.session_id == sid)
            if open_cnt >= self.max_open_sockets:
                return [self._error(sid, seq, THINS_ERR_QUOTA_EXCEEDED)]
            handler = self.net_endpoints.get((proto, host, remote_port))
            if handler is None:
                return [self._error(sid, seq, THINS_ERR_NOT_FOUND)]
            handle = self._next_net_handle
            self._next_net_handle = (self._next_net_handle % 65534) + 1
            self.net_sockets[handle] = _MockNetSocket(
                session_id=sid,
                proto=proto,
                host=host,
                port=remote_port,
                handler=handler,
            )
            pl = struct.pack("<HH", handle, 0)
            return [self._reply(THINS_MSG_NET_OPEN_RESP, sid, seq, pl)]

        if mtype == THINS_MSG_NET_CLOSE:
            if not self.enable_net_proxy:
                return [self._error(sid, seq, THINS_ERR_UNSUPPORTED_MSG)]
            if len(payload) < 2:
                return [self._error(sid, seq, THINS_ERR_BAD_PACKET)]
            (handle,) = struct.unpack_from("<H", payload, 0)
            sock = self.net_sockets.get(handle)
            if sock is None or sock.session_id != sid:
                return [self._error(sid, seq, THINS_ERR_BAD_HANDLE)]
            del self.net_sockets[handle]
            return [self._reply(THINS_MSG_ACK, sid, seq)]

        if mtype == THINS_MSG_NET_WRITE:
            if not self.enable_net_proxy:
                return [self._error(sid, seq, THINS_ERR_UNSUPPORTED_MSG)]
            if len(payload) < 4:
                return [self._error(sid, seq, THINS_ERR_BAD_PACKET)]
            handle, dlen = struct.unpack_from("<HH", payload, 0)
            if dlen > THINS_NET_MAX_IO_BYTES:
                return [self._error(sid, seq, THINS_ERR_BAD_PACKET)]
            padded = (dlen + 1) & ~1
            if 4 + padded > len(payload):
                return [self._error(sid, seq, THINS_ERR_BAD_PACKET)]
            sock = self.net_sockets.get(handle)
            if sock is None or sock.session_id != sid:
                return [self._error(sid, seq, THINS_ERR_BAD_HANDLE)]
            data = payload[4 : 4 + dlen]
            sock.tx_log.extend(data)
            if sock.handler is not None and dlen > 0:
                res = sock.handler(sock, data)
                if isinstance(res, tuple):
                    resp_bytes, set_eof = res
                    if resp_bytes:
                        if sock.proto == THINS_NET_PROTO_UDP:
                            sock.udp_queue.append(resp_bytes)
                        else:
                            sock.rx_buf.extend(resp_bytes)
                    if set_eof:
                        sock.eof = True
                elif isinstance(res, (bytes, bytearray)) and res:
                    if sock.proto == THINS_NET_PROTO_UDP:
                        sock.udp_queue.append(bytes(res))
                    else:
                        sock.rx_buf.extend(res)
            pl = struct.pack("<HH", handle, dlen)
            return [self._reply(THINS_MSG_NET_WRITE_RESP, sid, seq, pl)]

        if mtype == THINS_MSG_NET_READ:
            if not self.enable_net_proxy:
                return [self._error(sid, seq, THINS_ERR_UNSUPPORTED_MSG)]
            if len(payload) < 4:
                return [self._error(sid, seq, THINS_ERR_BAD_PACKET)]
            handle, max_bytes = struct.unpack_from("<HH", payload, 0)
            sock = self.net_sockets.get(handle)
            if sock is None or sock.session_id != sid:
                return [self._error(sid, seq, THINS_ERR_BAD_HANDLE)]
            cap = min(max_bytes, THINS_NET_MAX_IO_BYTES)
            if cap == 0:
                pl = struct.pack("<HH", handle, 0)
                return [self._reply(THINS_MSG_NET_READ_RESP, sid, seq, pl)]
            if sock.would_block_polls > 0:
                sock.would_block_polls -= 1
                pl = struct.pack("<HH", handle, 0)
                return [self._reply(THINS_MSG_NET_READ_RESP, sid, seq, pl)]
            if sock.proto == THINS_NET_PROTO_UDP:
                if sock.udp_queue:
                    chunk = sock.udp_queue.pop(0)[:cap]
                else:
                    chunk = b""
                pl = struct.pack("<HH", handle, len(chunk)) + align2(chunk)
                return [self._reply(THINS_MSG_NET_READ_RESP, sid, seq, pl)]
            else:
                if sock.rx_buf:
                    chunk = bytes(sock.rx_buf[:cap])
                    del sock.rx_buf[:cap]
                    pl = struct.pack("<HH", handle, len(chunk)) + align2(chunk)
                    return [self._reply(THINS_MSG_NET_READ_RESP, sid, seq, pl)]
                if sock.eof:
                    pl = struct.pack("<HH", handle, 0)
                    return [
                        self._reply(
                            THINS_MSG_NET_READ_RESP,
                            sid,
                            seq,
                            pl,
                            extra_flags=THINS_FLAG_EOF,
                        )
                    ]
                pl = struct.pack("<HH", handle, 0)
                return [self._reply(THINS_MSG_NET_READ_RESP, sid, seq, pl)]

        return [self._error(sid, seq, THINS_ERR_UNSUPPORTED_MSG)]

    def make_console_rx_packet(self, sid: int, data: bytes) -> bytes:
        pl = struct.pack("<HH", len(data), 0) + align2(data)
        return encode_packet(
            THINS_MSG_CONSOLE_RX,
            THINS_FLAG_ACK_REQ,
            sid,
            self.alloc_server_seq(),
            pl,
        )

    def make_ui_event_packet(
        self,
        sid: int,
        tab_id: int,
        elem_id: int,
        evt_type: int,
        val: int = 0,
        text: str = "",
    ) -> bytes:
        tb = text.encode("utf-8")
        pl = (
            struct.pack("<HHH", tab_id, elem_id, evt_type)
            + pack_u32_words(val)
            + struct.pack("<H", len(tb))
            + align2(tb)
        )
        return encode_packet(
            THINS_MSG_UI_EVT,
            THINS_FLAG_ACK_REQ,
            sid,
            self.alloc_server_seq(),
            pl,
        )
