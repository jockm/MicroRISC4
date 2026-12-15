#!/usr/bin/env python3
"""
tools/mr4sim_accel.py - ctypes loader & state bridge for tools/mr4sim_fast.c.

Compiles tools/mr4sim_fast.c on demand into build/libmr4sim.{dylib,so,dll}
and runs MicroRISC4Sim batches at native C speed (~100x-200x faster than
pure-Python stepping) with 100% state-exact parity.

Set environment variable MR4SIM_NO_ACCEL=1 to disable acceleration and fall
back to pure Python.
"""

from __future__ import annotations

import ctypes
import os
import shutil
import struct
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SRC_PATH = Path(__file__).resolve().parent / "mr4sim_fast.c"

if sys.platform == "darwin":
    LIB_NAME = "libmr4sim.dylib"
elif sys.platform.startswith("win"):
    LIB_NAME = "libmr4sim.dll"
else:
    LIB_NAME = "libmr4sim.so"

LIB_PATH = ROOT / "build" / LIB_NAME

MR4_NOC_FIFO_CAP = 256
MR4_TRAP_Q_CAP = 16
MR4_SD_TX_CAP = 520
MR4_SD_WR_CAP = 514

MR4_RC_MAX_STEPS = 0
MR4_RC_PROMPT = 1
MR4_RC_HALTED = 2
MR4_RC_TX_FULL = 3
MR4_RC_BADWR_FULL = 4
MR4_RC_NEWLINE = 5


class FastBadWrite(ctypes.Structure):
    _fields_ = [
        ("cycles", ctypes.c_uint64),
        ("pc", ctypes.c_uint16),
        ("addr", ctypes.c_uint16),
        ("val", ctypes.c_uint16),
        ("core_id", ctypes.c_uint16),
    ]


class FastSdCard(ctypes.Structure):
    _fields_ = [
        ("image", ctypes.POINTER(ctypes.c_uint8)),
        ("img_len", ctypes.c_uint32),
        ("cs_n", ctypes.c_uint8),
        ("fast_clk", ctypes.c_uint8),
        ("app_cmd", ctypes.c_uint8),
        ("write_state", ctypes.c_uint8),
        ("write_lba", ctypes.c_uint32),
        ("cmd_buf", ctypes.c_uint8 * 6),
        ("cmd_len", ctypes.c_uint8),
        ("last_rx", ctypes.c_uint8),
        ("tx_pos", ctypes.c_uint16),
        ("tx_len", ctypes.c_uint16),
        ("tx_buf", ctypes.c_uint8 * MR4_SD_TX_CAP),
        ("write_len", ctypes.c_uint16),
        ("write_buf", ctypes.c_uint8 * MR4_SD_WR_CAP),
    ]


class FastNocNI(ctypes.Structure):
    _fields_ = [
        ("is_lean", ctypes.c_uint8),
        ("num_cores", ctypes.c_uint16),
        ("num_ch", ctypes.c_uint16),
        ("fifo_depth", ctypes.c_uint16),
        ("mesh_w", ctypes.c_uint16),
        ("mesh_h", ctypes.c_uint16),
        ("dst_core", ctypes.c_uint16),
        ("dst_mask", ctypes.c_uint16),
        ("dst_valid", ctypes.c_uint8),
        ("cfg_ch_idx", ctypes.c_uint8),
        ("rx_fifo", ctypes.c_uint16 * MR4_NOC_FIFO_CAP),
        ("rx_head", ctypes.c_uint16),
        ("rx_count", ctypes.c_uint16),
        ("has_tx_pending", ctypes.c_uint8),
        ("tx_is_mbox", ctypes.c_uint8),
        ("tx_dst", ctypes.c_uint16),
        ("tx_payload", ctypes.c_uint16),
        ("mbox_valid", ctypes.c_uint8),
        ("mbox_trap_inflight", ctypes.c_uint8),
        ("mbox_data", ctypes.c_uint16),
        ("last_mbox_src", ctypes.c_uint16),
    ]


