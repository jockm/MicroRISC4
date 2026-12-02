#!/usr/bin/env python3
"""
tools/test_mesh2d.py - End-to-end verification suite for Track L:
2D Mesh Topology Discovery (`NOC_INFO`, `lib/csp.a4`, `mr4sim.py --topology mesh`,
MR4OS `ps` `(x,y)` display, and live `mesh_heat.a4` 4-neighbor stencil).
"""

from __future__ import annotations

import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
TOOLS_DIR = REPO_ROOT / "tools"
LIB_DIR = REPO_ROOT / "lib"
APPS_DIR = REPO_ROOT / "mr4src" / "act4" / "apps"
BUILD_DIR = REPO_ROOT / "build"
OS_BUILD = BUILD_DIR / "os"

sys.path.insert(0, str(TOOLS_DIR))
import mr4sim  # noqa: E402
import test_os  # noqa: E402


def reference_heat(w: int, h: int, iters: int = 6, hot: int = 1000) -> tuple[list[int], int]:
    grid = [0] * (w * h)
    grid[0] = hot
    grid[w * h - 1] = hot
    for _ in range(iters):
        nxt = list(grid)
        for y in range(h):
            for x in range(w):
                idx = y * w + x
                if idx == 0 or idx == w * h - 1:
                    continue
                s = 0
                deg = 0
                if y > 0:
                    s += grid[(y - 1) * w + x]; deg += 1
                if y + 1 < h:
                    s += grid[(y + 1) * w + x]; deg += 1
                if x + 1 < w:
                    s += grid[y * w + (x + 1)]; deg += 1
                if x > 0:
                    s += grid[y * w + (x - 1)]; deg += 1
                nxt[idx] = (grid[idx] + s) // (deg + 1)
        grid = nxt
    return grid, sum(grid)


def test_mesh_heat_cli():
    with tempfile.TemporaryDirectory() as td:
        p = Path(td)
        asm = p / "mesh_heat.asm"
        bin_path = p / "mesh_heat.bin"
        subprocess.run(
            [sys.executable, str(TOOLS_DIR / "act4c.py"), "-I", str(LIB_DIR),
             str(APPS_DIR / "mesh_heat.a4"), "-o", str(asm)],
            check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        )
        subprocess.run(
            [sys.executable, str(TOOLS_DIR / "mr4asm.py"), "-I", str(LIB_DIR),
             str(asm), "-o", str(bin_path)],
            check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        )

        # Exercise mr4sim.py CLI flags `--topology mesh --mesh-w 4 --mesh-h 4` directly!
        res = subprocess.run(
            [sys.executable, str(TOOLS_DIR / "mr4sim.py"),
             "--topology", "mesh", "--mesh-w", "4", "--mesh-h", "4",
             "--max-steps", "400000", str(bin_path)],
            capture_output=True, text=True, check=True,
        )
        _, expected_sum = reference_heat(4, 4, iters=6, hot=1000)
        expected_line = f"MESH_HEAT 4x4 ITERS=6 SUM={expected_sum}"
        assert expected_line in res.stdout, (
            f"Expected {expected_line!r} in mesh_heat CLI output:\n{res.stdout}"
        )
        print(f"[PASS] 1/3 4x4 mesh_heat.a4 via mr4sim --topology mesh --mesh-w 4 --mesh-h 4 ({expected_line})")


def test_mr4os_mesh_ps():
    with tempfile.TemporaryDirectory() as td:
        p = Path(td)
        sd_root = p / "sd_root"
        (sd_root / "BIN").mkdir(parents=True)
        (sd_root / "WORK").mkdir(parents=True)
        sd_img = p / "mesh_os.img"
        subprocess.run(
            [sys.executable, str(TOOLS_DIR / "mksdimage.py"), str(sd_root),
             "-o", str(sd_img), "--size-mb", "4", "--spc", "8"],
            check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        )

        # Boot 4x4 (16-core) MR4OS on 2D Mesh (NOC_INFO = 0x4410)
        os_sim = mr4sim.MicroRISC4Sim(core_id=0)
        os_sim.sd_card = mr4sim.SpiSdCard(sd_img.read_bytes())
        os_sim.load_binary(str(OS_BUILD / "os_main.bin"))
        os_sim.pc = 0x0100
        uart_out, bad_writes = test_os.attach_uart_and_watch(os_sim)

        workers = []
        for cid in range(1, 16):
            ws = mr4sim.MicroRISC4Sim(core_id=cid)
            ws.load_binary(str(BUILD_DIR / "worker_stub.bin"))
            ws.pc = 0x0100
            ws._poll_stdin = lambda: None
            workers.append(ws)
        mr4sim.connect_os_workers(os_sim, workers, mesh_w=4, mesh_h=4)

        assert test_os.run_until_prompt(os_sim, uart_out, 2_000_000, worker=workers), "4x4 Mesh MR4OS boot timed out"
        start = len(uart_out)
        for ch in "ps\r":
            os_sim.rx_queue.append(ord(ch))
        assert test_os.run_until_prompt(os_sim, uart_out, 2_000_000, worker=workers), "ps timed out"
        ps_out = "".join(uart_out[start:])
        assert "PID  POS    STATE  NAME" in ps_out, f"Missing 2D POS header:\n{ps_out}"
        assert "(0,0)  RUN    os_kernel" in ps_out, f"Missing (0,0) kernel row:\n{ps_out}"
        assert "(3,0)  FREE" in ps_out and "(3,3)  FREE" in ps_out, f"Missing corner coords:\n{ps_out}"
        assert not bad_writes, f"Bad low-memory writes: {bad_writes}"
        print("[PASS] 2/3 16-core (4x4) MR4OS 2D-Mesh boot & `ps` (x,y) coordinate display")


def test_ring_backwards_compat():
    # Verify 1D ring NOC_INFO reports mesh_w()==0, mesh_h()==0, and unchanged ps header
    s0 = mr4sim.MicroRISC4Sim(core_id=0)
    s1 = mr4sim.MicroRISC4Sim(core_id=1)
    mr4sim.connect_os_worker(s0, s1)
    assert s0.noc_ni.noc_info() == 0x1002, f"Expected 0x1002 on 2-core 1D ring, got 0x{s0.noc_ni.noc_info():04X}"
    s2 = mr4sim.MicroRISC4Sim(core_id=2)
    s3 = mr4sim.MicroRISC4Sim(core_id=3)
    mr4sim.connect_os_workers(s0, [s1, s2, s3], mesh_w=2, mesh_h=2)
    assert s0.noc_ni.noc_info() == 0x2204, f"Expected 0x2204 on 2x2 mesh, got 0x{s0.noc_ni.noc_info():04X}"
    print("[PASS] 3/3 NOC_INFO backwards compatibility (1D ring 0x1002 vs 2x2 mesh 0x2204)")


def main():
    test_mesh_heat_cli()
    test_mr4os_mesh_ps()
    test_ring_backwards_compat()
    print("\n=== ALL 3/3 TRACK L (2D MESH TOPOLOGY & MR4OS) TESTS PASSED ===")


if __name__ == "__main__":
    main()
