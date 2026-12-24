#!/usr/bin/env python3
"""
ASAP7 Vt x Frequency Pareto Sweep Driver (Phase 7 Track 7.2a).

Sweeps ASAP7 threshold voltage modes (rvt, lvt, mixed, slvt) across target
frequencies (250 MHz .. 2.5 GHz) for Level-0 (`mr4_node256_tile_asap7`) and
Level-1 (`mr4_supertile16_asap7`), reporting:
  - Achieved Fmax (MHz) / WNS (ps)
  - Total / Dynamic / Clock / Leakage power (mW)
  - Perf-per-watt (MHz/mW)
  - Projected 256-core & 1024-core watts vs USB-PD envelopes
    (5-10 W nominal passive cooling, 15-27 W USB-PD 5V/3A-9V/3A max)

Defaults to safe `--dry-run` unless `--execute` is passed so no unintended
multi-hour Docker ORFS runs are launched automatically.
"""

from __future__ import annotations

import argparse
import csv
import os
import re
import subprocess
import sys
from dataclasses import dataclass
from typing import List, Optional

REPO_ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))

DEFAULT_VTS = ("rvt", "lvt", "mixed", "slvt")
DEFAULT_FREQS_MHZ = (250, 500, 1000, 2000, 2500)

USB_PD_NOMINAL_MAX_W = 10.0
USB_PD_PEAK_MAX_W = 27.0
CLUSTER_SMALL_CORES = 256
CLUSTER_LARGE_CORES = 1024

DESIGN_META = {
    "tile": {
        "nickname": "mr4_node256_tile_asap7",
        "config": "asic/mr4_node256_tile_asap7/config.mk",
        "cores": 1,
    },
    "supertile": {
        "nickname": "mr4_supertile16_asap7",
        "config": "asic/mr4_supertile16_asap7/config.mk",
        "cores": 16,
    },
}


@dataclass
class SweepPoint:
    level: str
    vt: str
    target_mhz: int
    period_ps: int
    profile: str
    fmax_mhz: Optional[float] = None
    wns_ps: Optional[float] = None
    total_mw: Optional[float] = None
    clock_mw: Optional[float] = None
    leakage_mw: Optional[float] = None

    @property
    def cores(self) -> int:
        return DESIGN_META[self.level]["cores"]

    @property
    def mw_per_core(self) -> Optional[float]:
        if self.total_mw is None:
            return None
        return self.total_mw / self.cores

    @property
    def mhz_per_mw(self) -> Optional[float]:
        if self.total_mw is None or self.total_mw <= 0 or self.fmax_mhz is None:
            return None
        return self.fmax_mhz / self.total_mw

    @property
    def proj_256_w(self) -> Optional[float]:
        mpc = self.mw_per_core
        return None if mpc is None else (mpc * CLUSTER_SMALL_CORES) / 1000.0

    @property
    def proj_1k_w(self) -> Optional[float]:
        mpc = self.mw_per_core
        return None if mpc is None else (mpc * CLUSTER_LARGE_CORES) / 1000.0

    @property
    def pd_verdict(self) -> str:
        p256 = self.proj_256_w
        if p256 is None:
            return "PENDING"
        if p256 <= USB_PD_NOMINAL_MAX_W:
            return "NOMINAL_OK"
        if p256 <= USB_PD_PEAK_MAX_W:
            return "USB_PD_MAX_OK"
        return "OVER_27W"


def profile_for_freq(freq_mhz: int) -> str:
    if freq_mhz <= 1000:
        return "lowpower"
    if freq_mhz <= 2000:
        return "balanced"
    return "perf"


def parse_orfs_report(log_text: str) -> tuple[Optional[float], Optional[float], Optional[float], Optional[float], Optional[float]]:
    wns_m = re.search(r"wns\s+(?:max\s+)?(-?\d+(?:\.\d+)?)", log_text, re.IGNORECASE)
    fmax_m = re.search(r"(\d+(?:\.\d+)?)\s*MHz", log_text)
    # OpenROAD `report_power` columns: Group  Internal  Switching  Leakage  Total  (in Watts)
    tot_row = re.search(
        r"^Total\s+(\S+)\s+(\S+)\s+(\S+)\s+(\S+)",
        log_text,
        re.MULTILINE,
    )
    clk_row = re.search(
        r"^Clock\s+(\S+)\s+(\S+)\s+(\S+)\s+(\S+)",
        log_text,
        re.MULTILINE,
    )

    def _to_mw(val: Optional[str]) -> Optional[float]:
        if not val:
            return None
        try:
            return float(val) * 1000.0
        except ValueError:
            return None

    total_mw = _to_mw(tot_row.group(4)) if tot_row else None
    leak_mw = _to_mw(tot_row.group(3)) if tot_row else None
    clock_mw = _to_mw(clk_row.group(4)) if clk_row else None

    return (
        float(fmax_m.group(1)) if fmax_m else None,
        float(wns_m.group(1)) if wns_m else None,
        total_mw,
        clock_mw,
        leak_mw,
    )