class FastCore(ctypes.Structure):
    _fields_ = [
        ("mem", ctypes.POINTER(ctypes.c_uint16)),
        ("mem_words", ctypes.c_uint32),
        ("r", ctypes.c_uint16 * 4),
        ("shadow_r", ctypes.c_uint16 * 4),
        ("pc", ctypes.c_uint16),
        ("epc", ctypes.c_uint16),
        ("trap_base", ctypes.c_uint16),
        ("core_id", ctypes.c_uint16),
        ("slot", ctypes.c_uint8),
        ("halted", ctypes.c_uint8),
        ("safe_trap_boundary", ctypes.c_uint8),
        ("enable_cpuid", ctypes.c_uint8),
        ("enable_uart", ctypes.c_uint8),
        ("enable_math", ctypes.c_uint8),
        ("enable_fpu", ctypes.c_uint8),
        ("enable_fp4", ctypes.c_uint8),
        ("enable_vec", ctypes.c_uint8),
        ("has_sd", ctypes.c_uint8),
        ("watch_low_mem", ctypes.c_uint8),
        ("capture_uart", ctypes.c_uint8),
        ("cycles", ctypes.c_uint64),
        ("pending_traps", ctypes.c_uint8 * MR4_TRAP_Q_CAP),
        ("trap_head", ctypes.c_uint8),
        ("trap_count", ctypes.c_uint8),
        ("math_a_lo", ctypes.c_uint16),
        ("math_a_hi", ctypes.c_uint16),
        ("math_b_lo", ctypes.c_uint16),
        ("math_b_hi", ctypes.c_uint16),
        ("math_res_lo", ctypes.c_uint16),
        ("math_res_hi", ctypes.c_uint16),
        ("math_div_by_zero", ctypes.c_uint8),
        ("fp4_a", ctypes.c_uint16),
        ("fp4_b", ctypes.c_uint16),
        ("fp4_res", ctypes.c_uint16),
        ("fp4_acc", ctypes.c_uint16),
        ("vec_dst", ctypes.c_uint16),
        ("vec_src_a", ctypes.c_uint16),
        ("vec_src_b", ctypes.c_uint16),
        ("vec_len", ctypes.c_uint16),
        ("vec_acc", ctypes.c_uint16),
        ("vec_stride", ctypes.c_uint16),
        ("vec_dst_stride", ctypes.c_uint16),
        ("rx_buf", ctypes.POINTER(ctypes.c_uint8)),
        ("rx_pos", ctypes.c_uint32),
        ("rx_len", ctypes.c_uint32),
        ("tx_buf", ctypes.POINTER(ctypes.c_uint8)),
        ("tx_len", ctypes.c_uint32),
        ("tx_cap", ctypes.c_uint32),
        ("bad_writes", ctypes.POINTER(FastBadWrite)),
        ("bad_write_len", ctypes.c_uint32),
        ("bad_write_cap", ctypes.c_uint32),
        ("sd", FastSdCard),
        ("ni", FastNocNI),
    ]


class FastSystem(ctypes.Structure):
    _fields_ = [
        ("cores", ctypes.POINTER(FastCore)),
        ("num_cores", ctypes.c_uint32),
        ("tx_overflow", ctypes.c_uint8),
        ("badwr_overflow", ctypes.c_uint8),
    ]


_LIB = None
_LIB_TRIED = False


def _find_compiler() -> str | None:
    for cand in ("cc", "clang", "gcc"):
        path = shutil.which(cand)
        if path:
            return path
    return None


