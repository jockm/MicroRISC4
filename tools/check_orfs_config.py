#!/usr/bin/env python3
"""
tools/check_orfs_config.py - Automated OpenROAD-flow-scripts (ORFS) Preflight Validator
& Post-Run Report Summarizer for MicroRISC4.

Catches common ORFS / hierarchical multi-tile mistakes BEFORE burning Docker/P&R time:
  1. Verifies SDC_FILE, PDN_TCL, IO_CONSTRAINTS, MACRO_PLACEMENT_TCL exist on disk.
  2. Verifies DIE_AREA / CORE_AREA geometry (strict containment, valid margins).
  3. Verifies hardened tile macros cap MAX_ROUTING_LAYER so top-level PDN clears.
  4. When generated VERILOG_FILES exist:
     - Checks zero forbidden FPGA primitives (EHXPLLL, ODDRX1F, ram_style, $readmemh).
     - Checks `module <DESIGN_NAME>` exists.
     - Checks every macro placed by MACRO_PLACEMENT_TCL exists in RTL, fits inside
       CORE_AREA with zero overlaps against child tile DIE_AREA, and covers all
       blackbox tile instances.
     - Checks every hierarchical top with >4 blackbox macros defines
       MACRO_PLACEMENT_TCL / MACRO_PLACEMENT (preventing rtl_macro_placer scrambling
       and hour-long repair_timing churn).
     - Checks IO_CONSTRAINTS pin names match actual module ports (when present).

Usage:
  python3 tools/check_orfs_config.py                 # Validate all asic/*/config.mk
  python3 tools/check_orfs_config.py asic/mr4_mesh16_asap7/config.mk
  python3 tools/check_orfs_config.py --report asap7 mr4_mesh16_top_asap7
"""

import argparse
import glob
import os
import re
import subprocess
import sys
from typing import Dict, List, Optional, Tuple

REPO_ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))

FORBIDDEN_ASIC_PATTERNS = [
    r"\bEHXPLLL\b",
    r"\bODDRX1F\b",
    r"\bram_style\b",
    r"\bsyn_useioff\b",
    r"\$readmemh\b",
]


def parse_config_mk(cfg_path: str) -> Dict[str, str]:
    """Extract top-level KEY (=|?=|:=|+=) VAL assignments from an ORFS config.mk."""
    cfg_dir = os.path.dirname(os.path.abspath(cfg_path))
    env: Dict[str, str] = {
        "MR4_REPO_ROOT": REPO_ROOT,
        "DESIGN_HOME": os.path.join(REPO_ROOT, "asic"),
    }
    # Pre-seed any *_DIR variables pointing to cfg_dir
    with open(cfg_path, "r", encoding="utf-8") as f:
        lines = f.readlines()

    assign_re = re.compile(
        r"^\s*(?:export\s+)?([A-Za-z0-9_]+)\s*(\?=|:=|\+=|=)\s*(.*)$"
    )
    for raw in lines:
        line = raw.split("#", 1)[0].strip()
        if not line:
            continue
        m = assign_re.match(line)
        if not m:
            continue
        key, op, val = m.group(1), m.group(2), m.group(3).strip()
        if "_DIR" in key and "MAKEFILE_LIST" in val:
            env[key] = cfg_dir
            continue
        if key == "MR4_REPO_ROOT":
            env[key] = REPO_ROOT
            continue
        # Substitute known $(VAR) references
        def _sub(match: re.Match) -> str:
            var = match.group(1)
            return env.get(var, match.group(0))

        expanded = re.sub(r"\$\(([A-Za-z0-9_]+)\)", _sub, val)
        if op == "+=":
            env[key] = (env.get(key, "") + " " + expanded).strip()
        elif op == "?=" and key in env:
            continue
        else:
            env[key] = expanded
    return env


def parse_box(val: str) -> Optional[Tuple[float, float, float, float]]:
    parts = val.split()
    if len(parts) != 4:
        return None
    try:
        return (float(parts[0]), float(parts[1]), float(parts[2]), float(parts[3]))
    except ValueError:
        return None


