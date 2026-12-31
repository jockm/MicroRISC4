#!/usr/bin/env python3
"""
tools/synth_lab_bench.py - Phase S1 Offline Sound Lab runner & analyzer.

Runs build/synth/synth_lab.bin on MicroRISC4Sim across all four numeric modes
(u16, bf16, f16, fp8), captures per-mode and combined 16-bit PCM WAV files,
reports exact CPU cycle counts per 64-sample block, and prints audio stats.
"""

from __future__ import annotations

import io
import math
import struct
import sys
import wave
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO_ROOT / "tools"))

import mr4sim  # noqa: E402

BIN_PATH = REPO_ROOT / "build" / "synth" / "synth_lab.bin"
LST_PATH = REPO_ROOT / "build" / "synth" / "synth_lab.lst"
OUT_DIR = REPO_ROOT / "build" / "synth"

SAMPLE_RATE = 32000
BLOCK_SIZE = 64
BLOCKS_PER_NOTE = 16
NUM_NOTES = 4
TOTAL_BLOCKS = BLOCKS_PER_NOTE * NUM_NOTES  # 64 blocks = 4096 samples = 0.128 s
MAX_STEPS = 25_000_000

MODE_SPECS = (
    (0, "u16", "pass0_u16.wav"),
    (1, "bf16", "pass1_bf16.wav"),
    (2, "f16", "pass2_f16.wav"),
    (3, "fp8", "pass3_fp8.wav"),
)


def write_wav(path: Path, samples: list[int], sample_rate: int = SAMPLE_RATE) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with wave.open(str(path), "wb") as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(sample_rate)
        wf.writeframes(struct.pack(f"<{len(samples)}h", *samples))


def audio_stats(samples: list[int]) -> dict[str, float | int]:
    n = len(samples)
    if n == 0:
        return {"n": 0, "peak": 0, "rms": 0.0, "dbfs": -120.0, "clip": 0, "unique": 0}
    peak = max(abs(s) for s in samples)
    sq_sum = sum(s * s for s in samples)
    rms = math.sqrt(sq_sum / n)
    dbfs = 20.0 * math.log10(rms / 32768.0) if rms > 0.0 else -120.0
    clip = sum(1 for s in samples if s <= -32768 or s >= 32767)
    unique = len(set(samples))
    return {"n": n, "peak": peak, "rms": rms, "dbfs": dbfs, "clip": clip, "unique": unique}


def find_symbol_addr(lst_path: Path, sym_name: str) -> int:
    for line in lst_path.read_text(encoding="utf-8", errors="ignore").splitlines():
        parts = line.strip().split()
        if len(parts) >= 2 and parts[0].endswith(":") and parts[0][:-1] == sym_name:
            return int(parts[1], 16)
        if sym_name in line:
            # Handle format: "ADDR  label:" or "sym: 0xADDR"
            if line.strip().endswith(f"{sym_name}:") and len(parts) >= 2:
                try:
                    return int(parts[0], 16)
                except ValueError:
                    pass
    raise RuntimeError(f"Symbol '{sym_name}' not found in {lst_path}")


def run_mode(mode_id: int | None, mode_addr: int) -> tuple[list[int], int, int, int, str]:
    sim = mr4sim.MicroRISC4Sim(trace=False, core_id=0, profile=True)
    sim.enable_fpu = True
    sim.enable_bf16 = True
    sim.enable_fp8 = True
    sim.enable_audio = True
    sim.audio_sample_rate = SAMPLE_RATE
    sim.load_binary(str(BIN_PATH), offset=0)
    if mode_id is not None:
        sim.mem[mode_addr] = mode_id & 0xFFFF
    sim.pc = 0x0100

    # Capture UART output in-memory so we can detect "[SYNTH] Done." cleanly.
    uart_buf = io.StringIO()
    orig_stdout = sys.stdout
    sys.stdout = uart_buf
    try:
        while sim.cycles < MAX_STEPS:
            sim.step()
            if (sim.cycles & 0x3FFF) == 0 and "[SYNTH] Done." in uart_buf.getvalue():
                break
    finally:
        sys.stdout = orig_stdout

    p = sim.profiler
    hw_cycles = p.hw_cycles if p else sim.cycles
    pipe1_cycles = p.pipe_1cyc_sram_cycles if p else sim.cycles
    pipe5_cycles = p.pipe5_1cyc_btb16_cycles if p else sim.cycles
    return sim.audio_samples, hw_cycles, pipe1_cycles, pipe5_cycles, uart_buf.getvalue()


