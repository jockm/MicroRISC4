#!/usr/bin/env python3
import argparse
import os
import shutil


def main():
    parser = argparse.ArgumentParser(description="Stage FAT32 SD root and ThinServer root")
    parser.add_argument("--sd-src-dir", required=True)
    parser.add_argument("--sd-data-dir", required=True)
    parser.add_argument("--lib-dir", required=True)
    parser.add_argument("--os-main-bin", required=True)
    parser.add_argument("--os-build-dir", required=True)
    parser.add_argument("--apps", nargs="*", default=[])
    parser.add_argument("--thin-root-dir", default="")
    parser.add_argument("--os-main-thin-bin", default="")
    args = parser.parse_args()

    if os.path.exists(args.sd_src_dir):
        shutil.rmtree(args.sd_src_dir)
    os.makedirs(os.path.join(args.sd_src_dir, "BIN"), exist_ok=True)
    os.makedirs(os.path.join(args.sd_src_dir, "LIB"), exist_ok=True)

    if os.path.isdir(args.sd_data_dir):
        for root, _, files in os.walk(args.sd_data_dir):
            for fn in files:
                if fn.startswith("._"):
                    continue
                src = os.path.join(root, fn)
                rel = os.path.relpath(src, args.sd_data_dir)
                dst = os.path.join(args.sd_src_dir, rel)
                os.makedirs(os.path.dirname(dst), exist_ok=True)
                shutil.copy2(src, dst)

    shutil.copy2(args.os_main_bin, os.path.join(args.sd_src_dir, "MR.OS"))

    if os.path.isdir(args.lib_dir):
        for fn in os.listdir(args.lib_dir):
            if fn.endswith(".a4") or fn in ("M4R_LIB.asm", "M4R_SYS.asm"):
                shutil.copy2(os.path.join(args.lib_dir, fn), os.path.join(args.sd_src_dir, "LIB", fn))

    name_map = {"act4c_sh": "ACT4CSH.PRG"}
    for app in args.apps:
        src_prg = os.path.join(args.os_build_dir, f"{app}.prg")
        dst_name = name_map.get(app, f"{app.upper()}.PRG")
        shutil.copy2(src_prg, os.path.join(args.sd_src_dir, "BIN", dst_name))

    if args.thin_root_dir:
        if os.path.exists(args.thin_root_dir):
            shutil.rmtree(args.thin_root_dir)
        shutil.copytree(args.sd_src_dir, args.thin_root_dir)
        if args.os_main_thin_bin:
            shutil.copy2(args.os_main_thin_bin, os.path.join(args.thin_root_dir, "MR.OS"))


if __name__ == "__main__":
    main()