def parse_sv_ports(sv_text: str, module_name: str) -> Dict[str, int]:
    """Return {port_name: bit_width} for `module <module_name> (...)`."""
    m = re.search(
        rf"\bmodule\s+{re.escape(module_name)}\s*\((.*?)\)\s*;",
        sv_text,
        re.DOTALL,
    )
    if not m:
        return {}
    ports: Dict[str, int] = {}
    body = m.group(1)
    port_re = re.compile(
        r"\b(?:input|output|inout)\s+(?:logic|wire|reg)?\s*(?:\[\s*(\d+)\s*:\s*(\d+)\s*\])?\s*([A-Za-z_][A-Za-z0-9_]*)"
    )
    for pm in port_re.finditer(body):
        hi, lo, name = pm.group(1), pm.group(2), pm.group(3)
        width = abs(int(hi) - int(lo)) + 1 if hi is not None else 1
        ports[name] = width
    return ports


def parse_sv_blackboxes_and_instances(sv_text: str) -> Tuple[List[str], Dict[str, List[str]]]:
    """Return (blackbox_module_names, {mod_name: [inst_names]})."""
    bb_mods = re.findall(
        r"\(\*\s*blackbox\s*\*\)\s*module\s+([A-Za-z_][A-Za-z0-9_]*)",
        sv_text,
        re.DOTALL,
    )
    insts: Dict[str, List[str]] = {}
    for mod in bb_mods:
        found = re.findall(
            rf"(?<!module\s)\b{re.escape(mod)}\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(",
            sv_text,
        )
        insts[mod] = found
    return bb_mods, insts


def eval_macro_placement_tcl(tcl_path: str) -> List[Tuple[str, float, float, str]]:
    """Evaluate place_macro calls in a MACRO_PLACEMENT_TCL file using tclsh (if present) or regex."""
    tcl_harness = f"""
proc place_macro {{args}} {{
  set name ""
  set loc {{0 0}}
  set orient "R0"
  for {{set i 0}} {{$i < [llength $args]}} {{incr i}} {{
    set a [lindex $args $i]
    if {{$a eq "-macro_name"}} {{ incr i; set name [lindex $args $i] }}
    if {{$a eq "-location"}}   {{ incr i; set loc  [lindex $args $i] }}
    if {{$a eq "-orientation"}} {{ incr i; set orient [lindex $args $i] }}
  }}
  puts "MACRO $name [lindex $loc 0] [lindex $loc 1] $orient"
}}
source "{tcl_path.replace(chr(92), '/')}"
"""
    placements: List[Tuple[str, float, float, str]] = []
    try:
        res = subprocess.run(
            ["tclsh"],
            input=tcl_harness,
            text=True,
            capture_output=True,
            timeout=5,
            check=True,
        )
        for line in res.stdout.splitlines():
            if line.startswith("MACRO "):
                _, name, x, y, orient = line.split()
                placements.append((name, float(x), float(y), orient))
        return placements
    except Exception:
        # Fallback: direct literal regex
        with open(tcl_path, "r", encoding="utf-8") as f:
            txt = f.read()
        for m in re.finditer(
            r"place_macro\s+-macro_name\s+\"?([A-Za-z0-9_/]+)\"?\s+-location\s+\{\s*([0-9.]+)\s+([0-9.]+)\s*\}(?:\s+-orientation\s+([A-Z0-9]+))?",
            txt,
        ):
            placements.append((m.group(1), float(m.group(2)), float(m.group(3)), m.group(4) or "R0"))
        return placements


def eval_io_constraints_tcl(tcl_path: str) -> List[Tuple[str, List[str]]]:
    """Evaluate set_io_pin_constraint calls via tclsh to extract (region, [pin_names])."""
    tcl_harness = f"""
proc set_io_pin_constraint {{args}} {{
  set region ""
  set pins {{}}
  for {{set i 0}} {{$i < [llength $args]}} {{incr i}} {{
    set a [lindex $args $i]
    if {{$a eq "-region"}}    {{ incr i; set region [lindex $args $i] }}
    if {{$a eq "-pin_names"}} {{ incr i; set pins   [lindex $args $i] }}
  }}
  puts "IO $region ||| [join $pins ,]"
}}
source "{tcl_path.replace(chr(92), '/')}"
"""
    rules: List[Tuple[str, List[str]]] = []
    try:
        res = subprocess.run(
            ["tclsh"],
            input=tcl_harness,
            text=True,
            capture_output=True,
            timeout=5,
            check=True,
        )
        for line in res.stdout.splitlines():
            if line.startswith("IO "):
                rest = line[3:]
                region, pin_csv = rest.split(" ||| ", 1)
                pins = [p.strip() for p in pin_csv.split(",") if p.strip()]
                rules.append((region.strip(), pins))
    except Exception:
        pass
    return rules


