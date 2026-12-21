#!/usr/bin/env python3
import argparse
import os
import platform
import shutil
import subprocess
import sys


def to_container_path(path, container_root="/work/mr4"):
    norm = path.replace("\\", "/")
    marker = f"{container_root}/"
    if marker in norm:
        return container_root + "/" + norm.split(marker, 1)[1]
    if norm.startswith(container_root):
        return norm
    if os.path.isabs(path) or (len(norm) >= 2 and norm[1] == ":"):
        return norm
    return f"{container_root}/{norm.lstrip('./')}"


def main():
    parser = argparse.ArgumentParser(description="Run OpenROAD-flow-scripts (Docker or native)")
    parser.add_argument("--design-config", required=True)
    parser.add_argument("--work-home", required=True)
    parser.add_argument("--platform", required=True)
    parser.add_argument("--target", required=True)
    parser.add_argument("--use-docker", default="1")
    parser.add_argument("--docker-image", default="openroad/orfs:latest")
    parser.add_argument("--orfs-root", default="")
    parser.add_argument("--sram-div", default="")
    parser.add_argument("--extra-args", default="")
    parser.add_argument("--clean-stale-docker", action="store_true")
    args = parser.parse_args()

    os.makedirs(args.work_home, exist_ok=True)
    cwd = os.getcwd()

    docker_design_config = to_container_path(args.design_config)
    docker_work_home = to_container_path(args.work_home)
    make_vars = [
        f"DESIGN_CONFIG={docker_design_config}",
        f"WORK_HOME={docker_work_home}",
        f"PLATFORM={args.platform}",
    ]
    if args.sram_div:
        make_vars.append(f"SRAM_DIV={args.sram_div}")
    if args.extra_args.strip():
        make_vars.append(args.extra_args.strip())

    make_cmd = f"make -C /OpenROAD-flow-scripts/flow {' '.join(make_vars)} {args.target}"

    if args.use_docker == "1":
        if not shutil.which("docker"):
            print("[FAIL] docker not found in PATH.", file=sys.stderr)
            sys.exit(1)

        if args.clean_stale_docker:
            ps = subprocess.run(
                ["docker", "ps", "-q", "--filter", f"ancestor={args.docker_image}"],
                capture_output=True, text=True, check=False,
            )
            stale = [x.strip() for x in ps.stdout.splitlines() if x.strip()]
            if stale:
                print(f"[WARN] Stopping leftover ORFS container(s): {' '.join(stale)}")
                subprocess.run(["docker", "rm", "-f", *stale], stdout=subprocess.DEVNULL, check=False)

        host_root = cwd
        if shutil.which("cygpath"):
            cp = subprocess.run(["cygpath", "-w", cwd], capture_output=True, text=True, check=True)
            host_root = cp.stdout.strip()

        cmd = ["docker", "run", "--rm"]
        if platform.system() == "Linux":
            uid = subprocess.check_output(["id", "-u"], text=True).strip()
            gid = subprocess.check_output(["id", "-g"], text=True).strip()
            cmd.extend(["-u", f"{uid}:{gid}"])

        cmd.extend([
            "-v", f"{host_root}:/work/mr4",
            args.docker_image,
            "bash", "-c",
            f"cd /OpenROAD-flow-scripts && [ -f ./env.sh ] && source ./env.sh; exec {make_cmd}",
        ])
        env = dict(os.environ)
        env["MSYS_NO_PATHCONV"] = "1"
        rc = subprocess.call(cmd, env=env)
        sys.exit(rc)
    else:
        orfs_make = os.path.join(args.orfs_root, "flow", "Makefile")
        if not args.orfs_root or not os.path.isfile(orfs_make):
            print(f"[FAIL] ORFS Makefile not found at {orfs_make}.", file=sys.stderr)
            sys.exit(1)
        native_make_vars = [
            f"DESIGN_CONFIG={os.path.join(cwd, args.design_config) if not os.path.isabs(args.design_config) else args.design_config}",
            f"WORK_HOME={os.path.join(cwd, args.work_home) if not os.path.isabs(args.work_home) else args.work_home}",
            f"PLATFORM={args.platform}",
        ]
        if args.sram_div:
            native_make_vars.append(f"SRAM_DIV={args.sram_div}")
        if args.extra_args.strip():
            native_make_vars.append(args.extra_args.strip())
        native_cmd = f"make -C '{os.path.join(args.orfs_root, 'flow')}' {' '.join(native_make_vars)} {args.target}"
        rc = subprocess.call([
            "bash", "-c",
            f"cd '{args.orfs_root}' && [ -f ./env.sh ] && source ./env.sh; exec {native_cmd}",
        ])
        sys.exit(rc)


if __name__ == "__main__":
    main()
