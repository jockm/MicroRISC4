# Mr OS Hands-On Getting Started Tutorial

Welcome to **Mr OS** (officially **MR4OS**), the multi-core operating system for the 16-bit MicroRISC4 architecture. Core 0 runs the kernel, dual FAT32 + ThinServer VFS, and Shell 2.0, while worker cores `1..N-1` execute standalone `/BIN/*.PRG` programs concurrently across the hardware Ring or 2D Mesh NoC.

> **In-OS Copy:** This tutorial is also installed inside every Mr OS image — run `! MAN TUTORIAL` at the `mr4:/WORK> ` prompt at any time, and pass `--help` (or `-h`) to any `/BIN/` tool or shell built-in for instant usage!

---

## 0. Launching Mr OS

### Option A — Simulator (SD Card FAT32 + 4 Cores)
```bash
# Build OS kernels, BootOS, all 26 /BIN/*.PRG apps, and the FAT32 SD image (/tmp/mr4_sd.img)
make os-build sd-img

# Boot directly into Mr OS
make sim-os

# Or boot through Stage-1 BootOS (loads /MR.OS from SD Card or ThinServer)
make sim-bootos

# Or boot 8-core BootOS-Thin over virtual RGMII Ethernet (built-in mock or live thinsrv)
make sim-eth-mock
make run-thinsrv                       # terminal 1: starts $(THINSRV) --config $(THIN_CONFIG)
make sim-eth-thinsrv                   # terminal 2: connects to live thinsrv on ETH_THINSRV_UDP=127.0.0.1:9000
# Tip: copy local.mk.example -> local.mk (gitignored) to persist THINSRV, ASIC_*, etc.
```

### Option B — ULX3S-85F FPGA (SD Card + Optional ThinServer at `/NET`)
```bash
# Classic 64K Core 0 BRAM image (4 cores @ 72 MHz)
make ulx3s-mr4os
make ulx3s-prog

# Or 8K Core 0 BRAM BootOS image (saves 56 DP16KD blocks; loads /MR.OS from SD Card or ThinServer!)
make ulx3s-mr4os-bootos
make ulx3s-prog

# Connect serial console (3 Mbps default on ULX3S)
make ulx3s-term
```

