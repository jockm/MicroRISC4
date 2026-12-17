#!/usr/bin/env python3
import argparse
import os
import sys


def main():
    parser = argparse.ArgumentParser(description="Show Fmax and critical path from nextpnr.log")
    parser.add_argument("log_file")
    parser.add_argument("--missing-hint", default="run build first")
    args = parser.parse_args()

    if not os.path.isfile(args.log_file):
        print(f"[FAIL] {args.log_file} not found: {args.missing_hint}.", file=sys.stderr)
        sys.exit(1)

    lines = open(args.log_file, encoding="utf-8", errors="ignore").read().splitlines()
    fmax_lines = [l for l in lines if "Max frequency for clock" in l]
    if fmax_lines:
        print(fmax_lines[-1])

    in_path = False
    for line in lines:
        if "Critical path report for clock" in line:
            in_path = True
            continue
        if in_path:
            if line.strip() == "Info:":
                break
            parts = line.split()
            if len(parts) >= 6 and parts[1] in ("clk-to-q", "logic", "routing", "setup"):
                n = parts[5]
                if len(n) > 90:
                    n = n[:90] + "..."
                print(f"{parts[1]:<9} {parts[2]:>6} {parts[3]:>7}  {n}")


if __name__ == "__main__":
    main()
