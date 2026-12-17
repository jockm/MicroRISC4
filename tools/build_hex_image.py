#!/usr/bin/env python3
import argparse
import os
import subprocess
import sys


def main():
    parser = argparse.ArgumentParser(description="Compile/assemble .a4 or .asm to .hex")
    parser.add_argument("--source", required=True)
    parser.add_argument("--out-hex", required=True)
    parser.add_argument("--out-asm", required=True)
    parser.add_argument("--out-lst", required=True)
    parser.add_argument("--lib-dir", required=True)
    parser.add_argument("--act4c", required=True)
    parser.add_argument("--mr4asm", required=True)
    parser.add_argument("--python", default=sys.executable)
    parser.add_argument("--hw-fpu", action="store_true")
    args = parser.parse_args()

    src_dir = os.path.dirname(os.path.abspath(args.source))
    if args.source.endswith(".a4"):
        c_cmd = [args.python, args.act4c]
        if args.hw_fpu:
            c_cmd.append("--hw-fpu")
        c_cmd.extend(["-I", src_dir, "-I", args.lib_dir, args.source, "-o", args.out_asm])
        res = subprocess.run(c_cmd)
        if res.returncode != 0:
            sys.exit(res.returncode)
        asm_input = args.out_asm
    else:
        asm_input = args.source

    a_cmd = [
        args.python, args.mr4asm,
        "-I", args.lib_dir,
        asm_input,
        "--hex",
        "-o", args.out_hex,
        "-l", args.out_lst,
    ]
    res = subprocess.run(a_cmd)
    sys.exit(res.returncode)


if __name__ == "__main__":
    main()
