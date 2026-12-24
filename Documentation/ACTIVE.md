# Active Work: Phase 8 — Track 8.1a (Memory Conveyor)

Roadmap: `Documentation/road_to_phase8.md` (Phase 7 closed & logged at `Documentation/Archived/Roadmap_Phase7_Log.md`).

## Current Step: 8.7 — Documentation Sync (Phase 7 + Phase 8)
- Primary target: **Colorlight 5A-75B** (`cl5-sdram-8core`); **Pano Logic G2** verified at **32c + MII Eth @ 60 MHz** (`CAPS=0x25C7`).
- Goal: Sync `Documentation/SPEC.md`, `microrisc4_spec.md`, `mr4os_guide.md`, `act4_language_compiler_reference_manual.md`, `Engineering_Playbook.md`, and `README.md` with all Phase 7 + Phase 8 changes.
- Completed: **8.1** (`e7ee346`, `ddcb18d`), **8.2** (`9f656a4`), **8.3** (`f48e125`), **8.4** (`f3d4208`, `test_awk.py` **10/10**), **8.5** (`dc78f0c`, `ddb66aa`), **8.6** (`act4c.a4` `fp8`/`fp8x2`/`bf16` + `--hw-fp8`/`--hw-bf16`, `build/os/act4c.prg` `92 KB`, `test-act4c` **9/9**).

## Phase 7 Closed Highlights
- **7.1 Sleep/Wake** (`f57dc36`, `77db85d`): `PWR_CTRL`, `ClockGate`, `worker_stub.asm`, **116/116** ROHD, **25/25** `test_os.py`.
- **7.2 Power** (`200a0c8`, `228ce13`, `664a856`, `1c24ee3`): Live ASAP7 Pareto (**`rvt` 256c@2GHz = `5.48 W`**, **1K@2GHz = `21.91 W`**), `enableLowPower`, `Track_7_2c_Power_Study.md`.
- **7.3 TCP/IP** (`7e757d4`, `664a856`): `os_tcp.a4`, `test_tcp.py` **3/3**, `make test-eth` **7/7**.
- **7.4 Pano G2 rev C** (`c784eba`–`dc1abb6`): Live 1 Mbaud, **48c @ `84.1 MHz` / `656.29 mW`**, **32c + MII Eth @ `60 MHz` / `789.00 mW` (`0` timing err)**.
- **7.5 Conveyor Memo** (`edb19c9`): **GO for Phase 8**.
- **7.6 L2 ASAP7** (`1e6777b`): `5_2_route` **`38m 14s`**, LEC **PASS**, skew **`579.8 → 289.74 ps` (-50%)**, hold **`+26.04 ps` MET**, WNS **`-393.05 ps`** (`1,119.8 MHz`).

## Upcoming Phase 8 Queue
1. **8.1** Memory Conveyor (`1K` pinned @ `0xFC00–0xFFFF`, `lib/conveyor.a4`, `convdemo.prg`, CL5 benchmark)
2. **8.2** Bank Switching (`4 × 16K` windows, `CPU_CAPS2.b2`, `BANK_SEL0..3`)
3. **8.3** Dedicated SDRAM-backed net worker + `ping`/`nc`/`httpget`/`fget`/`netstat`
4. **8.4** Port `chawk` (`Superchig/chawk`) to `awk.a4` / `awk.prg`
5. **8.5** Pano Logic G2 rev C final check (`panog2_mii_mac.v` LUT jump, live 32c+Eth, TCP utils, `awk.prg`)
6. **8.6** Resident `act4c.a4` parity (`fp8`/`fp8x2`/`bf16`, `_f16_min` fix, `-O1` `R0` BSS-delta)
7. **8.7** Documentation sync (Phase 7 + Phase 8)