### Option C — Colorlight 5A-75B rev 8.0 (8 Full 64K-Word SDRAM Cores via RGMII Ethernet / ThinServer)
```bash
# 1. Build Mr OS, all 26 /BIN/*.PRG apps, and stage build/thin_root (MR.OS = os_main_thin.bin)
make thin-root

# 2. Build & program the 8-core SDRAM + 4K BRAM BootOS-Thin + RGMII Ethernet bitstream (72 MHz)
#    Default RJ45 port is U11 (CL5_ETH_PORT=0); pass CL5_ETH_PORT=1 for U13
make cl5-sdram-8core
make cl5-prog CL5_CABLE=ft2232          # or: make cl5-flash CL5_CABLE=ft2232

# 3. Start Rust ThinServer with a config file (e.g. thinsrv.toml:
#    bind_addr="0.0.0.0:9000", enforce_allowlist=false, default_root_dir="./build/thin_root"):
make run-thinsrv                        # runs: $(THINSRV) --config $(THIN_CONFIG)

# 4a. Primary — Native Gigabit/100M RGMII Ethernet: plug RJ45 into U11 (or U13) and open UART console:
make cl5-term CL5_BAUD=115200           # J19: DATA_LED-=TX/T6, KEY+=RX/R7 (DHCP or 192.168.1.50 fallback)

# 4b. Preserved Fallback — Single-UART J19 bridge (if no RJ45 Ethernet link is present):
python3 tools/thinsrv_bridge.py --port /dev/cu.usbserial-XXXX --baud 115200 --server 127.0.0.1:9000
#     Or standalone built-in Python MockThinServer (no Rust binary needed):
python3 tools/thinsrv_bridge.py --port /dev/cu.usbserial-XXXX --baud 115200 --mock-root build/thin_root
```
`BootOS-Thin` (`3,547` words in Core 0's 4K local BRAM) configures the `RTL8211FD` PHY (`TXDLY`/`RXDLY` + 1000M/100M auto-adapt), relocates to `0xE000` (with `"BOOT"` trampoline at `0xEE00`), streams `/MR.OS` over UDP (or J19 UART if link is down) into Core 0's 64K-word SDRAM slice, and drops straight into `mr4:/WORK> ` with 8 cores online. Updating `build/thin_root/MR.OS` and running `! REBOOT` cold-reloads the new kernel without reflashing the FPGA!

---

## Lesson 1: Exploring the Shell, Cores & Long Filenames

At the `mr4:/WORK> ` prompt:
```text
help                          # List all built-in shell commands
ps                            # Show Core 0 + all worker cores
pwd                           # Print current working directory (/WORK)
ls -l                         # Long directory listing (type, sizes, names)
! MAN                         # List all in-OS manuals in /DOC/
! MAN TUTORIAL                # Read this tutorial inside Mr OS
! GREP --help                 # Every /BIN/ tool responds to --help and -h
```

**31-Character Long Filenames** work across both FAT32 SD cards (standard VFAT LFN + unique `~N` 8.3 aliases) and ThinServer mounts:
```text
write experiment_log_phase5.txt Booted Mr OS cleanly!
ls -l
cat experiment_log_phase5.txt
stat experiment_log_phase5.txt
rm experiment_log_phase5.txt
```

---

## Lesson 2: Shell 2.0 Redirection, Multi-Core Pipelines & `.DO` Scripts

### Redirection (`<`, `>`, `>>`) & Live Pipelines (`|`)
- Prefix a command or pipeline with **`!`** to run it in the **foreground** (final stage prints to console).
- Prefix with **`&`** to run it in the **background** (console output muted; redirect final output with `>` / `>>`).
- Up to **4 concurrent stages** stream live through bounded kernel ring-buffer pipes across worker cores (automatically falling back to temp files on 1-worker builds).

```text
ls /BIN > binlist.txt
! CAT binlist.txt | GREP .PRG | WC -l
! FIND /DOC -name *.ROF | MORE
! CAT /DOC/SHELL.ROF | ROFF -n | TAIL -n 8
```

### Variables, Expressions & Control Flow
Shell variables expand via `$NAME`, `${NAME}`, `$?` (last exit code), and `$1..$9` in `.DO` scripts. Blocks work both inside `.DO` files (`do script.do` or `@script.do`) and interactively (with `> ` continuation prompts; `Ctrl-C` cancels):

```text
set N = 1
while [ $N -le 3 ]
  if [ $N -eq 2 ]
    echo Two!
  else
    echo Step $N
  endif
  set N = $N + 1
endwhile
```

---

## Lesson 3: Self-Hosting Development (`XI`, `ACT4C`, `ASM` & `MBUILD`)

Mr OS includes a complete resident toolchain:
1. **Open the full-screen ANSI editor** (`i` = insert, `Esc` = command mode, `:w` = save, `:q` = quit, `u` = undo):
   ```text
   ! XI HELLO.A4
   ```
2. **Write an ACT4 program** (using `lib/std_*.a4`, `for`, non-fallthrough `switch` with `continue;` fallthrough, `enum`, ROM `const` tables, or `import[COND]`):
   ```c
   import "sys.a4";
   import "std_fmt.a4";

   void main(void) {
       u16 buf[16];
       u16 i = 0;
       for (i = 1; i <= 3; i++) {
           sys_puts("Count: ");
           fmt_u16(buf, i);
           sys_puts(buf);
           sys_puts("\r\n");
       }
       sys_exit(0);
   }
   ```
3. **Compile, assemble, and run natively on Mr OS:**
   ```text
   ! ACT4C HELLO.A4 HELLO.ASM
   ! ASM HELLO.ASM HELLO.PRG
   ! ./HELLO.PRG
   ```
   *(Pass `-D DEBUG=1` to `! ACT4C` to enable conditional `import[DEBUG] "debug.a4";` modules — unused functions and library stubs are automatically dead-code eliminated!)*
4. **Incremental builds with `MBUILD.PRG`:**
   Create `MBUILD.MK` (see `! MAN MBUILD`):
   ```makefile
   HELLO.PRG: HELLO.A4
       ! ACT4C HELLO.A4 HELLO.ASM
       ! ASM HELLO.ASM HELLO.PRG
   ```
   Then run `! MBUILD` (skips up-to-date targets via content hash + byte size), `! MBUILD -n` (dry run), `! MBUILD -B` (force rebuild), or `! MBUILD clean`.

---

## Lesson 4: ThinServer, Wall-Clock Time, GUI Apps, Networking & Games

On Colorlight 5A-75B, `BootOS-Thin` and Mr OS auto-connect over Gigabit/100M RGMII Ethernet (DHCP or `192.168.1.50` static fallback, falling back to J19 UART bridge if link is down) and mount ThinServer at `/`. On ULX3S, run `thinsrv connect` to mount ThinServer at `/NET` alongside your SD Card at `/` (you can freely `cp` between `/` and `/NET`!).

```text
net status                         # Show RGMII link speed, MAC, IPv4, ARP & UDP ThinServer stats
net dhcp                           # Acquire IPv4 lease via DHCP (falls back to 192.168.1.50/24)
net static 192.168.1.50            # Configure static IPv4 [netmask] [gateway]
net ping 192.168.1.1               # Send ICMP Echo Request (ARP-resolved automatically)
thinsrv status                     # Check session, transport (eth vs uart) & server capabilities
thinsrv eth 192.168.1.10 9000      # Connect to ThinServer directly over RGMII Ethernet UDP
thinsrv uart                       # Switch ThinServer transport to single-UART 0xFE 0xCA bridge
date                               # Synced wall-clock date/time
time ! WC /DOC/TUTORIAL.ROF        # Measure execution time
console remote                     # Multiplex shell over ThinServer console (Ctrl-\ local detach)
```

### Interactive ThinServer UI Applications (`lib/ui.a4`)
```text
! UI_DEMO                          # Interactive control panel (slider, gauge, toggle, buttons)
! UI_MON                           # Live multi-core CPU & uptime monitor
! UI_MAND                          # Interactive IEEE-754 f16 Mandelbrot zoom/pan viewer
```

### Network Proxy Client (`lib/net.a4` & `/BIN/FETCH.PRG`)
Requires a ThinServer started with network proxy capability (`THINS_CAP_NET_PROXY`):
```text
! FETCH example.com 80 /           # HTTP/1.0 GET (pipe-friendly: ! FETCH ... | GREP Title)
! FETCH -t 127.0.0.1 9001 "hi\n"   # Raw TCP request/response
! FETCH -u 127.0.0.1 9002 "ping"   # Connected UDP datagram
```

### Terminal Games
```text
! G2048                            # 4x4 sliding tile puzzle (WASD/Arrows, r, q)
! CHECKERS                         # 8x8 Checkers vs depth-3 Alpha-Beta AI (m=1P/2P)
! ROGUE                            # Procedural dungeon crawler with fog-of-war
```

---

## Quick `/BIN/` Reference (All Tools Support `--help` / `-h`)

| Tool | Summary |
|------|---------|
| `LS`, `CAT`, `PS` | Directory listing (`-l`), file/stdin stream, process table |
| `WC`, `GREP`, `TAIL`, `MORE`, `DIFF`, `FIND` | Classic *Software Tools* pipe-friendly UNIX utilities |
| `ROFF`, `MAN` | Runoff formatter & paged `/DOC/*.ROF` manual reader |
| `XI` | Full-screen ANSI text editor with undo |
| `ACT4C`, `ACT4CSH`, `ASM`, `MBUILD`, `MUL` | Resident ACT4 compiler, macro assembler, incremental builder, MUL script engine |
| `UI_DEMO`, `UI_MON`, `UI_MAND`, `FETCH` | ThinServer UI widgets, live monitor, Mandelbrot viewer, TCP/UDP/HTTP client |
| `G2048`, `CHECKERS`, `ROGUE`, `FIBERS` | Classic ANSI games & cooperative fiber demo |
| `REBOOT` | Cleanly stops all workers and reboots (or cold-reloads `/MR.OS` via BootOS) |