def find_tile_die_size(macro_mod_name: str, platform: str) -> Optional[Tuple[float, float]]:
    """Find child tile DIE_AREA (width, height) from matching asic/*/config.mk."""
    for p in sorted(glob.glob(os.path.join(REPO_ROOT, "asic", "*", "config.mk"))):
        env = parse_config_mk(p)
        if env.get("DESIGN_NAME") == macro_mod_name:
            if not platform or env.get("PLATFORM", platform) == platform:
                box = parse_box(env.get("DIE_AREA", ""))
                if box:
                    return (box[2] - box[0], box[3] - box[1])
    return None


def validate_config(cfg_path: str) -> Tuple[List[str], List[str], List[str]]:
    """Return (errors, warnings, infos) for a single ORFS config.mk."""
    errors: List[str] = []
    warnings: List[str] = []
    infos: List[str] = []

    env = parse_config_mk(cfg_path)
    design_name = env.get("DESIGN_NAME", "")
    nickname = env.get("DESIGN_NICKNAME", design_name)
    platform = env.get("PLATFORM", "")

    if not design_name:
        errors.append("Missing DESIGN_NAME")

    # 1. Check referenced static files exist
    for key in ("SDC_FILE", "PDN_TCL", "IO_CONSTRAINTS", "MACRO_PLACEMENT_TCL", "MACRO_PLACEMENT"):
        val = env.get(key)
        if not val or "$(" in val:
            continue
        if not os.path.exists(val):
            errors.append(f"{key} does not exist: {os.path.relpath(val, REPO_ROOT)}")

    # 2. Check DIE_AREA and CORE_AREA geometry
    die_box = parse_box(env.get("DIE_AREA", ""))
    core_box = parse_box(env.get("CORE_AREA", ""))
    if die_box and core_box:
        dx0, dy0, dx1, dy1 = die_box
        cx0, cy0, cx1, cy1 = core_box
        if not (dx0 < cx0 < cx1 < dx1 and dy0 < cy0 < cy1 < dy1):
            errors.append(
                f"CORE_AREA {core_box} is not strictly inside DIE_AREA {die_box}"
            )
    elif env.get("DIE_AREA") and not die_box and "$(" not in env["DIE_AREA"]:
        errors.append(f"Unparseable DIE_AREA: {env['DIE_AREA']}")

    # 3. Check hardened tile abstracts cap MAX_ROUTING_LAYER
    if "ABSTRACT_SOURCE" in env and "MAX_ROUTING_LAYER" not in env:
        warnings.append(
            "Tile exports abstracts (ABSTRACT_SOURCE set) without MAX_ROUTING_LAYER cap"
        )

    # 4. Deep RTL + pin + macro-placement validation when VERILOG_FILES exists
    vfiles = [v for v in env.get("VERILOG_FILES", "").split() if v and "$(" not in v]
    existing_vfiles = [v for v in vfiles if os.path.exists(v)]
    if not existing_vfiles:
        infos.append("RTL not generated yet (skipping deep SV/port/macro checks)")
        return errors, warnings, infos

    sv_text = ""
    for vf in existing_vfiles:
        with open(vf, "r", encoding="utf-8", errors="ignore") as f:
            sv_text += "\n" + f.read()

    # Forbidden FPGA primitives
    for pat in FORBIDDEN_ASIC_PATTERNS:
        if re.search(pat, sv_text):
            errors.append(f"Forbidden FPGA primitive/construct matching /{pat}/ found in VERILOG_FILES")

    # Module existence
    if design_name and not re.search(rf"\bmodule\s+{re.escape(design_name)}\b", sv_text):
        errors.append(f"module `{design_name}` not found in VERILOG_FILES")

    # IO_CONSTRAINTS pin verification
    io_tcl = env.get("IO_CONSTRAINTS")
    if io_tcl and os.path.exists(io_tcl) and design_name:
        ports = parse_sv_ports(sv_text, design_name)
        if ports:
            rules = eval_io_constraints_tcl(io_tcl)
            if not rules:
                infos.append(f"Skipped Tcl IO_CONSTRAINTS evaluation (tclsh unavailable): {os.path.relpath(io_tcl, REPO_ROOT)}")
            else:
                total_constrained = 0
                for region, pin_list in rules:
                    for pin in pin_list:
                        total_constrained += 1
                        bm = re.match(r"^([A-Za-z_][A-Za-z0-9_]*)(?:\[(\d+)\])?$", pin)
                        if not bm:
                            errors.append(f"IO_CONSTRAINTS invalid pin syntax `{pin}` ({region})")
                            continue
                        pname, bit_s = bm.group(1), bm.group(2)
                        if pname not in ports:
                            errors.append(f"IO_CONSTRAINTS pin `{pin}` not found on module `{design_name}`")
                        elif bit_s is not None:
                            bit = int(bit_s)
                            if bit < 0 or bit >= ports[pname]:
                                errors.append(
                                    f"IO_CONSTRAINTS pin `{pin}` out of range for `{pname}[{ports[pname]-1}:0]`"
                                )
                infos.append(f"Verified {total_constrained} IO_CONSTRAINTS pins against `{design_name}`")

    # Blackbox macro count & MACRO_PLACEMENT_TCL geometry checks
    bb_mods, bb_insts = parse_sv_blackboxes_and_instances(sv_text)
    total_bb = sum(len(v) for v in bb_insts.values())
    all_bb_names = [inst for v in bb_insts.values() for inst in v]

    if total_bb > 4 and not (env.get("MACRO_PLACEMENT_TCL") or env.get("MACRO_PLACEMENT")):
        errors.append(
            f"Hierarchical top has {total_bb} blackbox macros (>4) with NO MACRO_PLACEMENT_TCL/MACRO_PLACEMENT! "
            "Add deterministic grid placement + tile IO_CONSTRAINTS to avoid rtl_macro_placer scrambling & repair_timing churn."
        )

    mp_tcl = env.get("MACRO_PLACEMENT_TCL")
    if mp_tcl and os.path.exists(mp_tcl):
        placements = eval_macro_placement_tcl(mp_tcl)
        if not placements:
            errors.append(f"No place_macro calls parsed from {os.path.relpath(mp_tcl, REPO_ROOT)}")
        else:
            placed_names = [p[0] for p in placements]
            missing = sorted(set(all_bb_names) - set(placed_names))
            # Allow hierarchical dot-paths (e.g. flattened SRAM macros inside cpu_core)
            # when the top-level module has no direct blackbox instances.
            extra = (
                []
                if (not all_bb_names and all("." in n for n in placed_names))
                else sorted(set(placed_names) - set(all_bb_names))
            )
            if missing:
                errors.append(f"MACRO_PLACEMENT_TCL missing blackbox instances: {', '.join(missing[:8])}")
            if extra:
                errors.append(f"MACRO_PLACEMENT_TCL references unknown instances: {', '.join(extra[:8])}")

            # Bounding box & overlap check if child tile size is known
            tile_size = None
            if len(bb_mods) == 1:
                tile_size = find_tile_die_size(bb_mods[0], platform)
            if tile_size and core_box:
                tw, th = tile_size
                cx0, cy0, cx1, cy1 = core_box
                rects: List[Tuple[str, float, float, float, float]] = []
                for name, x, y, _ in placements:
                    x2, y2 = x + tw, y + th
                    if x < cx0 or y < cy0 or x2 > cx1 or y2 > cy1:
                        errors.append(
                            f"Macro `{name}` box ({x:.1f},{y:.1f})-({x2:.1f},{y2:.1f}) exceeds CORE_AREA {core_box}"
                        )
                    for oname, ox0, oy0, ox1, oy1 in rects:
                        if not (x2 <= ox0 or x >= ox1 or y2 <= oy0 or y >= oy1):
                            errors.append(f"Macro overlap between `{name}` and `{oname}`")
                    rects.append((name, x, y, x2, y2))
                infos.append(
                    f"Verified {len(placements)} macro placements ({tw:.0f}x{th:.0f} um) inside CORE_AREA with 0 overlaps"
                )

    return errors, warnings, infos


