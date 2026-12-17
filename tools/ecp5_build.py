#!/usr/bin/env python3
import argparse
import os
import re
import subprocess
import sys


def run_cmd(cmd, cwd):
    res = subprocess.run(cmd, cwd=cwd, text=True)
    if res.returncode != 0:
        sys.exit(res.returncode)


def main():
    parser = argparse.ArgumentParser(description="Run Yosys -> nextpnr-ecp5 -> ecppack")
    parser.add_argument("--bld-dir", required=True)
    parser.add_argument("--sv", required=True)
    parser.add_argument("--top", required=True)
    parser.add_argument("--json-out", required=True)
    parser.add_argument("--config-out", required=True)
    parser.add_argument("--bit-out", required=True)
    parser.add_argument("--lpf", required=True)
    parser.add_argument("--device", required=True)
    parser.add_argument("--package", required=True)
    parser.add_argument("--freq", required=True)
    parser.add_argument("--yosys-log", required=True)
    parser.add_argument("--nextpnr-log", required=True)
    parser.add_argument("--speed", default="")
    parser.add_argument("--chparam", default="")
    parser.add_argument("--timing-flags", action="store_true")
    parser.add_argument("--resource-regex", default="DP16KD|LUT4|TRELLIS_FF")
    parser.add_argument("--resource-tail", type=int, default=5)
    parser.add_argument("--yosys", default="yosys")
    parser.add_argument("--nextpnr", default="nextpnr-ecp5")
    parser.add_argument("--ecppack", default="ecppack")
    args = parser.parse_args()

    os.makedirs(args.bld_dir, exist_ok=True)
    cwd = os.getcwd()
    lpf_abs = args.lpf if os.path.isabs(args.lpf) else os.path.join(cwd, args.lpf)
    sv_arg = args.sv if os.path.isabs(args.sv) else os.path.relpath(
        args.sv if os.path.exists(args.sv) else os.path.join(args.bld_dir, args.sv),
        args.bld_dir,
    )

    chparam_cmd = f"chparam -set {args.chparam} {args.top}; " if args.chparam else ""
    yosys_script = f"read_verilog -sv {sv_arg}; {chparam_cmd}synth_ecp5 -top {args.top} -json {args.json_out}"
    run_cmd([args.yosys, "-q", "-l", args.yosys_log, "-p", yosys_script], cwd=args.bld_dir)

    yosys_log_path = os.path.join(args.bld_dir, args.yosys_log)
    if os.path.isfile(yosys_log_path):
        pat = re.compile(args.resource_regex)
        matched = [line.rstrip() for line in open(yosys_log_path, encoding="utf-8", errors="ignore") if pat.search(line)]
        for line in matched[-args.resource_tail:]:
            print(line)

    np_cmd = [
        args.nextpnr, "-q", f"--{args.device}", "--package", args.package,
    ]
    if args.speed:
        np_cmd.extend(["--speed", args.speed])
    np_cmd.extend([
        "--lpf", lpf_abs,
        "--json", args.json_out,
        "--textcfg", args.config_out,
        "--freq", str(args.freq),
        "-l", args.nextpnr_log,
    ])
    if args.timing_flags:
        np_cmd.extend(["--placer-heap-timingweight", "25", "--placer-heap-critexp", "3"])

    run_cmd(np_cmd, cwd=args.bld_dir)
    run_cmd([args.ecppack, "--compress", args.config_out, args.bit_out], cwd=args.bld_dir)

    np_log_path = os.path.join(args.bld_dir, args.nextpnr_log)
    if os.path.isfile(np_log_path):
        fmax_lines = [
            line.rstrip() for line in open(np_log_path, encoding="utf-8", errors="ignore")
            if "Max frequency for clock" in line
        ]
        if fmax_lines:
            print(fmax_lines[-1])


if __name__ == "__main__":
    main()