def format_markdown(points: List[SweepPoint]) -> str:
    lines = [
        "# ASAP7 Vt x Frequency Pareto Table (Track 7.2a)",
        "",
        "| Level | Vt | Target MHz | Period (ps) | Profile | Fmax (MHz) | WNS (ps) | Total (mW) | Clock (mW) | Leak (mW) | MHz/mW | 256c (W) | 1K (W) | USB-PD |",
        "|---|---|---:|---:|---|---:|---:|---:|---:|---:|---:|---:|---:|---|",
    ]
    for p in points:
        def fmt(v: Optional[float], prec: int = 2) -> str:
            return "-" if v is None else f"{v:.{prec}f}"
        lines.append(
            f"| {p.level} | {p.vt} | {p.target_mhz} | {p.period_ps} | {p.profile} "
            f"| {fmt(p.fmax_mhz)} | {fmt(p.wns_ps, 1)} | {fmt(p.total_mw)} "
            f"| {fmt(p.clock_mw)} | {fmt(p.leakage_mw, 3)} | {fmt(p.mhz_per_mw)} "
            f"| {fmt(p.proj_256_w)} | {fmt(p.proj_1k_w)} | {p.pd_verdict} |"
        )
    return "\n".join(lines) + "\n"


def main() -> int:
    parser = argparse.ArgumentParser(description="ASAP7 Vt x Frequency Pareto sweep driver")
    parser.add_argument("--level", choices=("tile", "supertile", "both"), default="tile")
    parser.add_argument("--vts", default=",".join(DEFAULT_VTS))
    parser.add_argument("--freqs-mhz", default=",".join(str(f) for f in DEFAULT_FREQS_MHZ))
    parser.add_argument("--csv-out", default="build/asic/asap7_pareto.csv")
    parser.add_argument("--md-out", default="build/asic/asap7_pareto.md")
    parser.add_argument("--execute", action="store_true", help="Run ORFS Docker sweeps (default: dry-run)")
    args = parser.parse_args()

    levels = ["tile", "supertile"] if args.level == "both" else [args.level]
    vts = [v.strip() for v in args.vts.split(",") if v.strip()]
    freqs = [int(f.strip()) for f in args.freqs_mhz.split(",") if f.strip()]

    points: List[SweepPoint] = []
    for level in levels:
        meta = DESIGN_META[level]
        target = "asap7-node256-tile-flow" if level == "tile" else "asap7-supertile16-flow"
        for vt in vts:
            for f_mhz in freqs:
                period_ps = round(1_000_000 / f_mhz)
                profile = profile_for_freq(f_mhz)
                pt = SweepPoint(
                    level=level,
                    vt=vt,
                    target_mhz=f_mhz,
                    period_ps=period_ps,
                    profile=profile,
                )
                cmd = [
                    "make",
                    target,
                    f"POWER_PROFILE={profile}",
                    f"ASAP7_VT_MODE={vt}",
                    f"CLOCK_PERIOD={period_ps}",
                ]
                if not args.execute:
                    print(f"[DRY-RUN] {' '.join(cmd)}  # {meta['config']}")
                else:
                    print(f"[RUN] {' '.join(cmd)}", flush=True)
                    subprocess.run(cmd, cwd=REPO_ROOT, check=True)
                    log_path = os.path.join(
                        REPO_ROOT,
                        "build", "asic", "orfs", "logs", "asap7",
                        meta["nickname"], "base", "6_report.log",
                    )
                    if os.path.exists(log_path):
                        with open(log_path, "r", encoding="utf-8", errors="replace") as fh:
                            pt.fmax_mhz, pt.wns_ps, pt.total_mw, pt.clock_mw, pt.leakage_mw = parse_orfs_report(fh.read())
                points.append(pt)

    os.makedirs(os.path.dirname(os.path.abspath(args.csv_out)), exist_ok=True)
    with open(args.csv_out, "w", newline="", encoding="utf-8") as cf:
        writer = csv.writer(cf)
        writer.writerow([
            "level", "vt", "target_mhz", "period_ps", "profile",
            "fmax_mhz", "wns_ps", "total_mw", "clock_mw", "leakage_mw",
            "mw_per_core", "mhz_per_mw", "proj_256_w", "proj_1k_w", "pd_verdict",
        ])
        for p in points:
            writer.writerow([
                p.level, p.vt, p.target_mhz, p.period_ps, p.profile,
                p.fmax_mhz, p.wns_ps, p.total_mw, p.clock_mw, p.leakage_mw,
                p.mw_per_core, p.mhz_per_mw, p.proj_256_w, p.proj_1k_w, p.pd_verdict,
            ])

    md = format_markdown(points)
    with open(args.md_out, "w", encoding="utf-8") as mf:
        mf.write(md)

    print(f"Wrote {len(points)} sweep points to {args.csv_out} and {args.md_out}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
