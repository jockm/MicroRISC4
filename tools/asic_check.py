#!/usr/bin/env python3
import argparse
import os
import re
import subprocess
import sys


FORBIDDEN_RE = re.compile(r"EHXPLLL|ODDRX1F|ram_style|syn_useioff|\$readmemh")


def main():
    parser = argparse.ArgumentParser(description="Check ASIC RTL for forbidden primitives & run Yosys check")
    parser.add_argument("--sv", nargs="+", required=True)
    parser.add_argument("--top", required=True)
    parser.add_argument("--log", required=True)
    parser.add_argument("--tail", type=int, default=25)
    parser.add_argument("--synth", action="store_true")
    parser.add_argument("--yosys", default="yosys")
    args = parser.parse_args()

    for sv_file in args.sv:
        with open(sv_file, encoding="utf-8", errors="ignore") as f:
            for idx, line in enumerate(f, 1):
                if FORBIDDEN_RE.search(line):
                    print(f"[FAIL] Forbidden primitive or $readmemh in {sv_file}:{idx}: {line.rstrip()}", file=sys.stderr)
                    sys.exit(1)

    os.makedirs(os.path.dirname(os.path.abspath(args.log)), exist_ok=True)
    sv_list = " ".join(args.sv)
    synth_step = f"; synth -top {args.top}" if args.synth else ""
    yosys_cmd = f"read_verilog -sv -DSYNTHESIS {sv_list}; hierarchy -check -top {args.top}; proc; opt; check -assert{synth_step}; stat"

    res = subprocess.run([args.yosys, "-l", args.log, "-p", yosys_cmd], capture_output=True, text=True)
    out_lines = (res.stdout or "").splitlines()
    for line in out_lines[-args.tail:]:
        print(line)
    if res.returncode != 0:
        sys.exit(res.returncode)


if __name__ == "__main__":
    main()
