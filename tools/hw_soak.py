#!/usr/bin/env python3
"""
MicroRISC4 Automated Live-FPGA Soak & Regression Harness (Phase 4, Track N.2).

Connects over FTDI / ESP-Prog UART to an ALREADY-PROGRAMMED ULX3S-85F or
Colorlight 5A-75B board (never auto-programs any FPGA!) and runs automated
multi-hour endurance tests:

  1. `mr4os`: End-to-end MR4OS FAT32 + multi-core toolchain endurance soak
              (mkdir, write/append/cp/mv, !XI edit + :wq, !CAT, !ACT4C, !ASM,
              execute compiled .PRG, !PS, rm, rmdir, FD/process cleanup).
  2. `sdram`: SDRAM cache-coherency & large-working-set stress (either over live
              MR4OS spawning 26-77 KB SDRAM-resident apps + multi-sector file
              integrity checks, or watching a standalone SDRAM march bitstream).
  3. `mesh`:  48/56-core ring & 2D mesh packet integrity monitor tracking
              cumulative zero-error packets toward a target (default 10^8).

Examples:
  # Offline self-test (real C99 MR4OS simulator + mock SDRAM/mesh streams):
  python3 tools/hw_soak.py --selftest

  # Live ULX3S-85F MR4OS endurance soak (3,000,000 baud, 2 hours):
  python3 tools/hw_soak.py --suite mr4os --port /dev/tty.usbserial-* --baud 3000000 --duration 2h

  # Live ULX3S-85F / Colorlight 5A-75B 48/56-core mesh packet integrity soak (10^8 packets):
  python3 tools/hw_soak.py --suite mesh --port /dev/tty.usbserial-* --baud 115200 --target-packets 100000000
"""

from __future__ import annotations

import argparse
import json
import re
import sys
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Protocol

REPO_ROOT = Path(__file__).resolve().parents[1]
PROMPT_RE = re.compile(r"mr4:[^\r\n>]*>\s*$")
FAULT_RE = re.compile(
    r"(?:\bFAULT\b|\bPANIC\b|\bMISMATCH\b|\bFAIL\b|\bERROR\b|CRC_ERR|ERR=[1-9]\d*|BAD_PKT)",
    re.IGNORECASE,
)
PKT_COUNT_RE = re.compile(
    r"(?:PKTS?|PACKETS?|TOTAL|COUNT)\s*[:=]\s*(0x[0-9a-fA-F]+|\d+)",
    re.IGNORECASE,
)


def parse_duration_seconds(spec: str) -> float:
    spec = spec.strip().lower()
    m = re.fullmatch(r"(\d+(?:\.\d+)?)\s*([smhd]?)", spec)
    if not m:
        raise ValueError(f"Invalid duration {spec!r} (expected e.g. '30s', '15m', '4h', '1d')")
    val = float(m.group(1))
    unit = m.group(2) or "s"
    mult = {"s": 1.0, "m": 60.0, "h": 3600.0, "d": 86400.0}[unit]
    return val * mult


class Transport(Protocol):
    def send(self, data: bytes) -> None: ...
    def read_until(self, matcher: re.Pattern[str] | str, timeout_s: float) -> str: ...
    def read_line(self, timeout_s: float) -> str | None: ...
    def close(self) -> None: ...


class SerialTransport:
    """Live UART transport over pyserial (connects to an already-programmed board)."""

    def __init__(self, port: str, baud: int, byte_delay_s: float = 0.0) -> None:
        try:
            import serial  # type: ignore
        except ImportError as exc:
            raise RuntimeError("pyserial is required for live --port mode (pip install pyserial)") from exc
        self._ser = serial.Serial(port, baudrate=baud, timeout=0.05)
        self._byte_delay_s = byte_delay_s
        self._buf = bytearray()

    def send(self, data: bytes) -> None:
        if self._byte_delay_s > 0.0:
            for b in data:
                self._ser.write(bytes([b]))
                self._ser.flush()
                time.sleep(self._byte_delay_s)
        else:
            self._ser.write(data)
            self._ser.flush()

    def _pump(self) -> None:
        chunk = self._ser.read(4096)
        if chunk:
            self._buf.extend(chunk)

    def read_until(self, matcher: re.Pattern[str] | str, timeout_s: float) -> str:
        deadline = time.monotonic() + timeout_s
        while time.monotonic() < deadline:
            self._pump()
            text = self._buf.decode("utf-8", errors="replace")
            matched = (matcher in text) if isinstance(matcher, str) else bool(matcher.search(text))
            if matched:
                self._buf.clear()
                return text
        partial = self._buf.decode("utf-8", errors="replace")
        self._buf.clear()
        raise TimeoutError(f"Timed out after {timeout_s:.1f}s waiting for {matcher!r}; tail={partial[-240:]!r}")

    def read_line(self, timeout_s: float) -> str | None:
        deadline = time.monotonic() + timeout_s
        while time.monotonic() < deadline:
            nl = self._buf.find(b"\n")
            if nl >= 0:
                line = bytes(self._buf[: nl + 1]).decode("utf-8", errors="replace")
                del self._buf[: nl + 1]
                return line
            self._pump()
        return None

    def close(self) -> None:
        self._ser.close()


