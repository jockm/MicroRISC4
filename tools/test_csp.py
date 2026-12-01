#!/usr/bin/env python3
"""
tools/test_csp.py - Automated Regression & Multi-Core Execution Suite for
ACT4 First-Class CSP Primitives (`chan`, `mbox`, `send`, `recv`, `select`, `spawn`)
(Track F.3).

Verifies:
  1. Zero-bloat regression check on existing non-CSP ACT4 OS/app sources
  2. Bare-metal 4-core Hardware Lean Ring CSP (`mr4src/act4/csp_demo.a4`):
     `chan`, `mbox` (Trap 14 doorbell), `send`, `recv`, `select` (RX + MBOX +
     send guard + non-blocking `default:`)
  3. In-core cooperative fiber `spawn(fn)` lowering via `lib/fiber.a4`
  4. End-to-end 4-core MR4OS userland execution of `csp_farm.a4` + `csp_sq.a4`:
     `chan w = spawn("/bin/csp_sq.prg")` -> direct peer-to-peer `send`/`recv`/`select`
"""

import subprocess
import sys
import tempfile
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
TOOLS_DIR = REPO_ROOT / "tools"
LIB_DIR = REPO_ROOT / "lib"

sys.path.insert(0, str(TOOLS_DIR))
import mr4sim  # noqa: E402


def compile_and_assemble(
    src_path: Path,
    out_bin: Path,
    *,
    org: int | None = None,
    nopreamble: bool = False,
    sparsebin: bool = False,
) -> Path:
    asm_path = out_bin.with_suffix(".asm")
    cmd_c = [
        sys.executable,
        str(TOOLS_DIR / "act4c.py"),
        str(src_path),
        "-o",
        str(asm_path),
        "-I",
        str(LIB_DIR),
    ]
    if org is not None:
        cmd_c.extend(["--org", hex(org)])
    if nopreamble:
        cmd_c.append("--nopreamble")
    res = subprocess.run(cmd_c, capture_output=True, text=True)
    if res.returncode != 0:
        raise RuntimeError(f"act4c failed on {src_path}:\n{res.stdout}\n{res.stderr}")

    cmd_a = [
        sys.executable,
        str(TOOLS_DIR / "mr4asm.py"),
        "-I",
        str(LIB_DIR),
        str(asm_path),
        "-o",
        str(out_bin),
    ]
    if sparsebin:
        cmd_a.append("--sparsebin")
    res_a = subprocess.run(cmd_a, capture_output=True, text=True)
    if res_a.returncode != 0:
        raise RuntimeError(f"mr4asm failed on {asm_path}:\n{res_a.stdout}\n{res_a.stderr}")
    return asm_path


def test_zero_bloat_existing_sources(tmp: Path):
    for rel, org, nopre in [
        ("mr4src/act4/os/os_main.a4", 0x0200, False),
        ("mr4src/act4/apps/ls.a4", 0x0400, True),
        ("mr4src/act4/apps/ps.a4", 0x0400, True),
        ("mr4src/act4/apps/fibers.a4", 0x0400, True),
    ]:
        src = REPO_ROOT / rel
        out_bin = tmp / (src.stem + ".bin")
        asm_path = compile_and_assemble(src, out_bin, org=org, nopreamble=nopre, sparsebin=nopre)
        asm_txt = asm_path.read_text(encoding="utf-8")
        assert "_ACT4_CSP_" not in asm_txt, f"Unexpected CSP helper emitted in non-CSP file {rel}"
    print("[PASS] 1/4 Existing non-CSP ACT4 OS/apps compile cleanly with zero CSP helper bloat")


def test_baremetal_4core_csp_demo(tmp: Path):
    bin_path = tmp / "csp_demo.bin"
    compile_and_assemble(REPO_ROOT / "mr4src/act4/csp_demo.a4", bin_path, org=0x0200)

    num_cores = 4
    sims = []
    uart_chars: list[str] = []

    for c in range(num_cores):
        s = mr4sim.MicroRISC4Sim(core_id=c)
        s.load_binary(str(bin_path))
        if c == 0:
            orig_write = s.write_mem

            def cap_write(addr: int, val: int, _orig=orig_write):
                if (addr & 0xFFFF) == mr4sim.ADDR_UART_TX:
                    uart_chars.append(chr(val & 0xFF))
                    return
                _orig(addr, val)

            s.write_mem = cap_write
        sims.append(s)

    fabric = mr4sim.LeanNocFabric(sims, fifo_depth=16)

    expected = "CSP_DEMO N=4 RX=72 MB=3306\r\n"
    for _ in range(150000):
        for s in sims:
            s.step()
        fabric.flush_pending()
        if "".join(uart_chars).endswith("\r\n"):
            break

    got = "".join(uart_chars)
    assert got == expected, f"Bare-metal 4-core CSP mismatch: expected {expected!r}, got {got!r}"
    print(f"[PASS] 2/4 Bare-metal 4-core CSP (chan/mbox/send/recv/select): {got.strip()!r}")


