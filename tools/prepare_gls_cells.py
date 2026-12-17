#!/usr/bin/env python3
import argparse
import os
import shutil
import subprocess
import sys


def main():
    parser = argparse.ArgumentParser(description="Prepare standard-cell Verilog models for GLS")
    parser.add_argument("--platform", required=True)
    parser.add_argument("--out", required=True)
    parser.add_argument("--netlists", nargs="+", required=True)
    parser.add_argument("--docker-image", default="openroad/orfs:latest")
    parser.add_argument("--lib-filter", default="stdcell.*typ|sc_hd.*tt")
    parser.add_argument("--exclude-regex", default="")
    args = parser.parse_args()

    if not shutil.which("docker"):
        print("[FAIL] docker not found in PATH.", file=sys.stderr)
        sys.exit(1)

    os.makedirs(os.path.dirname(os.path.abspath(args.out)), exist_ok=True)
    cwd = os.getcwd()
    host_root = cwd
    if shutil.which("cygpath"):
        host_root = subprocess.check_output(["cygpath", "-w", cwd], text=True).strip()

    netlist_args = " ".join(
        f"/work/mr4/{os.path.relpath(n, cwd).replace(os.sep, '/')}" for n in args.netlists
    )
    out_rel = f"/work/mr4/{os.path.relpath(args.out, cwd).replace(os.sep, '/')}"
    excl_arg = f"--exclude-regex '{args.exclude_regex}'" if args.exclude_regex else ""

    inner = (
        f"set -e; "
        f"LIBS=$(find /OpenROAD-flow-scripts/flow/platforms/{args.platform}/lib -name '*.lib' | grep -E '{args.lib_filter}' | head -n 4); "
        f"if [ -z "$LIBS" ]; then LIBS=$(find /OpenROAD-flow-scripts/flow/platforms/{args.platform}/lib -name '*.lib'); fi; "
        f"echo "Using Liberty: $LIBS"; "
        f"python3 /work/mr4/tools/lib2vlog.py --lib $LIBS --netlist {netlist_args} {excl_arg} --out {out_rel}"
    )
    env = dict(os.environ)
    env["MSYS_NO_PATHCONV"] = "1"
    rc = subprocess.call([
        "docker", "run", "--rm",
        "-v", f"{host_root}:/work/mr4",
        args.docker_image,
        "bash", "-c", inner,
    ], env=env)
    sys.exit(rc)


if __name__ == "__main__":
    main()
