# MicroRISC4 Blah Blah Blah
A document by Jock Murphy, blah blay blah

- what is it?
    - The name (RISC-V no relation)
        Naming can be difficult, and sometimes when confronted with the need to create a name, any name, before you can begin, one will find themselves reaching for a descriptive but not ultimately useful name.  The name was not intended to refer to the RISC-V architecture in any way.  It is a very small architecture, it is RISC, and it has four registers, hence *Micro***RISC**`4`.  Sometimes a name is as simple as that.
    - Influences
        - Like Data General Read the Berkley RISC paper
        - Plus the transputer
        - Plus transmeta (kinda, and not anymore)
    - 16 Bit, word addessable, CPU with 8 bit instructions[1] 
        - Well one 16 bit instruction
    - 25 Total Instructions, everything else done with MMIO
        - Integer Multiplication and Division
        - FPU
            - FP16
            - FP4x4
                - FP4 comes along for "free"
        - SPI
        - UART
        - FIFOs
            - CSP
- history
    - I have been designing ISAs and CPUs as a hobby for decades
    - orginally created as a thought experiment
    - then created again for tiny tapeout
    - then had the idea of a tiny core to emulate other cpus
        - didn't pan out for that now being explored in Particle/Parcore
    - interesting to play with
    - "pocket supercomuter"
    - Why did it fail for its intended purpose
        - Code wasn't dense enough to compensate for limitations
        - Too limited
            - Even at 32 or 64 bits it would require too many instructions to get things done
            - Not enough registers
                - How many is enough?
            - Rl *op*= Rr is limiting
                - A possible mistake in Particle as well
    - Then What?
        - Great testbed to explore making fast 
            - 5Ghz at 7nm
        - Pocket Supercomputer
            - Always had FIFOs to simulate pipeline
            - Point to point became a NoC
                - First Ring, now torus
            - Tiny
                - 16x16 cores in less than 10mm^2
                    - 256 cores == a node
                - 16x16 nodes in an area smaller than a credit card
                    - 256 Nodes == a cluster (65,536 cores)
                - 256 Clusters in 1-2 racks
                    - 16.7M cores
            - CSP!
            - Memory Conveyor
                - Shared memory, Shared workload, without the risks
    - Speed
        - insert numbers here
        - heat
        - power reduction
    - The ecosystem
        - Thin Server
            - a UDP Based system for remote Serial Console, Filesystem, and UI serving
                - Why UDP?
                    - Cheap and easy to implement on lower end FPGAs
                    - Save as much room as we can for cores!
            - A protocol divided into four sections:
                - File serving
                - UI serving
                    - egui like immediate mode ui
                - Console serving
                - Framebuffer serving
                    - Not Implemented Yet
                    - Allows for VNC like framebuffers
        - Act4 lanugage
            While it would have been relatively straightforward to port something like `pcc`, `lcc`, or the `ack` to generate MR4 code, it would not have produced the most the most efficent code.  MR4 has no stack relative addressing, very few registers, doesn't support byte operations directly, etc. Instead approaches from the past were used. `Action!` is a programming language for Atari 8-bit computers first released in 1983 (tktk credits).  Based on the systems programming language for the Xerox Aldo, Micro-SPL.  It was adapted to the 6502 by Optimized System Software (tktkt credits), and provided a template for fast and efficient code generation for machines with limited resources and poor stack support.

            Like Action!, the Act4 programming language statically allocates all variables at the time they are declared.  While this makes things like recusion more difficult, it saves time emulating stack pointers, frames, and the rest.  A page is taken from BCPL (tktk credit) and strings are packed pairs of 8 bit values.

            The language was then enhanced with the `import` keyword (replacing the need for the C preprocessor's `#include`) (tktk explain why it is better).  Conditional compilation is achieved through static comparisons (tktk explain), and conditional `import` statements. (tktk explain).  It was further expanded with CSP primatives (tktk explain and examples), as well as protothreads (tktk explain).

        - Mr OS
            - Single User
            - Simple monolithic kernel
                - conditional compilation for configuration
            - Reminicent of CP/M, RSX-11, RDOS
            - Boot Sequence
                - BootOS
                    - A minimal "OS" that inits the system, looks for an OS to run, loads it, boots it

            - The Shell
                - Simple scripting
                - I/O redirection
                - ! Launches task/pipeline in foreground
                - & Launches task/pipeline in background
                - @ Runs script in foreground
            - One task per core
            - Forground/Background
                - Forground tasks have access to console input and output
                - Background tasks do not
                    - But they can be given the ability to output (only) to the console.
                - tasks can be switchef between foreground and background
            - Resident Assembler and Act4 Compiler
            - TCL (Picol) like interpreter
            - Software Tools
            - Games!
    - How LLMs were used
    - Post Mortem
        - The Good
            - Very fast
                - Speed compensates for a lot of flaws
            - Very small
            - Fun!
        - The Bad
            - Not enough registers
            - Does too much for simple results
            - Too much NIH
                - Needs to use more of ROHD-HCL
        - The Ugly
            - Power Consumption
                - It will melt your face off from the next county
        - ROHD
            - Love ROHD!
            - Love ROHD-HCL!
            - LLMs generate very good ROHD
        - What is left
            - Is it possible to go faster
            - Low power 
                - Big Hairy Audatious Goal: 2+ Ghz that is cool to the touch
            - Floating Point
                - Better Floats
                    - BF16/Posits/LNS
                - Longer vectors
                - Bigger Matrix
        - Particle/Parcore
            

            192.168.0.227 
---


## Whitepaper Reference: Key Project Facts

### 1. Core Architecture & Design Philosophy
- **Origin & Pivot:** Started as an experiment in tiny, isolated, FIFO-coupled cores for emulating other CPUs (Transputer/CSP style); pivoted to a **CSP multi-core testbed** and an exploration of **GHz-class minimalist core design** (with the emulation goal carried forward into *Particle*).
- **ISA (`MicroRISC4` / MR4):** 16-bit word-addressed Von Neumann architecture (`0x0000`–`0xFFFF` = 64K words / 128 KB), **8-bit instructions** dual-slot packed into 16-bit words (Slot 0 `[7:0]` first, Slot 1 `[15:8]` second), **4 general registers** (`R0`–`R3`) + 4×16-bit hardware shadow bank (`XCHG`), **no condition-code flags** (indirect branches only: `JMP.Z`, `JMP.M`, `JMP`), **~25 opcodes**.
- **Word-aligned instructions:** `PUSH8`, `LINK`, and `TRAP` must start in Slot 0 (auto-padded with `NOP` by `mr4asm.py`).
- **MMIO-first extensibility:** Optional hardware units gated by `CPU_CAPS` (`0x001C`) / `CPU_CAPS2` (`0x001D`), keeping the base core tiny:
  - Math Accel (`0x0010`–`0x0016`), SPI (`0x0018`–`0x001A`), `PWR_CTRL` sleep/clock-gating (`0x001F`), Lean Ring NoC (`0x0020`–`0x002A`), Memory Conveyor (`0x002C`–`0x002F`, pinned `1K` @ `0xFC00`–`0xFFFF`), IEEE-754 `f16` FPU (`0x0030`–`0x0034`), OCP MXFP4 (`0x0038`–`0x003C`), Ethernet MAC + MDIO (`0x0048`–`0x004F`), OCP `FP8x2` (`0x0050`–`0x0054`), `BF16` (`0x0058`–`0x005C`), Bank Switching MMU (`0x0060`–`0x0063`, `4 × 16K` windows).
- **RTL Stack:** Written exclusively in **Dart / Intel ROHD** (`hdl/mr4/`), parameterized via `CpuConfig`, generating SystemVerilog for both FPGA (Yosys/`nextpnr-ecp5`, ISE 14.7 via `sv2v`) and ASIC (OpenROAD-flow-scripts).

### 2. Multi-Core & Memory Architecture
- **Lean Ring NoC:** Lightweight ring interconnect supporting up to 32–48 cores on FPGA and hierarchical 256-core tiles in ASIC, with mailbox trap interrupts (Trap 14) and `EPC`-backed `ERET`.
- **Opt-in Memory Conveyor (Phase 8.1):** Pinned `1K`-word rotating ring window (`0xFC00`–`0xFFFF`) with wired-AND barrier (`ConveyorUnit` / `ConveyorBarrier`), zero-copy rotation across cores (`CPU_CAPS2.b1`).
- **Opt-in Bank Switching MMU (Phase 8.2):** `4 × 16K`-word windows (`BANK_SEL0..3`, reset `0,1,2,3`), with low MMIO/traps (`0x0000`–`0x01FF`) and conveyor (`0xFC00`–`0xFFFF`) always pinned (`CPU_CAPS2.b2`).
- **Opt-in Sleep / Low Power (Phase 7.1–7.2):** Glitch-free `ClockGate` (`enableSleep`, `PWR_CTRL`), accelerator gating, operand isolation, and zero-toggle router hold registers (`enableLowPower`).

### 3. Software Ecosystem (`ACT4`, `Mr OS`, Self-Hosting)
- **ACT4 Language:** Inspired by Atari 8-bit *Action!*. Unsigned 16-bit (`u16`), `f16`, `fp4`/`fp4x4`, `fp8`/`fp8x2`, `bf16`, `chan`, `void`; **static locals (non-recursive)**; structured control flow (`if`, `while`, `for`, non-fallthrough `switch`), `enum`, `type` aliases, `const` ROM tables, conditional imports (`import[COND]`), whole-program DCE, selective runtime linking.
- **Self-Hosting Resident Compiler:** Both host (`tools/act4c.py`) and resident (`mr4src/act4/apps/act4c.a4` → `92 KB` `act4c.prg`, including `fp8`/`fp8x2`/`bf16` + `--hw-fp8`/`--hw-bf16`).
- **Mr OS (`MR4OS`):** Multi-core OS with FAT32 + 31-char VFAT LFNs, ThinServer VFS, pipes/redirection, cooperative fibers, modular TCP/IP stack (`os_tcp.a4`, RFC 9293 subset, `TCP_MAX_SOCKETS=4`, `TCP_MSS=256`), TCP/IP utilities (`netstat`, `ping`, `fget`, `nc`, `httpget`), `convdemo.prg`, and a faithful ACT4 port of `chawk` (`awk.prg`, `37 KB`, `10/10` pass).

### 4. Key Measured Results (FPGA)
**Lattice ECP5-85F (ULX3S-85F):**
- 1-Core 2K BRAM (4-stage pipeline): **132.49 MHz** (`1,464` LUT4, `546` FF, `2` DP16KD)
- 1-Core + I/D Cache + 32 MB SDRAM: **114.89 MHz** (live HW @ **96 MHz**, `0` err)
- 4-Core Mr OS + SDRAM + Lean Ring + SPI + 4× Math: **104.74 MHz** (`14,617` LUT4 / 17%; live HW @ **72 MHz**)
- 16-Core + Lean Ring: **93.12 MHz** (`21,230` LUT4 / 25%)
- 32-Core + Lean Ring: **85.06 MHz** (`41,668` LUT4 / 50%; live HW @ **60 MHz**, `42,816+` rounds, `0` err)

**Xilinx Spartan-6 `XC6SLX100-3` (Pano Logic G2 rev C, 1 Mbaud UART):**
- 1-Core (`16 KB`): **124.29 MHz** (`843` LUT / 1%, `8/268` BRAM16; live HW @ 24 MHz)
- 32-Core + Lean Ring: **90.09 MHz** (`26,636` LUT / 42%, `132/268` BRAM16)
- 48-Core + Lean Ring: **84.13 MHz** (`50,811` LUT / 80%, `196/268` BRAM16, **`656.29 mW`** `xpwr`)
- 32-Core + Lean Ring + 100BASE-TX MII Eth: **85.53 MHz** (`35,089` LUT / 55%, `134/268` BRAM16 — TX & RX both in BRAM; live HW verified **`CAPS=0x25C7`**)

### 5. Key Measured Results (OpenROAD ASIC / RTL-to-GDSII)
- **Sky130HD (130 nm, SRAM mocked):** **305.2 MHz**, `0.0390 mm²` (`5,100` cells), `18.8 mW` @ 303 MHz
- **IHP SG13G2 (130 nm, SRAM mocked):** **360.9 MHz**, `0.0804 mm²` (`5,137` cells), `22.0 mW` @ 333 MHz
- **Nangate45 (45 nm):**
  - 1-Core full chip (`1024w` flop RAM): **309.0 MHz**, `0.349 mm²` die, `6_final.gds`
  - Hierarchical 4-tile `mr4_quad_top`: **180.8 MHz** tile / **262.8 MHz** top ring, `3.09 mm²` die
  - 1-Core `SRAM mocked`: **1.048 GHz**, `0.00742 mm²` (`4,179` cells), `8.82 mW` @ 1.0 GHz
- **ASAP7 (7 nm `RVt`):**
  - 1-Core full chip (`1024w` flop RAM): **1.001 GHz**, `0.0235 mm²` die, `15.7 mW` @ 500 MHz
  - 1-Core `SRAM mocked`: **3.009 GHz**, `0.000595 mm²` (`4,823` cells), `7.34 mW` @ 3.0 GHz
  - **256-core Pareto sweep (`rvt` @ 500/1000/2000 MHz):** `5.59 / 11.20 / 21.40 mW/core` → **`1.43 / 2.87 / 5.48 W`** (256c)
  - **L2 hierarchical 256-core run (`L2_HTREE_BUDGET=1`):** `5_2_route` in `38m 14s`, LEC **PASS**, setup skew halved **`579.8 → 289.74 ps` (-50%)**, hold **`+26.04 ps` MET**, WNS **`-393.05 ps` (`1,119.8 MHz`)**

### 6. Honest Methodology Note
- Human-directed Spec → Revise → Generate → Test loop using multiple LLMs (Gemini, Claude, Copilot), with all architecture decisions, reviews, and live hardware validation performed by a human.

---

## Proposed Whitepaper Outline

1. **Abstract** — One paragraph: what MicroRISC4 is, why it matters, and the headline numbers (3 GHz @ 7 nm mocked, 48 cores on Spartan-6, 32c + Eth live, self-hosting OS & compiler).
2. **Introduction & Motivation** — The original emulation goal, why the architecture pivoted to a CSP multi-core / GHz-core testbed, and the handoff of emulation to *Particle*.
3. **The MicroRISC4 Architecture** — 16-bit word addressing, dual-slot 8-bit opcodes, 4 registers + shadow bank, flagless indirect branches, and why those constraints simplify the pipeline (and where they hurt).
4. **Hardware Implementation in Intel ROHD** — Why Dart/ROHD over hand-coded Verilog, `CpuConfig` parameterization, MMIO-first optional accelerators (Math, FPU16, FP4/FP8/BF16, SPI, Ethernet), and clock-gating/low-power design.
5. **Scaling Out: Multi-Core & Memory Extensions** — Lean Ring NoC, cross-core mailbox traps, the Memory Conveyor (zero-copy pinned ring), and the `4 × 16K` Bank Switching MMU.
6. **The Software Stack: ACT4, Self-Hosting, and Mr OS** — Atari *Action!*-inspired static-local language, host vs. resident `act4c`, FAT32/LFN OS, modular TCP/IP (`os_tcp.a4`), classic Unix tools (`awk.prg` port of `chawk`).
7. **FPGA Evaluation** — ULX3S-85F (ECP5) and Pano Logic G2 rev C (Spartan-6) scaling tables, area/Fmax/power (`xpwr`), plus a short war story (XST BRAM inference on `panog2_mii_mac.v` saving 6,012 LUTs and lifting `eth_rx_clk` 4.1×).
8. **ASIC Evaluation (OpenROAD RTL-to-GDSII)** — Sky130HD, IHP SG13G2, Nangate45, ASAP7 (both standalone and hierarchical `mr4_quad_top` / 256-core `L2`), Pareto power sweep, and clock-skew reduction results.
9. **Lessons Learned** — What minimalist word-addressed CPUs do surprisingly well (tiny area, multi-GHz pipeline, trivial toolchains) vs. where modern assumptions fight back (no byte addressing, static locals / no recursion, `u16`-only arithmetic, protocol framing, synthesis/PDN quirks).
10. **Human-in-the-Loop LLM Engineering** — Brief reflection on the Spec → Revise → Generate → Test workflow across multiple models.
11. **Future Directions** — Diskless 9P2000 netboot (2-stage UDP→TCP), Colorlight 5A-75B SDRAM benchmarks, further hierarchical ASIC signoff, and carrying lessons into *Particle*.
12. **Conclusion & References** — Summary takeaways + links to repo, `SPEC.md`, OpenROAD, ROHD, and upstream references (`chawk`, etc.).