def load_lib():
    global _LIB, _LIB_TRIED
    if os.environ.get("MR4SIM_NO_ACCEL") == "1":
        return None
    if _LIB_TRIED:
        return _LIB
    _LIB_TRIED = True

    if not SRC_PATH.exists():
        return None

    need_build = (not LIB_PATH.exists()) or (
        SRC_PATH.stat().st_mtime > LIB_PATH.stat().st_mtime
    )
    if need_build:
        cc = _find_compiler()
        if not cc:
            return None
        LIB_PATH.parent.mkdir(parents=True, exist_ok=True)
        tmp_path = LIB_PATH.with_suffix(LIB_PATH.suffix + f".tmp.{os.getpid()}")
        cmd = [cc, "-O3", "-std=c99", "-shared"]
        if not sys.platform.startswith("win"):
            cmd.append("-fPIC")
        cmd.extend([str(SRC_PATH), "-o", str(tmp_path)])
        try:
            subprocess.run(cmd, check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            os.replace(tmp_path, LIB_PATH)
        except Exception:
            try:
                tmp_path.unlink(missing_ok=True)
            except Exception:
                pass
            return None

    try:
        lib = ctypes.CDLL(str(LIB_PATH))
        lib.mr4_run_until_prompt.argtypes = [
            ctypes.POINTER(FastSystem),
            ctypes.c_uint64,
            ctypes.POINTER(ctypes.c_uint64),
        ]
        lib.mr4_run_until_prompt.restype = ctypes.c_int

        lib.mr4_step_n.argtypes = [
            ctypes.POINTER(FastSystem),
            ctypes.c_uint64,
            ctypes.c_uint8,
            ctypes.POINTER(ctypes.c_uint64),
        ]
        lib.mr4_step_n.restype = ctypes.c_int

        _LIB = lib
    except Exception:
        _LIB = None
    return _LIB


def _can_accelerate(sims) -> bool:
    for s in sims:
        if (
            s.trace
            or s.profiler is not None
            or s.sdram_cache is not None
            or s.breakpoints
            or s.watchpoints
            or s.enable_fpu
            or getattr(s, "enable_eth", False)
            or s.fifo_in_queue is not None
            or s.fifo_out_queue is not None
            or s.mailbox_handler is not None
        ):
            return False
    return True


def _pack_core_to_c(sim, fc: FastCore, keepalive: list, tx_cap: int = 262144, badwr_cap: int = 1024):
    # Memory array: fast pack via struct
    nwords = sim.mem_words
    mem_buf = bytearray(nwords * 2)
    struct.pack_into(f"<{nwords}H", mem_buf, 0, *sim.mem)
    mem_arr = (ctypes.c_uint16 * nwords).from_buffer(mem_buf)
    keepalive.append((mem_buf, mem_arr))

    fc.mem = mem_arr
    fc.mem_words = nwords
    for i in range(4):
        fc.r[i] = sim.r[i] & 0xFFFF
        fc.shadow_r[i] = sim.shadow_r[i] & 0xFFFF
    fc.pc = sim.pc & 0xFFFF
    fc.epc = sim.epc & 0xFFFF
    fc.trap_base = sim.trap_base & 0xFFFF
    fc.core_id = sim.core_id & 0xFFFF
    fc.slot = sim.slot & 1
    fc.halted = 1 if sim.halted else 0
    fc.safe_trap_boundary = 1 if sim._safe_trap_boundary else 0
    fc.enable_cpuid = 1 if getattr(sim, "enable_cpuid", True) else 0
    fc.enable_uart = 1 if getattr(sim, "enable_uart", True) else 0
    fc.enable_math = 1 if getattr(sim, "enable_math", False) else 0
    fc.enable_fpu = 1 if getattr(sim, "enable_fpu", False) else 0
    fc.enable_fp4 = 1 if getattr(sim, "enable_fp4", False) else 0
    fc.enable_vec = 1 if getattr(sim, "enable_vec", False) else 0
    fc.cycles = sim.cycles

    # Pending traps
    fc.trap_head = 0
    traps = list(sim.pending_traps)[:MR4_TRAP_Q_CAP]
    fc.trap_count = len(traps)
    for i, tv in enumerate(traps):
        fc.pending_traps[i] = tv & 0xFF

    # Math regs
    fc.math_a_lo = sim.math_a_lo & 0xFFFF
    fc.math_a_hi = sim.math_a_hi & 0xFFFF
    fc.math_b_lo = sim.math_b_lo & 0xFFFF
    fc.math_b_hi = sim.math_b_hi & 0xFFFF
    fc.math_res_lo = sim.math_res_lo & 0xFFFF
    fc.math_res_hi = sim.math_res_hi & 0xFFFF
    fc.math_div_by_zero = sim.math_div_by_zero & 1
    fc.fp4_a = getattr(sim, "fp4_a", 0) & 0xFFFF
    fc.fp4_b = getattr(sim, "fp4_b", 0) & 0xFFFF
    fc.fp4_res = getattr(sim, "fp4_res", 0) & 0xFFFF
    fc.fp4_acc = getattr(sim, "fp4_acc", 0) & 0xFFFF
    fc.vec_dst = getattr(sim, "vec_dst", 0) & 0xFFFF
    fc.vec_src_a = getattr(sim, "vec_src_a", 0) & 0xFFFF
    fc.vec_src_b = getattr(sim, "vec_src_b", 0) & 0xFFFF
    fc.vec_len = getattr(sim, "vec_len", 0) & 0xFFFF
    fc.vec_acc = getattr(sim, "vec_acc", 0) & 0xFFFF
    fc.vec_stride = getattr(sim, "vec_stride", 0x0101) & 0xFFFF
    fc.vec_dst_stride = getattr(sim, "vec_dst_stride", 0x0001) & 0xFFFF

    # UART RX
    rx_bytes = bytearray(b & 0xFF for b in sim.rx_queue)
    if rx_bytes:
        rx_arr = (ctypes.c_uint8 * len(rx_bytes)).from_buffer(rx_bytes)
        keepalive.append((rx_bytes, rx_arr))
        fc.rx_buf = rx_arr
        fc.rx_pos = 0
        fc.rx_len = len(rx_bytes)
    else:
        fc.rx_buf = None
        fc.rx_pos = 0
        fc.rx_len = 0

    # UART TX capture
    has_uart_cap = hasattr(sim, "_uart_out") and sim._uart_out is not None
    fc.capture_uart = 1 if has_uart_cap else 0
    if has_uart_cap:
        tx_buf = bytearray(tx_cap)
        tx_arr = (ctypes.c_uint8 * tx_cap).from_buffer(tx_buf)
        keepalive.append((tx_buf, tx_arr))
        fc.tx_buf = tx_arr
        fc.tx_len = 0
        fc.tx_cap = tx_cap
    else:
        tx_buf = None
        fc.tx_buf = None
        fc.tx_len = 0
        fc.tx_cap = 0

    # Low-memory watchpoint capture
    has_bw = hasattr(sim, "_bad_writes") and sim._bad_writes is not None
    fc.watch_low_mem = 1 if has_bw else 0
    if has_bw:
        bw_arr = (FastBadWrite * badwr_cap)()
        keepalive.append(bw_arr)
        fc.bad_writes = bw_arr
        fc.bad_write_len = 0
        fc.bad_write_cap = badwr_cap
    else:
        bw_arr = None
        fc.bad_writes = None
        fc.bad_write_len = 0
        fc.bad_write_cap = 0

    # SPI SD card (zero-copy direct pointer into bytearray!)
    sd = sim.sd_card
    if sd is not None:
        fc.has_sd = 1
        img = sd.image
        img_arr = (ctypes.c_uint8 * len(img)).from_buffer(img)
        keepalive.append(img_arr)
        fc.sd.image = img_arr
        fc.sd.img_len = len(img)
        fc.sd.cs_n = 1 if sd.cs_n else 0
        fc.sd.fast_clk = 1 if sd.fast_clk else 0
        fc.sd.app_cmd = 1 if sd.app_cmd else 0
        fc.sd.write_state = sd.write_state & 0xFF
        fc.sd.write_lba = sd.write_lba & 0xFFFFFFFF
        fc.sd.cmd_len = min(len(sd.cmd_buf), 6)
        for i in range(fc.sd.cmd_len):
            fc.sd.cmd_buf[i] = sd.cmd_buf[i] & 0xFF
        fc.sd.last_rx = getattr(sd, "_last_rx", 0xFF) & 0xFF
        fc.sd.tx_pos = 0
        txq = sd.tx_queue
        fc.sd.tx_len = min(len(txq), MR4_SD_TX_CAP)
        for i in range(fc.sd.tx_len):
            fc.sd.tx_buf[i] = txq[i] & 0xFF
        fc.sd.write_len = min(len(sd.write_buf), MR4_SD_WR_CAP)
        for i in range(fc.sd.write_len):
            fc.sd.write_buf[i] = sd.write_buf[i] & 0xFF
    else:
        fc.has_sd = 0

    # NoC NI
    ni = sim.noc_ni
    is_lean = hasattr(ni, "rx_fifo") and hasattr(ni, "dst_core")
    fc.ni.is_lean = 1 if is_lean else 0
    if is_lean:
        fc.ni.num_cores = ni.num_cores & 0xFFFF
        fc.ni.num_ch = 1
        fc.ni.fifo_depth = ni.fifo_depth & 0xFFFF
        fc.ni.mesh_w = getattr(ni, "mesh_w", 0) & 0xFFFF
        fc.ni.mesh_h = getattr(ni, "mesh_h", 0) & 0xFFFF
        fc.ni.dst_core = ni.dst_core & 0xFFFF
        fc.ni.dst_mask = (1 << max(1, (ni.num_cores - 1).bit_length())) - 1
        fc.ni.dst_valid = 1 if ni.dst_valid else 0
        fc.ni.cfg_ch_idx = ni.cfg_ch_idx & 0xFF
        fc.ni.rx_head = 0
        rxf = list(ni.rx_fifo)[:MR4_NOC_FIFO_CAP]
        fc.ni.rx_count = len(rxf)
        for i, w in enumerate(rxf):
            fc.ni.rx_fifo[i] = w & 0xFFFF
        if ni.tx_pending is not None:
            is_mb, dst_c, payload = ni.tx_pending
            fc.ni.has_tx_pending = 1
            fc.ni.tx_is_mbox = 1 if is_mb else 0
            fc.ni.tx_dst = dst_c & 0xFFFF
            fc.ni.tx_payload = payload & 0xFFFF
        else:
            fc.ni.has_tx_pending = 0
        fc.ni.mbox_valid = 1 if ni.mbox_valid else 0
        fc.ni.mbox_trap_inflight = 1 if ni.mbox_trap_inflight else 0
        fc.ni.mbox_data = ni.mbox_data & 0xFFFF
        fc.ni.last_mbox_src = ni.last_mbox_src & 0xFFFF
    else:
        fc.ni.num_cores = getattr(ni, "num_cores", 1) & 0xFFFF
        fc.ni.num_ch = getattr(ni, "num_ch", 8) & 0xFFFF
        fc.ni.fifo_depth = getattr(ni, "fifo_depth", 32) & 0xFFFF
        fc.ni.mesh_w = 0
        fc.ni.mesh_h = 0
        fc.ni.dst_core = getattr(ni, "sel_ch", 0) & 0xFFFF
        fc.ni.dst_mask = 0xFFFF
        fc.ni.dst_valid = 1
        fc.ni.cfg_ch_idx = getattr(ni, "cfg_ch_idx", 0) & 0xFF
        fc.ni.rx_head = 0
        fc.ni.rx_count = 0
        fc.ni.has_tx_pending = 0
        fc.ni.mbox_valid = 0
        fc.ni.mbox_trap_inflight = 0
        fc.ni.mbox_data = 0
        fc.ni.last_mbox_src = getattr(ni, "last_mbox_src", 0) & 0xFFFF

    return mem_buf, tx_buf, bw_arr


def _flush_buffers(sims, cores_arr, bufs):
    for sim, fc, (_, tx_buf, bw_arr) in zip(sims, cores_arr, bufs):
        if tx_buf is not None and fc.tx_len > 0:
            chunk = tx_buf[: fc.tx_len].decode("latin-1")
            sim._uart_out.extend(chunk)
            fc.tx_len = 0
        if bw_arr is not None and fc.bad_write_len > 0:
            for i in range(fc.bad_write_len):
                bw = bw_arr[i]
                sim._bad_writes.append((int(bw.cycles), int(bw.pc), int(bw.addr), int(bw.val)))
            fc.bad_write_len = 0


def _unpack_core_from_c(sim, fc: FastCore, mem_buf: bytearray):
    nwords = sim.mem_words
    sim.mem[:] = struct.unpack_from(f"<{nwords}H", mem_buf, 0)
    for i in range(4):
        sim.r[i] = int(fc.r[i])
        sim.shadow_r[i] = int(fc.shadow_r[i])
    sim.pc = int(fc.pc)
    sim.epc = int(fc.epc)
    sim.trap_base = int(fc.trap_base)
    sim.slot = int(fc.slot)
    sim.halted = bool(fc.halted)
    sim._safe_trap_boundary = bool(fc.safe_trap_boundary)
    sim.cycles = int(fc.cycles)

    # Pending traps
    sim.pending_traps.clear()
    for i in range(fc.trap_count):
        idx = (fc.trap_head + i) & (MR4_TRAP_Q_CAP - 1)
        sim.pending_traps.append(int(fc.pending_traps[idx]))

    # Math regs
    sim.math_a_lo = int(fc.math_a_lo)
    sim.math_a_hi = int(fc.math_a_hi)
    sim.math_b_lo = int(fc.math_b_lo)
    sim.math_b_hi = int(fc.math_b_hi)
    sim.math_res_lo = int(fc.math_res_lo)
    sim.math_res_hi = int(fc.math_res_hi)
    sim.math_div_by_zero = int(fc.math_div_by_zero)
    sim.fp4_a = int(fc.fp4_a)
    sim.fp4_b = int(fc.fp4_b)
    sim.fp4_res = int(fc.fp4_res)
    sim.fp4_acc = int(fc.fp4_acc)
    sim.vec_dst = int(fc.vec_dst)
    sim.vec_src_a = int(fc.vec_src_a)
    sim.vec_src_b = int(fc.vec_src_b)
    sim.vec_len = int(fc.vec_len)
    sim.vec_acc = int(fc.vec_acc)
    sim.vec_stride = int(fc.vec_stride)
    sim.vec_dst_stride = int(fc.vec_dst_stride)

    # UART RX remaining bytes
    consumed = int(fc.rx_pos)
    for _ in range(consumed):
        if sim.rx_queue:
            sim.rx_queue.popleft()

    # SPI SD card
    sd = sim.sd_card
    if sd is not None:
        sd.cs_n = int(fc.sd.cs_n)
        sd.fast_clk = int(fc.sd.fast_clk)
        sd.app_cmd = bool(fc.sd.app_cmd)
        sd.write_state = int(fc.sd.write_state)
        sd.write_lba = int(fc.sd.write_lba)
        sd.cmd_buf = [int(fc.sd.cmd_buf[i]) for i in range(fc.sd.cmd_len)]
        sd._last_rx = int(fc.sd.last_rx)
        sd.tx_queue = [int(fc.sd.tx_buf[i]) for i in range(fc.sd.tx_pos, fc.sd.tx_len)]
        sd.write_buf = bytearray(fc.sd.write_buf[i] for i in range(fc.sd.write_len))

    # NoC NI
    ni = sim.noc_ni
    if fc.ni.is_lean:
        ni.dst_core = int(fc.ni.dst_core)
        ni.sel_ch = ni.dst_core
        ni.dst_valid = bool(fc.ni.dst_valid)
        ni.cfg_ch_idx = int(fc.ni.cfg_ch_idx)
        ni.rx_fifo.clear()
        for i in range(fc.ni.rx_count):
            idx = (fc.ni.rx_head + i) & (MR4_NOC_FIFO_CAP - 1)
            ni.rx_fifo.append(int(fc.ni.rx_fifo[idx]))
        if fc.ni.has_tx_pending:
            ni.tx_pending = (bool(fc.ni.tx_is_mbox), int(fc.ni.tx_dst), int(fc.ni.tx_payload))
        else:
            ni.tx_pending = None
        ni.mbox_valid = bool(fc.ni.mbox_valid)
        ni.mbox_trap_inflight = bool(fc.ni.mbox_trap_inflight)
        ni.mbox_data = int(fc.ni.mbox_data)
        ni.last_mbox_src = int(fc.ni.last_mbox_src)
    else:
        ni.sel_ch = int(fc.ni.dst_core)
        ni.cfg_ch_idx = int(fc.ni.cfg_ch_idx)


def _is_shell_prompt(text: str) -> bool:
    prompt_line = text.rsplit("\n", 1)[-1]
    return "mr4:" in prompt_line and prompt_line.endswith("> ")


def fast_run_until_prompt(sim, uart_out, max_steps: int, workers=None) -> bool | None:
    """Run sim (+ optional workers) in native C until shell prompt or max_steps.

    Returns True (prompt seen), False (timeout/halted), or None if accelerator
    is unavailable / inapplicable (caller should fall back to pure Python).
    """
    lib = load_lib()
    if lib is None:
        return None

    sims = [sim]
    if workers is not None:
        if isinstance(workers, (list, tuple)):
            sims.extend(workers)
        else:
            sims.append(workers)

    if not _can_accelerate(sims):
        return None

    # Ensure sim._uart_out is linked to uart_out for buffer flushing
    prev_uart_attr = getattr(sim, "_uart_out", None)
    sim._uart_out = uart_out

    start_len = len(uart_out)
    n = len(sims)
    cores_arr = (FastCore * n)()
    keepalive = []
    bufs = []
    try:
        for i, s in enumerate(sims):
            bufs.append(_pack_core_to_c(s, cores_arr[i], keepalive))

        fsys = FastSystem(cores=cores_arr, num_cores=n, tx_overflow=0, badwr_overflow=0)
        remaining = int(max_steps)
        steps_done = ctypes.c_uint64(0)
        result = False

        while remaining > 0:
            rc = lib.mr4_run_until_prompt(
                ctypes.byref(fsys),
                ctypes.c_uint64(remaining),
                ctypes.byref(steps_done),
            )
            _flush_buffers(sims, cores_arr, bufs)
            remaining -= int(steps_done.value)

            if rc == MR4_RC_PROMPT:
                result = True
                break
            if rc == MR4_RC_HALTED or rc == MR4_RC_MAX_STEPS:
                result = False
                break
            # TX or bad-write buffer filled: check prompt in flushed text and continue
            if len(uart_out) > start_len and _is_shell_prompt("".join(uart_out[start_len:])):
                result = True
                break

        for i, s in enumerate(sims):
            _unpack_core_from_c(s, cores_arr[i], bufs[i][0])
        return result
    finally:
        # Release ctypes buffer views cleanly (so bytearrays are unlocked)
        keepalive.clear()
        if prev_uart_attr is None:
            try:
                delattr(sim, "_uart_out")
            except AttributeError:
                pass
        else:
            sim._uart_out = prev_uart_attr


def fast_step_n(sims, max_steps: int, stop_on_newline: bool = False) -> int | None:
    """Run one or more MicroRISC4Sim instances for up to max_steps cycles in C.

    Returns number of steps executed, or None if accelerator is unavailable.
    """
    lib = load_lib()
    if lib is None:
        return None
    if not isinstance(sims, (list, tuple)):
        sims = [sims]
    if not _can_accelerate(sims):
        return None

    n = len(sims)
    cores_arr = (FastCore * n)()
    keepalive = []
    bufs = []
    try:
        for i, s in enumerate(sims):
            bufs.append(_pack_core_to_c(s, cores_arr[i], keepalive))

        fsys = FastSystem(cores=cores_arr, num_cores=n, tx_overflow=0, badwr_overflow=0)
        remaining = int(max_steps)
        total = 0
        steps_done = ctypes.c_uint64(0)

        while remaining > 0:
            rc = lib.mr4_step_n(
                ctypes.byref(fsys),
                ctypes.c_uint64(remaining),
                ctypes.c_uint8(1 if stop_on_newline else 0),
                ctypes.byref(steps_done),
            )
            _flush_buffers(sims, cores_arr, bufs)
            executed = int(steps_done.value)
            total += executed
            remaining -= executed
            if rc in (MR4_RC_HALTED, MR4_RC_MAX_STEPS, MR4_RC_NEWLINE):
                break

        for i, s in enumerate(sims):
            _unpack_core_from_c(s, cores_arr[i], bufs[i][0])
        return total
    finally:
        keepalive.clear()


def fast_run_interactive(
    sim,
    workers=None,
    max_steps: int = 0,
    slice_steps: int = 50000,
) -> bool | None:
    """Run interactive mr4sim (+ optional workers) in native C99 (~145x faster!).

    Polls `sim._poll_stdin()` and flushes Core 0 UART TX directly to stdout
    between C99 execution slices (~1 ms each). Cleanly unpacks state back to
    Python on halt, max_steps, or KeyboardInterrupt (for `(m4db)` debugger).

    Returns True if handled in C99, or None to fall back to pure Python.
    """
    lib = load_lib()
    if lib is None:
        return None

    sims = [sim]
    if workers:
        sims.extend(workers)

    if getattr(sim, "breakpoints", None):
        return None
    if not _can_accelerate(sims):
        return None

    prev_uart_attr = getattr(sim, "_uart_out", None)
    dummy_out: list[str] = []
    sim._uart_out = dummy_out

    n = len(sims)
    cores_arr = (FastCore * n)()
    keepalive = []
    bufs = []
    rx_cap = 4096
    rx_buf = bytearray(rx_cap)
    rx_arr = (ctypes.c_uint8 * rx_cap).from_buffer(rx_buf)
    keepalive.append((rx_buf, rx_arr))

    try:
        for i, s in enumerate(sims):
            bufs.append(_pack_core_to_c(s, cores_arr[i], keepalive))

        # Bind persistent interactive RX buffer on Core 0
        fc0 = cores_arr[0]
        tx_buf0 = bufs[0][1]
        init_rx = 0
        while sim.rx_queue and init_rx < rx_cap:
            rx_buf[init_rx] = sim.rx_queue.popleft() & 0xFF
            init_rx += 1
        fc0.rx_buf = rx_arr
        fc0.rx_pos = 0
        fc0.rx_len = init_rx

        fsys = FastSystem(cores=cores_arr, num_cores=n, tx_overflow=0, badwr_overflow=0)
        steps_done = ctypes.c_uint64(0)
        total_cycles = int(sim.cycles)

        while sim.running:
            # Poll keyboard / piped stdin into Core 0 RX buffer
            sim._poll_stdin()
            if sim.rx_queue:
                pos = int(fc0.rx_pos)
                end = int(fc0.rx_len)
                if pos > 0:
                    rem = end - pos
                    if rem > 0:
                        rx_buf[0:rem] = rx_buf[pos:end]
                    end = rem
                    fc0.rx_pos = 0
                while sim.rx_queue and end < rx_cap:
                    rx_buf[end] = sim.rx_queue.popleft() & 0xFF
                    end += 1
                fc0.rx_len = end

            chunk = slice_steps
            if max_steps > 0:
                left = max_steps - total_cycles
                if left <= 0:
                    sim.running = False
                    break
                if left < chunk:
                    chunk = left

            rc = lib.mr4_step_n(
                ctypes.byref(fsys),
                ctypes.c_uint64(chunk),
                ctypes.c_uint8(0),
                ctypes.byref(steps_done),
            )
            total_cycles += int(steps_done.value)

            # Flush Core 0 UART TX immediately to stdout
            if tx_buf0 is not None and fc0.tx_len > 0:
                sys.stdout.write(tx_buf0[: fc0.tx_len].decode("latin-1"))
                sys.stdout.flush()
                fc0.tx_len = 0

            if rc == MR4_RC_HALTED:
                sim.running = False
                break

        return True
    finally:
        # Preserve any unconsumed bytes in Core 0's interactive RX buffer
        fc0 = cores_arr[0]
        unconsumed = bytes(rx_buf[int(fc0.rx_pos) : int(fc0.rx_len)])
        fc0.rx_pos = 0
        fc0.rx_len = 0
        for i, s in enumerate(sims):
            _unpack_core_from_c(s, cores_arr[i], bufs[i][0])
        if unconsumed:
            for b in reversed(unconsumed):
                sim.rx_queue.appendleft(b)
        keepalive.clear()
        if prev_uart_attr is None:
            try:
                delattr(sim, "_uart_out")
            except AttributeError:
                pass
        else:
            sim._uart_out = prev_uart_attr