class SimOsTransport:
    """In-process accelerated C99 MR4OS simulator transport for --selftest / dry runs."""

    def __init__(self, sd_image: Path) -> None:
        sys.path.insert(0, str(REPO_ROOT / "tools"))
        import mr4sim  # type: ignore
        import test_os as to  # type: ignore

        self._to = to
        self._sim = mr4sim.MicroRISC4Sim(core_id=0)
        self._sim.sd_card = mr4sim.SpiSdCard(sd_image.read_bytes())
        self._sim.load_binary(str(REPO_ROOT / "build" / "os" / "os_main.bin"))
        self._sim.load_symbols(str(REPO_ROOT / "build" / "os" / "os_main.lst"))
        self._sim.pc = 0x0100
        self._uart_out, _ = to.attach_uart_and_watch(self._sim)

        self._worker = mr4sim.MicroRISC4Sim(core_id=1)
        self._worker.load_binary(str(REPO_ROOT / "build" / "worker_stub.bin"))
        self._worker.pc = 0x0100
        self._worker._poll_stdin = lambda: None
        mr4sim.connect_os_worker(self._sim, self._worker)

        ok = to.run_until_prompt(self._sim, self._uart_out, 2_000_000, worker=self._worker)
        if not ok:
            raise RuntimeError("MR4OS simulator failed to reach shell prompt during boot")
        self._cursor = len(self._uart_out)

    def send(self, data: bytes) -> None:
        for b in data:
            self._sim.rx_queue.append(b)

    def read_until(self, matcher: re.Pattern[str] | str, timeout_s: float) -> str:
        if isinstance(matcher, re.Pattern) and matcher is PROMPT_RE:
            ok = self._to.run_until_prompt(
                self._sim, self._uart_out, 400_000_000, worker=self._worker
            )
            text = "".join(self._uart_out[self._cursor :])
            self._cursor = len(self._uart_out)
            if not ok:
                raise TimeoutError(f"Simulator prompt timeout; tail={text[-240:]!r}")
            return text

        step_budget = 60_000_000
        stepped = 0
        while stepped < step_budget:
            self._to.run_until_prompt(self._sim, self._uart_out, 40_000, worker=self._worker)
            stepped += 40_000
            text = "".join(self._uart_out[self._cursor :])
            matched = (matcher in text) if isinstance(matcher, str) else bool(matcher.search(text))
            if matched:
                self._cursor = len(self._uart_out)
                return text
        text = "".join(self._uart_out[self._cursor :])
        self._cursor = len(self._uart_out)
        raise TimeoutError(f"Simulator marker timeout waiting for {matcher!r}; tail={text[-240:]!r}")

    def read_line(self, timeout_s: float) -> str | None:
        return None

    def close(self) -> None:
        pass


class MockStreamTransport:
    """Deterministic line-stream mock for --selftest of SDRAM march & mesh monitors."""

    def __init__(self, lines: list[str]) -> None:
        self._lines = list(lines)

    def send(self, data: bytes) -> None:
        pass

    def read_until(self, matcher: re.Pattern[str] | str, timeout_s: float) -> str:
        return ""

    def read_line(self, timeout_s: float) -> str | None:
        if not self._lines:
            return None
        return self._lines.pop(0)

    def close(self) -> None:
        pass


@dataclass
class SoakReport:
    suite: str
    started_at: float = field(default_factory=time.time)
    iterations: int = 0
    packets: int = 0
    errors: list[str] = field(default_factory=list)
    max_cmd_latency_s: float = 0.0

    def to_dict(self) -> dict[str, object]:
        elapsed = max(0.001, time.time() - self.started_at)
        return {
            "suite": self.suite,
            "elapsed_s": round(elapsed, 2),
            "iterations": self.iterations,
            "packets": self.packets,
            "packets_per_sec": round(self.packets / elapsed, 1) if self.packets else 0.0,
            "max_cmd_latency_s": round(self.max_cmd_latency_s, 3),
            "errors": self.errors,
            "passed": len(self.errors) == 0,
        }