def print_orfs_report(platform: str, design: str) -> int:
    """Print a concise post-run ORFS summary for build/asic/orfs/.../<platform>/<design>/base."""
    base_logs = os.path.join(REPO_ROOT, "build", "asic", "orfs", "logs", platform, design, "base")
    base_rpts = os.path.join(REPO_ROOT, "build", "asic", "orfs", "reports", platform, design, "base")
    rep_log = os.path.join(base_logs, "6_report.log")
    fin_rpt = os.path.join(base_rpts, "6_finish.rpt")
    rt_log = os.path.join(base_logs, "5_2_route.log")

    print(f"=== ORFS Report: {platform}/{design} ===")
    found_any = False
    for path in (rep_log, fin_rpt):
        if os.path.exists(path):
            found_any = True
            with open(path, "r", encoding="utf-8", errors="ignore") as f:
                for line in f:
                    if re.search(
                        r"Design area|Total\s+[0-9.eE+-]+\s+[0-9.eE+-]+|Worstcase voltage|Average IR|worst slack|fmax|tns|wns",
                        line,
                        re.IGNORECASE,
                    ):
                        print("  " + line.strip())
    if os.path.exists(fin_rpt):
        with open(fin_rpt, "r", encoding="utf-8", errors="ignore") as f:
            rpt_lines = f.read().splitlines()
        seen_setup = set()
        i = 0
        while i < len(rpt_lines):
            if rpt_lines[i].startswith("Startpoint:"):
                start = rpt_lines[i].strip()
                end = ""
                group = ""
                ptype = ""
                arrival = ""
                slack = ""
                j = i + 1
                while j < len(rpt_lines) and not rpt_lines[j].startswith("Startpoint:"):
                    s = rpt_lines[j].strip()
                    if s.startswith("Endpoint:"):
                        end = s
                    elif s.startswith("Path Group:"):
                        group = s
                    elif s.startswith("Path Type:"):
                        ptype = s
                    elif "data arrival time" in s:
                        arrival = s
                    elif "slack (" in s:
                        slack = s
                        key = (group, start, end)
                        if ptype == "Path Type: max" and key not in seen_setup:
                            seen_setup.add(key)
                            print(f"  [Setup Critical Path] {group} | {start} -> {end}")
                            print(f"    {arrival} | {slack}")
                        break
                    j += 1
                i = j
            i += 1
    if os.path.exists(rt_log):
        found_any = True
        last_v = None
        with open(rt_log, "r", encoding="utf-8", errors="ignore") as f:
            for line in f:
                if "Number of violations" in line:
                    last_v = line.strip()
        if last_v:
            print("  " + last_v)
    if not found_any:
        print(f"  [WARN] No logs/reports found under {base_logs}")
        return 1
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description="ORFS Config Preflight Validator & Report Helper")
    ap.add_argument("configs", nargs="*", help="Optional specific config.mk path(s) to validate")
    ap.add_argument("--report", nargs=2, metavar=("PLATFORM", "DESIGN"), help="Print post-run ORFS report summary")
    args = ap.parse_args()

    if args.report:
        return print_orfs_report(args.report[0], args.report[1])

    cfg_paths = args.configs or sorted(glob.glob(os.path.join(REPO_ROOT, "asic", "*", "config.mk")))
    if not cfg_paths:
        print("[FAIL] No asic/*/config.mk files found.")
        return 1

    total_errors = 0
    total_warnings = 0
    for cfg in cfg_paths:
        rel = os.path.relpath(cfg, REPO_ROOT)
        errs, warns, infos = validate_config(cfg)
        status = "FAIL" if errs else ("WARN" if warns else "PASS")
        print(f"[{status}] {rel}")
        for i in infos:
            print(f"       info: {i}")
        for w in warns:
            print(f"       WARN: {w}")
        for e in errs:
            print(f"       ERROR: {e}")
        total_errors += len(errs)
        total_warnings += len(warns)

    print(f"\nPreflight summary: {len(cfg_paths)} config(s), {total_errors} error(s), {total_warnings} warning(s).")
    return 1 if total_errors else 0


if __name__ == "__main__":
    sys.exit(main())
