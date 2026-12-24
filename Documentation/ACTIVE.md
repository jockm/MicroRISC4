# Active Work: Phase 8 — COMPLETE (Tracks 8.1–8.7)

Roadmap: `Documentation/Archived/road_to_phase8.md` (Phase 7: `Documentation/Archived/Roadmap_Phase7_Log.md`, Phase 8: `Documentation/Archived/Roadmap_Phase8_Log.md`).

## Phase 8 Closed Summary
- **8.1 Memory Conveyor** (`e7ee346`, `ddcb18d`): `CPU_CAPS2.b1`, `CONV_CTRL..EPOCH` (`0x002C–0x002F`), pinned `1K` @ `0xFC00–0xFFFF`, `ConveyorUnit`, `lib/conveyor.a4`, `convdemo.prg`.
- **8.2 Bank Switching** (`9f656a4`): `CPU_CAPS2.b2`, `BANK_SEL0..3` (`0x0060–0x0063`), `4 × 16K` windows, `BankMmu`, pinned low MMIO + conveyor.
- **8.3 TCP/IP Utils** (`f48e125`): `net_listen`/`net_accept` in `lib/net.a4`, `netstat`/`ping`/`fget`/`nc`/`httpget` `.PRG` builds.
- **8.4 `chawk` Port** (`f3d4208`): `mr4src/act4/apps/awk.a4` → `build/os/awk.prg` (`37 KB`), `tools/test_awk.py` **10/10** pass.
- **8.5 Pano G2 rev C** (`dc78f0c`, `ddb66aa`): `tx_ram`/`rx_ram` both in `RAMB16BWER`; **32c + MII Eth @ 60 MHz** `35,089` LUTs (`55%`), `134/268` BRAM16, `85.53 MHz`, live `CAPS=0x25C7`.
- **8.6 Resident `act4c.a4`** (`f530349`): `fp8`/`fp8x2`/`bf16` types, 15 FP8 + 20 BF16 intrinsics, `--hw-fp8`/`--hw-bf16`, `build/os/act4c.prg` (`92 KB`), `test-act4c` **9/9**.
- **8.7 Doc Sync**: Synced `SPEC.md`, `README.md`, `mr4os_guide.md`, and `act4_language_compiler_reference_manual.md` with Phase 7 + Phase 8.

## Phase 7 Closed Highlights
- **7.1 Sleep/Wake** (`f57dc36`, `77db85d`): `PWR_CTRL`, `ClockGate`, `worker_stub.asm`, **116/116** ROHD, **25/25** `test_os.py`.
- **7.2 Power** (`200a0c8`, `228ce13`, `664a856`, `1c24ee3`): Live ASAP7 Pareto (**`rvt` 256c@2GHz = `5.48 W`**, **1K@2GHz = `21.91 W`**), `enableLowPower`, `Track_7_2c_Power_Study.md`.
- **7.3 TCP/IP** (`7e757d4`, `664a856`): `os_tcp.a4`, `test_tcp.py` **3/3**, `make test-eth` **7/7**.
- **7.4 Pano G2 rev C** (`c784eba`–`dc1abb6`): Live 1 Mbaud, **48c @ `84.1 MHz` / `656.29 mW`**, **32c + MII Eth @ `60 MHz` / `789.00 mW` (`0` timing err)**.
- **7.5 Conveyor Memo** (`edb19c9`): **GO for Phase 8**.
- **7.6 L2 ASAP7** (`1e6777b`): `5_2_route` **`38m 14s`**, LEC **PASS**, skew **`579.8 → 289.74 ps` (-50%)**, hold **`+26.04 ps` MET**, WNS **`-393.05 ps`** (`1,119.8 MHz`).