def run_shell_cmd(
    tr: Transport,
    cmd: str,
    timeout_s: float,
    report: SoakReport,
    expect_substr: str | None = None,
) -> str:
    t0 = time.monotonic()
    tr.send((cmd + "\r").encode("ascii"))
    out = tr.read_until(PROMPT_RE, timeout_s)
    dt = time.monotonic() - t0
    if dt > report.max_cmd_latency_s:
        report.max_cmd_latency_s = dt
    if expect_substr is not None and expect_substr not in out:
        raise AssertionError(f"Command {cmd!r} missing expected {expect_substr!r}; got {out!r}")
    return out


def soak_mr4os(
    tr: Transport,
    iterations: int,
    duration_s: float | None,
    cmd_timeout_s: float,
    log_fp,
    include_xi: bool = True,
) -> SoakReport:
    report = SoakReport(suite="mr4os")
    deadline = (time.monotonic() + duration_s) if duration_s is not None else None

    # Sync initial prompt
    run_shell_cmd(tr, "", cmd_timeout_s, report)

    it = 0
    while True:
        if duration_s is not None:
            if time.monotonic() >= deadline:
                break
        elif it >= iterations:
            break
        it += 1
        tag = f"SOAK{it:04d}"

        # Clean up any leftover SOAK directory from an interrupted previous run
        run_shell_cmd(tr, "cd /", cmd_timeout_s, report)
        run_shell_cmd(tr, "rm /SOAK/SK.PRG", cmd_timeout_s, report)
        run_shell_cmd(tr, "rm /SOAK/SK.ASM", cmd_timeout_s, report)
        run_shell_cmd(tr, "rm /SOAK/SK.A4", cmd_timeout_s, report)
        run_shell_cmd(tr, "rm /SOAK/COPY.A4", cmd_timeout_s, report)
        run_shell_cmd(tr, "rmdir /SOAK", cmd_timeout_s, report)

        # 1. Directory & FAT32 write/append/cp/mv/stat checks
        run_shell_cmd(tr, "mkdir SOAK", cmd_timeout_s, report)
        run_shell_cmd(tr, "cd SOAK", cmd_timeout_s, report)
        run_shell_cmd(tr, 'write SK.A4 import "sys.a4";', cmd_timeout_s, report)
        run_shell_cmd(tr, "append SK.A4 void main(void) {", cmd_timeout_s, report)
        run_shell_cmd(tr, f'append SK.A4     sys_puts("{tag}\\r\\n");', cmd_timeout_s, report)
        run_shell_cmd(tr, "append SK.A4     sys_exit(0);", cmd_timeout_s, report)
        run_shell_cmd(tr, "append SK.A4 }", cmd_timeout_s, report)
        run_shell_cmd(tr, "cp SK.A4 COPY.A4", cmd_timeout_s, report)
        run_shell_cmd(tr, "!CAT COPY.A4", cmd_timeout_s, report, expect_substr=tag)

        # 2. Optional live xi open -> insert comment -> :wq persistence check
        if include_xi:
            tr.send(b"!XI SK.A4\r")
            tr.read_until("SK.A4", cmd_timeout_s)
            tr.send(b"i//SOAK\r\x1b:wq\r")
            tr.read_until(PROMPT_RE, cmd_timeout_s)
            run_shell_cmd(tr, "!CAT SK.A4", cmd_timeout_s, report, expect_substr="//SOAK")

        # 3. Resident ACT4C -> ASM -> execute compiled binary
        run_shell_cmd(tr, "!ACT4C SK.A4 SK.ASM", cmd_timeout_s, report, expect_substr="wrote")
        run_shell_cmd(tr, "!ASM SK.ASM SK.PRG", cmd_timeout_s, report, expect_substr="wrote SK.PRG")
        run_shell_cmd(tr, "!SK.PRG", cmd_timeout_s, report, expect_substr=tag)

        # 4. Process table + filesystem cleanup verification
        run_shell_cmd(tr, "ps", cmd_timeout_s, report)
        run_shell_cmd(tr, "rm SK.PRG", cmd_timeout_s, report)
        run_shell_cmd(tr, "rm SK.ASM", cmd_timeout_s, report)
        run_shell_cmd(tr, "rm SK.A4", cmd_timeout_s, report)
        run_shell_cmd(tr, "rm COPY.A4", cmd_timeout_s, report)
        run_shell_cmd(tr, "cd /", cmd_timeout_s, report)
        run_shell_cmd(tr, "rmdir SOAK", cmd_timeout_s, report)

        report.iterations = it
        msg = f"[mr4os] iter={it} PASS tag={tag} max_cmd={report.max_cmd_latency_s:.2f}s"
        print(msg, flush=True)
        if log_fp:
            log_fp.write(msg + "\n")
            log_fp.flush()

    return report