def test_incore_fiber_spawn(tmp: Path):
    src = tmp / "fiber_spawn_csp.a4"
    src.write_text(
        """
import "fiber.a4";

u16 uart_tx_stat @ 0x000E;
u16 uart_tx_data @ 0x000F;

void putc_hw(u16 c) {
    while ((uart_tx_stat & 1) != 0) {}
    uart_tx_data = c;
}

void worker_a(void) {
    putc_hw(65);
    fiber_yield();
    putc_hw(97);
}

void worker_b(void) {
    putc_hw(66);
    fiber_yield();
    putc_hw(98);
}

void main(void) {
    fiber_init();
    spawn(worker_a);
    spawn(worker_b);
    while (fiber_active_count() > 1) {
        fiber_yield();
    }
    putc_hw(33);
    while (true) {}
}
""",
        encoding="utf-8",
    )
    bin_path = tmp / "fiber_spawn_csp.bin"
    compile_and_assemble(src, bin_path, org=0x0200)

    sim = mr4sim.MicroRISC4Sim(core_id=0)
    sim.load_binary(str(bin_path))
    uart_chars: list[str] = []
    orig_write = sim.write_mem

    def cap_write(addr: int, val: int):
        if (addr & 0xFFFF) == mr4sim.ADDR_UART_TX:
            uart_chars.append(chr(val & 0xFF))
            return
        orig_write(addr, val)

    sim.write_mem = cap_write

    for _ in range(50000):
        sim.step()
        if "!" in uart_chars:
            break

    got = "".join(uart_chars)
    assert got == "ABab!", f"Fiber spawn(fn) mismatch: expected 'ABab!', got {got!r}"
    print(f"[PASS] 3/4 In-core cooperative fiber spawn(fn): {got!r}")


def test_mr4os_multicore_csp_farm(tmp: Path):
    # Compile OS, worker stub, csp_farm.prg, csp_sq.prg into isolated temp dir
    os_bin = tmp / "os_main.bin"
    compile_and_assemble(REPO_ROOT / "mr4src/act4/os/os_main.a4", os_bin, org=0x0200)

    worker_bin = tmp / "worker_stub.bin"
    subprocess.run(
        [
            sys.executable,
            str(TOOLS_DIR / "mr4asm.py"),
            "-I",
            str(LIB_DIR),
            str(REPO_ROOT / "mr4src/asm/worker_stub.asm"),
            "-o",
            str(worker_bin),
        ],
        check=True,
        capture_output=True,
    )

    sd_root = tmp / "sd_root"
    bin_dir = sd_root / "BIN"
    work_dir = sd_root / "WORK"
    bin_dir.mkdir(parents=True)
    work_dir.mkdir(parents=True)

    compile_and_assemble(
        REPO_ROOT / "mr4src/act4/apps/csp_farm.a4",
        bin_dir / "CSP_FARM.PRG",
        org=0x0400,
        nopreamble=True,
        sparsebin=True,
    )
    compile_and_assemble(
        REPO_ROOT / "mr4src/act4/apps/csp_sq.a4",
        bin_dir / "CSP_SQ.PRG",
        org=0x0400,
        nopreamble=True,
        sparsebin=True,
    )

    sd_img = tmp / "csp_sd.img"
    subprocess.run(
        [
            sys.executable,
            str(TOOLS_DIR / "mksdimage.py"),
            str(sd_root),
            "-o",
            str(sd_img),
            "--size-mb",
            "16",
        ],
        check=True,
        capture_output=True,
    )

    # Boot 4-core MR4OS (Core 0 OS + 3 Worker Cores so csp_farm on Core 1 can spawn 2 workers!)
    os_sim = mr4sim.MicroRISC4Sim(core_id=0)
    os_sim.sd_card = mr4sim.SpiSdCard(sd_img.read_bytes())
    os_sim.load_binary(str(os_bin))
    os_sim.pc = 0x0100
    os_sim._poll_stdin = lambda: None

    workers = []
    for wid in range(1, 4):
        w = mr4sim.MicroRISC4Sim(core_id=wid)
        w.load_binary(str(worker_bin))
        w.pc = 0x0100
        w._poll_stdin = lambda: None
        workers.append(w)

    fabric = mr4sim.connect_os_workers(os_sim, workers, fifo_depth=16)

    uart_out: list[str] = []
    orig_write = os_sim.write_mem

    def cap_write(addr: int, val: int):
        if (addr & 0xFFFF) == mr4sim.ADDR_UART_TX:
            uart_out.append(chr(val & 0xFF))
            return
        orig_write(addr, val)

    os_sim.write_mem = cap_write

    def run_until(substr: str, max_steps: int = 8000000) -> str:
        for _ in range(max_steps):
            os_sim.step()
            for w in workers:
                w.step()
            fabric.flush_pending()
            if substr in "".join(uart_out):
                return "".join(uart_out)
        raise AssertionError(f"Timeout waiting for {substr!r}. Captured:\n{''.join(uart_out)}")

    # Wait for MR4OS shell prompt
    run_until("> ")
    uart_out.clear()

    # Launch csp_farm in foreground (`! csp_farm`) on Worker 1, which spawns 2 workers (Cores 2 & 3) via CSP `spawn(...)`
    for ch in "! csp_farm\n":
        os_sim.rx_queue.append(ord(ch))

    expected = "CSP FARM OK: 7^2 + 11^2 = 170"
    out = run_until(expected)
    assert expected in out, f"MR4OS CSP farm output mismatch. Got:\n{out}"
    print(f"[PASS] 4/4 MR4OS 4-core CSP farm (spawn/chan/send/recv/select): {expected!r}")


def main() -> int:
    with tempfile.TemporaryDirectory(prefix="mr4_csp_test_") as d:
        tmp = Path(d)
        test_zero_bloat_existing_sources(tmp)
        test_baremetal_4core_csp_demo(tmp)
        test_incore_fiber_spawn(tmp)
        test_mr4os_multicore_csp_farm(tmp)
    print("\n=== ALL 4/4 ACT4 CSP PRIMITIVE TESTS PASSED ===")
    return 0


if __name__ == "__main__":
    sys.exit(main())