def main() -> None:
    if not BIN_PATH.exists():
        print(f"Error: missing {BIN_PATH}; run mbuild first.", file=sys.stderr)
        sys.exit(1)

    sim_sym = mr4sim.MicroRISC4Sim(trace=False, core_id=0)
    if LST_PATH.exists():
        sim_sym.load_symbols(str(LST_PATH))
    sym_addr = None
    for name, addr in getattr(sim_sym, "sym_to_addr", {}).items():
        if name in ("g_single_mode", "_g_single_mode"):
            sym_addr = addr
            break
    if sym_addr is None:
        # Fallback: parse symbol table directly from mr4sim loader attribute
        for addr, name in getattr(sim_sym, "symbols", {}).items():
            if name in ("g_single_mode", "_g_single_mode"):
                sym_addr = addr
                break
    if sym_addr is None:
        sym_addr = find_symbol_addr(LST_PATH, "g_single_mode")

    print(f"=== MR4 Synth Lab (Phase S1) | {SAMPLE_RATE} Hz | {BLOCK_SIZE}-sample blocks ===")
    print(f"g_single_mode @ 0x{sym_addr:04X}")
    print(
        f"{'Mode':<6} {'Samples':>7} {'HW cyc/blk':>11} {'HW cyc/smp':>11} "
        f"{'P5 cyc/blk':>11} {'Peak':>7} {'RMS dBFS':>9} {'Clip':>5} {'Unique':>7}  {'50MHz Budget':>12}"
    )

    combined: list[int] = []
    gap = [0] * (BLOCK_SIZE * 4)
    # 50 MHz core budget per 64-sample block at 32 kHz = 50e6 * 64 / 32000 = 100,000 cycles
    budget_50mhz = int(50_000_000 * BLOCK_SIZE / SAMPLE_RATE)

    for mode_id, label, filename in MODE_SPECS:
        samples, hw_cyc, _pipe1_cyc, pipe5_cyc, _out = run_mode(mode_id, sym_addr)
        write_wav(OUT_DIR / filename, samples, SAMPLE_RATE)
        combined.extend(samples)
        combined.extend(gap)
        st = audio_stats(samples)
        hw_blk = hw_cyc / TOTAL_BLOCKS
        hw_smp = hw_cyc / max(1, st["n"])
        p5_blk = pipe5_cyc / TOTAL_BLOCKS
        pct = 100.0 * hw_blk / budget_50mhz
        print(
            f"{label:<6} {st['n']:>7} {hw_blk:>11.1f} {hw_smp:>11.1f} "
            f"{p5_blk:>11.1f} {st['peak']:>7} {st['dbfs']:>9.2f} {st['clip']:>5} "
            f"{st['unique']:>7}  {pct:>10.1f}%"
        )

    write_wav(OUT_DIR / "synth_lab.wav", combined, SAMPLE_RATE)
    dur = len(combined) / float(SAMPLE_RATE)
    print(f"\nWrote combined WAV: {OUT_DIR / 'synth_lab.wav'} ({len(combined)} frames, {dur:.3f}s @ {SAMPLE_RATE} Hz)")
    print(f"50 MHz real-time budget: {budget_50mhz} cycles / {BLOCK_SIZE}-sample block")


if __name__ == "__main__":
    main()