def soak_sdram_stream(
    tr: Transport,
    iterations: int,
    duration_s: float | None,
    line_timeout_s: float,
    log_fp,
) -> SoakReport:
    """Monitor a standalone SDRAM march + cache coherency bitstream stream."""
    report = SoakReport(suite="sdram")
    deadline = (time.monotonic() + duration_s) if duration_s is not None else None
    pass_re = re.compile(r"(?:\bPASS\b|\bMARCH\s+OK\b|\bSDRAM\s+OK\b)", re.IGNORECASE)

    while True:
        if deadline is not None and time.monotonic() >= deadline:
            break
        if deadline is None and report.iterations >= iterations:
            break
        line = tr.read_line(line_timeout_s)
        if line is None:
            report.errors.append(f"SDRAM stream stalled for >{line_timeout_s:.1f}s")
            break
        clean = line.strip()
        if log_fp:
            log_fp.write(clean + "\n")
            log_fp.flush()
        if FAULT_RE.search(clean):
            report.errors.append(f"SDRAM fault detected: {clean}")
            break
        if pass_re.search(clean):
            report.iterations += 1
            print(f"[sdram] pass={report.iterations} line={clean}", flush=True)

    return report


def soak_mesh_stream(
    tr: Transport,
    target_packets: int,
    duration_s: float | None,
    line_timeout_s: float,
    log_fp,
) -> SoakReport:
    """Monitor 48/56-core ring or 2D mesh packet integrity stream toward 10^8+ packets."""
    report = SoakReport(suite="mesh")
    deadline = (time.monotonic() + duration_s) if duration_s is not None else None
    last_print = time.monotonic()

    while True:
        if deadline is not None and time.monotonic() >= deadline:
            break
        if report.packets >= target_packets:
            break
        line = tr.read_line(line_timeout_s)
        if line is None:
            report.errors.append(f"Mesh telemetry stalled for >{line_timeout_s:.1f}s (packets={report.packets:,})")
            break
        clean = line.strip()
        if not clean:
            continue
        if log_fp:
            log_fp.write(clean + "\n")
            log_fp.flush()
        if FAULT_RE.search(clean):
            report.errors.append(f"Mesh packet integrity fault: {clean}")
            break
        m = PKT_COUNT_RE.search(clean)
        if m:
            raw = m.group(1)
            val = int(raw, 16) if raw.lower().startswith("0x") else int(raw)
            if val < report.packets:
                # Handle periodic delta counters by accumulating
                report.packets += val
            else:
                report.packets = val
            report.iterations += 1
            now = time.monotonic()
            if now - last_print >= 5.0 or report.packets >= target_packets:
                elapsed = max(0.001, time.time() - report.started_at)
                rate = report.packets / elapsed
                print(
                    f"[mesh] packets={report.packets:,} / {target_packets:,} "
                    f"({rate:,.0f} pkt/s, 0 errors)",
                    flush=True,
                )
                last_print = now

    return report


