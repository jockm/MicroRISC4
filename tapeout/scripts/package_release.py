#!/usr/bin/env python3
"""
MicroRISC4 Shuttle Tapeout Signoff Auditor & Release Packager (Track N.1).

Audits candidate ORFS configs, checks ASIC RTL for forbidden FPGA primitives,
parses ORFS signoff reports (DRC, timing, area, antenna, LEC), prints exact
foundry KLayout-DRC / netgen-LVS / multi-corner STA signoff commands, and
packages frozen release bundles under `tapeout/releases/<target>/` with a
deterministic `manifest.json` and `SHA256SUMS.txt`.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import shutil
import subprocess
import sys
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parents[2]
ORFS_ROOT = REPO_ROOT / "build" / "asic" / "orfs"
RELEASES_ROOT = REPO_ROOT / "tapeout" / "releases"

FORBIDDEN_ASIC_PATTERNS = (
    ("EHXPLLL", re.compile(r"\bEHXPLLL\b")),
    ("ODDRX1F", re.compile(r"\bODDRX1F\b")),
    ("ram_style", re.compile(r"\bram_style\b")),
    ("syn_useioff", re.compile(r"\bsyn_useioff\b")),
    ("$readmemh", re.compile(r"\$readmemh\b")),
)


@dataclass(frozen=True)
class TapeoutTarget:
    name: str
    top_module: str
    platform: str
    design_nickname: str
    config_mk: str
    constraint_sdc: str
    rtl_files: tuple[str, ...]
    extra_sources: tuple[str, ...]
    sim_target: str
    flow_target: str
    gls_target: str
    clock_ns: float
    die_desc: str
    child_macro_nick: str | None = None


TARGETS: dict[str, TapeoutTarget] = {
    "tt_um_mr4_sky130hd": TapeoutTarget(
        name="tt_um_mr4_sky130hd",
        top_module="tt_um_mr4",
        platform="sky130hd",
        design_nickname="tt_um_mr4",
        config_mk="asic/mr4_tiny/config.mk",
        constraint_sdc="asic/mr4_tiny/constraint.sdc",
        rtl_files=("build/asic_tiny/tt_um_mr4.sv",),
        extra_sources=(
            "asic/mr4_tiny/tb_tt_um_mr4.sv",
            "asic/mr4_tiny/tiny_payload.asm",
        ),
        sim_target="make tiny-sim TINY_PLATFORM=sky130hd",
        flow_target="make tiny-flow TINY_PLATFORM=sky130hd",
        gls_target="make tiny-gls TINY_PLATFORM=sky130hd",
        clock_ns=20.0,
        die_desc="331.66 x 225.76 um (0.0749 mm^2, TT 2x2 Sky130 tile)",
    ),
    "tt_um_mr4_sg13g2": TapeoutTarget(
        name="tt_um_mr4_sg13g2",
        top_module="tt_um_mr4",
        platform="ihp-sg13g2",
        design_nickname="tt_um_mr4",
        config_mk="asic/mr4_tiny/config.mk",
        constraint_sdc="asic/mr4_tiny/constraint.sdc",
        rtl_files=("build/asic_tiny/tt_um_mr4.sv",),
        extra_sources=(
            "asic/mr4_tiny/tb_tt_um_mr4.sv",
            "asic/mr4_tiny/tiny_payload.asm",
        ),
        sim_target="make tiny-sim TINY_PLATFORM=ihp-sg13g2",
        flow_target="make tiny-flow TINY_PLATFORM=ihp-sg13g2",
        gls_target="make tiny-gls TINY_PLATFORM=ihp-sg13g2",
        clock_ns=20.0,
        die_desc="629.28 x 313.74 um (0.1974 mm^2, TT 3x2 IHP SG13G2 tile)",
    ),
    "mr4_quad_top_sram_sg13g2": TapeoutTarget(
        name="mr4_quad_top_sram_sg13g2",
        top_module="mr4_quad_top",
        platform="ihp-sg13g2",
        design_nickname="mr4_quad_top_sram",
        config_mk="asic/mr4_quad_sram/config.mk",
        constraint_sdc="asic/mr4_quad_sram/constraint.sdc",
        rtl_files=(
            "build/asic_tile_sram/mr4_tile.sv",
            "build/asic_tile_sram/mr4_quad_top.sv",
        ),
        extra_sources=(
            "asic/mr4_quad_sram/pdn_ihp_sg13g2.tcl",
            "asic/mr4_quad_sram/tb_mr4_quad_sram.sv",
            "asic/mr4_tile_sram/config.mk",
            "asic/mr4_tile_sram/constraint.sdc",
        ),
        sim_target="make asic-quad-sram-sim ASIC_SRAM_PLATFORM=ihp-sg13g2",
        flow_target="make asic-tile-sram-flow asic-quad-sram-flow ASIC_SRAM_PLATFORM=ihp-sg13g2",
        gls_target="make asic-quad-sram-gls ASIC_SRAM_PLATFORM=ihp-sg13g2",
        clock_ns=10.0,
        die_desc="1850 x 1850 um (3.42 mm^2, 4x mr4_tile + 8x 1P hard SRAM)",
        child_macro_nick="mr4_tile_sram",
    ),
}


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def git_head_info() -> dict[str, str]:
    info: dict[str, str] = {"commit": "unknown", "branch": "unknown"}
    try:
        info["commit"] = subprocess.check_output(
            ["git", "rev-parse", "HEAD"], cwd=REPO_ROOT, text=True
        ).strip()
        info["branch"] = subprocess.check_output(
            ["git", "rev-parse", "--abbrev-ref", "HEAD"], cwd=REPO_ROOT, text=True
        ).strip()
    except Exception:
        pass
    return info


def scan_rtl_cleanliness(rtl_path: Path) -> list[str]:
    if not rtl_path.is_file():
        return []
    text = rtl_path.read_text(encoding="utf-8", errors="replace")
    hits: list[str] = []
    for label, pat in FORBIDDEN_ASIC_PATTERNS:
        if pat.search(text):
            hits.append(f"{rtl_path.relative_to(REPO_ROOT)}: forbidden FPGA primitive/construct `{label}`")
    return hits


def inspect_orfs_metrics(target: TapeoutTarget) -> dict[str, Any]:
    res_dir = ORFS_ROOT / "results" / target.platform / target.design_nickname / "base"
    rep_dir = ORFS_ROOT / "reports" / target.platform / target.design_nickname / "base"
    log_dir = ORFS_ROOT / "logs" / target.platform / target.design_nickname / "base"

    artifacts = {}
    for fname in ("6_final.gds", "6_final.v", "6_final.spef", "6_final.sdc", "6_final.odb"):
        p = res_dir / fname
        artifacts[fname] = str(p.relative_to(REPO_ROOT)) if p.is_file() else None

    metrics: dict[str, Any] = {
        "results_present": (res_dir / "6_final.gds").is_file(),
        "artifacts": artifacts,
        "drc_violations": None,
        "wns_ns": None,
        "tns_ns": None,
        "fmax_mhz": None,
        "design_area_um2": None,
        "lec_passed": None,
        "antenna_violations": None,
    }

    # Parse 6_report.json if present
    rep_json = log_dir / "6_report.json"
    if rep_json.is_file():
        try:
            data = json.loads(rep_json.read_text(encoding="utf-8"))
            wns = data.get("finish__timing__setup__ws")
            tns = data.get("finish__timing__setup__tns")
            area = data.get("finish__design__instance__area")
            drc = data.get("detailedroute__route__drc_errors")
            metrics["wns_ns"] = wns
            metrics["tns_ns"] = tns
            metrics["design_area_um2"] = area
            if wns is not None:
                eff_period = target.clock_ns - float(wns)
                if eff_period > 0:
                    metrics["fmax_mhz"] = round(1000.0 / eff_period, 2)
            if drc is not None:
                metrics["drc_violations"] = int(drc)
        except Exception:
            pass

    # Fallback DRC count from 5_2_route.json or 6_final_drc.rpt
    if metrics["drc_violations"] is None:
        route_json = log_dir / "5_2_route.json"
        if route_json.is_file():
            try:
                rdata = json.loads(route_json.read_text(encoding="utf-8"))
                if "detailedroute__route__drc_errors" in rdata:
                    metrics["drc_violations"] = int(rdata["detailedroute__route__drc_errors"])
            except Exception:
                pass
    drc_rpt = rep_dir / "6_final_drc.rpt"
    if drc_rpt.is_file() and metrics["drc_violations"] is None:
        text = drc_rpt.read_text(encoding="utf-8", errors="replace")
        metrics["drc_violations"] = text.count("violation type:")

    # Antenna report
    ant_log = rep_dir / "grt_antennas.log"
    if ant_log.is_file():
        text = ant_log.read_text(encoding="utf-8", errors="replace")
        m = re.search(r"Number of pins violated:\s*(\d+)", text)
        if m:
            metrics["antenna_violations"] = int(m.group(1))

    # LEC report
    lec_log = log_dir / "6_final_lec.log"
    if lec_log.is_file():
        text = lec_log.read_text(encoding="utf-8", errors="replace")
        if "Equivalence successfully proven!" in text or "passed lec test" in text.lower():
            metrics["lec_passed"] = True
        elif "ERROR" in text or "FAIL" in text:
            metrics["lec_passed"] = False

    return metrics


def format_signoff_commands(target: TapeoutTarget) -> list[str]:
    res_rel = f"build/asic/orfs/results/{target.platform}/{target.design_nickname}/base"
    rep_rel = f"build/asic/orfs/reports/{target.platform}/{target.design_nickname}/base"
    cmds = [
        f"# 1. Preflight & 4-state RTL verification ({target.name})",
        f"python3 tools/check_orfs_config.py {target.config_mk}",
        target.sim_target,
        "",
        f"# 2. ORFS P&R closure + post-route Gate-Level Simulation ({target.name})",
        target.flow_target,
        target.gls_target,
        "",
        f"# 3. External Foundry KLayout DRC & netgen LVS (via hpretl/iic-osic-tools Docker)",
    ]
    if target.platform == "ihp-sg13g2":
        cmds.extend([
            "MSYS_NO_PATHCONV=1 docker run --rm -v \"$(pwd):/work/mr4\" hpretl/iic-osic-tools:latest bash -c \\",
            f"  'klayout -b -r $PDK_ROOT/ihp-sg13g2/libs.tech/klayout/tech/drc/sg13g2_maximal.lydrc \\",
            f"    -rd in_gds=/work/mr4/{res_rel}/6_final.gds \\",
            f"    -rd report_file=/work/mr4/{rep_rel}/klayout_sg13g2_drc.lyrdb'",
            "MSYS_NO_PATHCONV=1 docker run --rm -v \"$(pwd):/work/mr4\" hpretl/iic-osic-tools:latest bash -c \\",
            f"  'netgen -batch lvs \"/work/mr4/{res_rel}/6_final.v {target.top_module}\" \\",
            f"    \"/work/mr4/{res_rel}/6_final_extracted.spice {target.top_module}\" \\",
            f"    $PDK_ROOT/ihp-sg13g2/libs.tech/netgen/ihp-sg13g2_setup.tcl \\",
            f"    /work/mr4/{rep_rel}/netgen_lvs.rpt'",
        ])
    else:
        cmds.extend([
            "MSYS_NO_PATHCONV=1 docker run --rm -v \"$(pwd):/work/mr4\" hpretl/iic-osic-tools:latest bash -c \\",
            f"  'magic -dnull -noconsole -rcfile $PDK_ROOT/sky130A/libs.tech/magic/sky130A.magicrc <<EOF",
            f"gds read /work/mr4/{res_rel}/6_final.gds",
            f"load {target.top_module}",
            "drc euclidean on; drc check; drc catchup; drc count total",
            "extract all; ext2spice lvs; ext2spice -o /work/mr4/" + rep_rel + "/magic_extracted.spice",
            "quit -noprompt",
            "EOF'",
            "MSYS_NO_PATHCONV=1 docker run --rm -v \"$(pwd):/work/mr4\" hpretl/iic-osic-tools:latest bash -c \\",
            f"  'netgen -batch lvs \"/work/mr4/{res_rel}/6_final.v {target.top_module}\" \\",
            f"    \"/work/mr4/{rep_rel}/magic_extracted.spice {target.top_module}\" \\",
            f"    $PDK_ROOT/sky130A/libs.tech/netgen/sky130A_setup.tcl \\",
            f"    /work/mr4/{rep_rel}/netgen_lvs.rpt'",
        ])
    cmds.extend([
        "",
        f"# 4. Freeze signed-off tapeout bundle with SHA-256 manifest",
        f"python3 tapeout/scripts/package_release.py --target {target.name}",
    ])
    return cmds


def verify_target(target: TapeoutTarget) -> tuple[bool, list[str], dict[str, Any]]:
    errors: list[str] = []

    for rel in (target.config_mk, target.constraint_sdc, *target.extra_sources):
        if not (REPO_ROOT / rel).is_file():
            errors.append(f"Missing required tapeout source file: {rel}")

    # Run ORFS config preflight on target config
    proc = subprocess.run(
        [sys.executable, str(REPO_ROOT / "tools" / "check_orfs_config.py"), target.config_mk],
        cwd=REPO_ROOT,
        capture_output=True,
        text=True,
    )
    if proc.returncode != 0:
        errors.append(f"check_orfs_config.py failed for {target.config_mk}:\n{proc.stdout}{proc.stderr}")

    # Scan generated ASIC RTL if present on disk
    rtl_checked = 0
    for rel in target.rtl_files:
        p = REPO_ROOT / rel
        if p.is_file():
            rtl_checked += 1
            errors.extend(scan_rtl_cleanliness(p))

    metrics = inspect_orfs_metrics(target)
    metrics["rtl_files_checked"] = rtl_checked
    if metrics["drc_violations"] is not None and metrics["drc_violations"] != 0:
        errors.append(f"Non-zero DRC violations in ORFS report: {metrics['drc_violations']}")
    if metrics["lec_passed"] is False:
        errors.append("6_final_lec reported failure")

    return (len(errors) == 0), errors, metrics


def package_target(target: TapeoutTarget, require_gds: bool) -> int:
    ok, errors, metrics = verify_target(target)
    if not ok:
        print(f"[FAIL] Pre-packaging audit failed for {target.name}:", file=sys.stderr)
        for e in errors:
            print(f"  - {e}", file=sys.stderr)
        return 1

    if require_gds and not metrics["results_present"]:
        print(
            f"[FAIL] Final GDSII not found for {target.name}. Run:\n  {target.flow_target}",
            file=sys.stderr,
        )
        return 1

    out_dir = RELEASES_ROOT / target.name
    if out_dir.exists():
        shutil.rmtree(out_dir)
    (out_dir / "config").mkdir(parents=True, exist_ok=True)
    (out_dir / "rtl").mkdir(parents=True, exist_ok=True)
    (out_dir / "artifacts").mkdir(parents=True, exist_ok=True)

    copied: list[Path] = []

    def copy_into(src: Path, subdir: str, rel_subpath: str | None = None) -> None:
        if src.is_file():
            dst = out_dir / subdir / (rel_subpath if rel_subpath else src.name)
            dst.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(src, dst)
            if dst not in copied:
                copied.append(dst)

    def copy_config(rel: str) -> None:
        p = REPO_ROOT / rel
        rel_cfg = rel[len("asic/"):] if rel.startswith("asic/") else p.name
        copy_into(p, "config", rel_cfg)

    copy_config(target.config_mk)
    copy_config(target.constraint_sdc)
    for rel in target.extra_sources:
        copy_config(rel)
    for rel in target.rtl_files:
        copy_into(REPO_ROOT / rel, "rtl")

    # Copy closed ORFS artifacts if present
    res_dir = ORFS_ROOT / "results" / target.platform / target.design_nickname / "base"
    for fname in ("6_final.gds", "6_final.v", "6_final.spef", "6_final.sdc"):
        copy_into(res_dir / fname, "artifacts")
    for pat in ("*.lef", "*.lib"):
        for p in sorted(res_dir.glob(pat)):
            copy_into(p, "artifacts")

    # Write signoff command script inside bundle (always LF line endings)
    signoff_sh = out_dir / "run_signoff.sh"
    with signoff_sh.open("w", encoding="utf-8", newline="\n") as f:
        f.write("#!/usr/bin/env bash\nset -euo pipefail\n\n")
        f.write("\n".join(format_signoff_commands(target)) + "\n")
    signoff_sh.chmod(0o755)
    copied.append(signoff_sh)

    # Write manifest.json (always LF + POSIX paths)
    manifest = {
        "target": target.name,
        "top_module": target.top_module,
        "platform": target.platform,
        "design_nickname": target.design_nickname,
        "die": target.die_desc,
        "clock_period_ns": target.clock_ns,
        "git": git_head_info(),
        "signoff_metrics": metrics,
        "files": {
            p.relative_to(out_dir).as_posix(): {
                "size_bytes": p.stat().st_size,
                "sha256": sha256_file(p),
            }
            for p in sorted(copied)
        },
    }
    manifest_path = out_dir / "manifest.json"
    with manifest_path.open("w", encoding="utf-8", newline="\n") as f:
        f.write(json.dumps(manifest, indent=2) + "\n")

    # Write SHA256SUMS.txt (always LF + POSIX forward slashes so sha256sum -c works on MINGW64/macOS/Linux)
    sums_lines = [
        f"{sha256_file(p)}  {p.relative_to(out_dir).as_posix()}"
        for p in sorted([*copied, manifest_path])
    ]
    with (out_dir / "SHA256SUMS.txt").open("w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(sums_lines) + "\n")

    status = "COMPLETE (GDSII included)" if metrics["results_present"] else "STAGED (configs/RTL frozen; run ORFS flow to attach GDSII)"
    print(f"[PASS] Packaged {target.name} -> {out_dir.relative_to(REPO_ROOT)} [{status}]")
    print(f"       Files: {len(copied) + 1} checksummed in SHA256SUMS.txt")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description="MicroRISC4 Tapeout Signoff Auditor & Release Packager")
    ap.add_argument(
        "--target",
        choices=sorted(TARGETS.keys()),
        help="Tapeout candidate to audit/package (default: all targets in --verify-only mode)",
    )
    ap.add_argument(
        "--verify-only",
        action="store_true",
        help="Audit configs, RTL cleanliness, and existing ORFS signoff reports without writing release files",
    )
    ap.add_argument(
        "--print-signoff-cmds",
        action="store_true",
        help="Print exact Docker KLayout-DRC, Magic/netgen-LVS, and GLS signoff commands",
    )
    ap.add_argument(
        "--require-gds",
        action="store_true",
        help="Fail packaging unless closed 6_final.gds is present in build/asic/orfs/results/",
    )
    args = ap.parse_args()

    selected = [TARGETS[args.target]] if args.target else list(TARGETS.values())

    if args.print_signoff_cmds:
        for t in selected:
            print("\n".join(format_signoff_commands(t)))
            print()
        return 0

    if args.verify_only:
        all_ok = True
        for t in selected:
            ok, errors, metrics = verify_target(t)
            gds_state = "GDS present" if metrics["results_present"] else "no local GDS yet"
            rtl_state = f"{metrics['rtl_files_checked']}/{len(t.rtl_files)} RTL scanned"
            if ok:
                print(f"[PASS] {t.name:28s} ({t.platform:10s} | {rtl_state} | {gds_state})")
            else:
                all_ok = False
                print(f"[FAIL] {t.name}")
                for e in errors:
                    print(f"       - {e}")
        return 0 if all_ok else 1

    if not args.target:
        ap.error("--target is required when packaging a release (or pass --verify-only)")
    return package_target(TARGETS[args.target], require_gds=args.require_gds)


if __name__ == "__main__":
    raise SystemExit(main())