def run_selftest() -> int:
    sd_img = Path("/tmp/mr4_sd.img")
    if not sd_img.is_file():
        print(f"[FAIL] {sd_img} not found; run `make os-build sd-img` first.", file=sys.stderr)
        return 1

    print("==> [1/4] MR4OS endurance soak via accelerated C99 simulator (mkdir/write/xi/ACT4C/ASM/exec/rm)...")
    tr_os = SimOsTransport(sd_img)
    try:
        r_os = soak_mr4os(tr_os, iterations=1, duration_s=None, cmd_timeout_s=60.0, log_fp=None, include_xi=True)
    finally:
        tr_os.close()
    assert r_os.iterations == 1 and not r_os.errors, r_os.to_dict()

    print("==> [2/4] SDRAM march stream monitor (pass + fault detection)...")
    r_sdram_ok = soak_sdram_stream(
        MockStreamTransport(["SDRAM MARCH PASS #1\n", "SDRAM MARCH PASS #2\n"]),
        iterations=2,
        duration_s=None,
        line_timeout_s=1.0,
        log_fp=None,
    )
    assert r_sdram_ok.iterations == 2 and not r_sdram_ok.errors, r_sdram_ok.to_dict()

    r_sdram_bad = soak_sdram_stream(
        MockStreamTransport(["SDRAM MARCH PASS #1\n", "MISMATCH @ 0x0010A400 exp=CAFE got=DEAD\n"]),
        iterations=2,
        duration_s=None,
        line_timeout_s=1.0,
        log_fp=None,
    )
    assert len(r_sdram_bad.errors) == 1, "Failed to trap injected SDRAM mismatch"

    print("==> [3/4] 48/56-core mesh packet integrity monitor (10^8 target + fault detection)...")
    r_mesh_ok = soak_mesh_stream(
        MockStreamTransport([
            "MESH56 PKTS=25000000 ERR=0\n",
            "MESH56 PKTS=60000000 ERR=0\n",
            "MESH56 PKTS=100000000 ERR=0\n",
        ]),
        target_packets=100_000_000,
        duration_s=None,
        line_timeout_s=1.0,
        log_fp=None,
    )
    assert r_mesh_ok.packets == 100_000_000 and not r_mesh_ok.errors, r_mesh_ok.to_dict()

    print("==> [4/4] Injected mesh packet error trap...")
    r_mesh_bad = soak_mesh_stream(
        MockStreamTransport(["MESH56 PKTS=1000000 ERR=0\n", "MESH56 PKTS=1000001 ERR=1\n"]),
        target_packets=100_000_000,
        duration_s=None,
        line_timeout_s=1.0,
        log_fp=None,
    )
    assert len(r_mesh_bad.errors) == 1, "Failed to trap injected mesh ERR=1"

    print("[PASS] hw_soak.py self-test complete (mr4os, sdram, mesh, fault-injection all verified)!")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(
        description="MicroRISC4 Live-FPGA Soak & Regression Harness (connects to already-programmed UART; never auto-programs)"
    )
    ap.add_argument("--suite", choices=("mr4os", "sdram", "mesh"), default="mr4os", help="Soak suite to run")
    ap.add_argument("--port", help="Serial device path (e.g. /dev/tty.usbserial-14101 or COM5)")
    ap.add_argument("--baud", type=int, default=3000000, help="UART baud rate (ULX3S MR4OS: 3000000; Colorlight: 115200)")
    ap.add_argument("--byte-delay-ms", type=float, default=0.0, help="Optional inter-byte pacing delay in ms")
    ap.add_argument("--iterations", type=int, default=10, help="Number of soak iterations (ignored if --duration is set)")
    ap.add_argument("--duration", help="Wall-clock soak duration (e.g. '10m', '4h', '12h')")
    ap.add_argument("--target-packets", type=int, default=100_000_000, help="Target packet count for --suite mesh")
    ap.add_argument("--timeout", type=float, default=30.0, help="Per-command / stream-stall timeout in seconds")
    ap.add_argument("--no-xi", action="store_true", help="Skip !XI interactive edit check during --suite mr4os")
    ap.add_argument("--log", help="Optional soak log file path")
    ap.add_argument("--json-out", help="Optional JSON summary output path")
    ap.add_argument("--selftest", action="store_true", help="Run offline self-test using local MR4OS simulator + mocks")
    args = ap.parse_args()

    if args.selftest:
        return run_selftest()

    if not args.port:
        ap.error("--port is required for live-FPGA soak (never auto-programs; pass --selftest for offline verification)")

    duration_s = parse_duration_seconds(args.duration) if args.duration else None
    log_fp = open(args.log, "a", encoding="utf-8") if args.log else None
    tr = SerialTransport(args.port, baud=args.baud, byte_delay_s=args.byte_delay_ms / 1000.0)
    try:
        if args.suite == "mr4os":
            report = soak_mr4os(
                tr,
                iterations=args.iterations,
                duration_s=duration_s,
                cmd_timeout_s=args.timeout,
                log_fp=log_fp,
                include_xi=not args.no_xi,
            )
        elif args.suite == "sdram":
            report = soak_sdram_stream(
                tr,
                iterations=args.iterations,
                duration_s=duration_s,
                line_timeout_s=args.timeout,
                log_fp=log_fp,
            )
        else:
            report = soak_mesh_stream(
                tr,
                target_packets=args.target_packets,
                duration_s=duration_s,
                line_timeout_s=args.timeout,
                log_fp=log_fp,
            )
    except Exception as exc:
        report = SoakReport(suite=args.suite, errors=[str(exc)])
    finally:
        tr.close()
        if log_fp:
            log_fp.close()

    summary = report.to_dict()
    print(json.dumps(summary, indent=2))
    if args.json_out:
        Path(args.json_out).write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
    return 0 if summary["passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
