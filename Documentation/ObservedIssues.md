# Observed Issues

## Where do we go from here? (Phase 5)

We are approaching the theoretical limits of performance with MR4.  Phase 5 will be about getting as close to them as possible, while also enchaning the Mr4OS, New Floating/Vector types, Act4 Language, and generally making it ready for prime time.  Areas of focus are:

### Speed
Section 5 of (Roadmap Phase4)[Roadmap_Phase4.md] details what are believed to be the reasonable speed maximums.  We need to see just how close to the high end of those ranges we can get.  Up tille now we have mostly been satisfied with hitting the lower end of the numbers, but I would like to get as high as is reasonably possible. 

### Mr4OS

#### ThinServer
The Colorlight board we are currently using does not have enough biditectional IO available to implement a SD Card, or anything besides a uart really.  With this in mind the (Thin Server)[https://github.com/jockm/ThinServer] project was created.  It provides file serving, a ui server, remote console, and time services.  We need to enhance the OS to support time calls, support using the network file system, switching between local and remote console, and sending and recieving UI messages to the UI server.  This will include some basic examples of UI programs

#### Shell Improvements
We need to enhance the shell to support IO redirection (and the needed OS level calls for this), some basic form of pipelines, as well as enhancing the shell to be a bit more useful with expression evaluation (no matter how simple), if/else, while loops, etc

#### Software Tools and More
We need more unixy tools ala the Software Tools book.  These would include: more, wc, diff, tail, some kind of find files tool, the equivilent of ls -l, a version of mbuild written in act4 for the OS, a runoff/text formatter, etc. Some of these could be combined to make a man like tool to provide in os help.

It would be nice to have a couple of games as well.  Maybe checkers, adventure (if possible), or the like.  Suggestions welcome.

### New Floating Point Type and Vectors
In addition to the existing FP16 type, I would like to introduce a new type FP4x4 which is a 16 bit word with 4 FP4s in it (See the Utility of FP4x4 conversation in Google Gemini's MiniRISC4 notebook).  A simple FP4 type can be implemented as a special case of FP4x4 with only the bottom 4 bits filled.  

And the requisit modifications to the Act4 language, of course.

Once that has been added we can add vectors of FP16 and FP4x4 as optional additional enhancements to the floating point system and Act4 language (we need to discuss what that means)


### Act4 language
I don't have a fixed goal here, but we should look for obvious missing features, build a standard library of useful features (and a way to only bring in just the used code), etc

## Where do we go from here? (Phase 5b)

### Act4 Conditional Compilation
It would be nice to add conditional compilation to lthe language. So to achive this we will extend the `import` syntax to take an optional `[condition]` syntax:

`import[NORMAL_SHELL] os_shell.a4` will import the file `os_shell.a4` if an only if the constant NORMAL_SHELL is not 0.

`import[!NORMAL_SHELL] x_shell.a4` will import the file `x_shell.a4` if an only if the constant NORMAL_SHELL is 0 or not defined.

It would be nice to get to the point where development for the os can happen within the OS

### Mr4OS

#### Name
While the official name is MR4 OS, adopt the more whimsical alias "Mr OS" as much as possible in the documentation, code, etc

#### BootOS
In the particleman os over in the Particle project, we have the idea of StubOS which is a small bootloader that then loads the OS from SDCARD or ThinServer.  I would like to introduce a similar idea here.  We will call it BootOS, it is copied into Core 0's memory from SPI at boot time, and it contains just enough to boot from SDCard if it is present, or Thin Server if the network is present, display messages to the console, and set the boot configuration.

It then loads a file call MR.OS from the root of the boot device into memory, and then continues to boot the full operating system from there.  This also mean we one day might be able to compile Mr OS on Mr OS and then reboot into the new version of the OS.

#### Network support
Thin Server gives us a network proxy API we need to add support for it

#### Long file names
It would be nice to support file names that are longer than 8.3.  Thin Server supports 31 character names (iirc), so perhaps we can adopt something like that without going to the full 255ish names of FAT32

### Documentation!

At this point we want to make sure all documentation is up to date, all programs print usage (or at least respond to --help for something like `cat`), the OS has a tutorial, etc

---

## Where do we go from here? (Phase 6)

With Phase 5 we have reached a realistic level of performance, and a more mature operating system.  While no system is ever *done*, it has reached a reasonable level of completeness.  It can stand on it's own, one can do resident development on it, and the like. So what remains is refinement.

### MR4 Core, etc

#### 256-Core ASAP7 7 nm Inter-Supertile Pipelining & PDN Closure

- **Context (Phase 5 Q.4 baseline, 0 DRC, `mixed` Vt, 8-stage, `BTB=16`, `sramDiv=3`):**
  - `mr4_node256_tile_asap7` (Level 0, 1 core): **2,809.57 MHz** (internal FF→FF MET > 2,857 MHz, `sram_clk` MET +191.25 ps, VDD IR 0.78%, VSS IR 0.75%).
  - `mr4_supertile16_asap7` (Level 1, 16 cores): **~2.0 GHz** real internal tile→tile (`u_tile_0_2 -> u_tile_0_1`, `-138.16 ps` @ 360 ps; reported 1,141.93 MHz reflects ideal-vs-propagated SDC clock latency on `n0_out_payload[9]`).
  - `mr4_node256_asap7` (Level 2, 256 cores, 9.15 mm², 1 MB SRAM): **1,327.94 MHz** (`wns=-393.05 ps`, 93% util, avg IR VDD 1.0% / VSS 0.8%, worst-case hotspot VDD 27.80% / VSS 43.21%).
- **Root Cause:** Local CPU and single-tile router already close > 2.86 GHz. Frequency drops at Levels 1 and 2 because adjacent macro boundaries (`mr4_mesh_tile_256` and `mr4_supertile_4x4`) are wired combinationally across 24–32 µm channels with no pipeline register slice, and coarse `M8`/`M9` PDN straps create localized IR hotspots at 9.15 mm².
- **Work Items:**
  1. Add a 1-deep registered skid buffer (reuse pattern from `hdl/mr4/lib/mesh_router.dart`) on inter-supertile NoC links (`valid`/`type`/`src`/`dst`/`payload`/`ready`) and boot-wave outputs in `hdl/mr4/lib/mr4_node256.dart` (gated by an opt-in flag, e.g. `--pipeline-inter-supertile`, to preserve existing tests). Optionally register inter-tile hops inside `Mr4Supertile4x4` as well.
  2. Tighten `asic/mr4_supertile16_asap7/constraint.sdc` I/O delay constraints to account for propagated macro clock latency instead of ideal `0 ps` pads.
  3. Densify `M8`/`M9` straps / bump grid in `asic/mr4_node256_asap7/pdn_asap7.tcl` to eliminate the worst-case VDD/VSS IR hotspots.
  4. Verify protocol equivalence (no dropped/duplicated flits under backpressure) via `make asic-node256-check` and Verilator simulation (`make asic-node256-verilator`), then re-run `asap7-node256-flow` (~2.5 h / ~27.5 GB RAM).
- **Target:** Level-2 `mr4_node256_asap7` ≥ **2.5 GHz**, **0 DRC**, worst-case VDD/VSS IR drop **< 5%**.
- 
#### New Floating Point Types
We should explore BF16, Posits, and LNS floating point types either as replacements for FP16, or more likely as an additional type(s). In addition we should add FP8x2 and thus FP8 as an option. Question: should we make vector and matrix size configurable?

#### Make Sure We Are Using ROHD To The Fullest

The latest version of ROHD is much more efficient at simulating memory now, we might not need the compile iverilog option.  Additionally we are taking advantage of all of the ROHD features we can, CoSim, the debugger, waveform viewer, etc and then especially:

#### ROHD-VF

The ROHD Verification Framework could be invaluable in building out better tests, we should investigate

#### ROHD-HCL

The ROHD Hardware Component Library is a valuable collection of pre made, vetted, and tested components.  We should make sure we are using them whereever we can, and make sure we have a very good reason if we don't

#### Port to Pano G2
Ethernet, max cores, etc

### Mr4OS

#### Possible Resident Compiler/Assembler Refactors
Right now the built in `ASM.PRG` and `ACT4C.PRG` are single files that do everything.  However this carries some limits with it.  We should investigate if it might make sense to break these programs into multiple sub programs (`ASM_1.PRG`, `ASM_2.PRG`, etc; or `ACT4C_1.PRG`, `ACT4C_2.PRG`, etc) that have a master or shell program (`ASM.PRG`, `ACT4C.PRG`) that triggers each sub program (either writing temp files or using `spawn` and streaming the data between them).

This has the potential to allow for bigger programs, more symbols, or the like to be supported.  However as it would slow down the process we should make sure the gains are real, significant, and well defined to decide if they are worth making.

I am not sure if we need this or not, but I would like to explore/discuss if it would be useful or not.

### Code Cleanup
No Magic Numbers! Proper constants everywhere! All os relateded constants in sys.a4.  Function level comments, code level where appropraite. Nice modular functions where possible.

---

## Where do we go from here? (Phase 7)

This is a pretty accomplished system and OS, but it is power hungry. It is time to focus on power consumption

### MR4 Core, etc

#### Sleep
We need the ability to put a core to sleep and be woken up by a trap.  This way they don't draw power when sitting idle waiting for a program

#### Explore Event Driven Sleep
Allowing parts of the core to sleep until they are activated.  This could be very useful for low power operation.

#### Power Consumption
We now run very fast, but we are power hungry.  64K cores can fit in the size of a credit card but needs 5000A at 0.77v 1.8v.  We need to explore making power consumption lower.  It's hard to establish a goal here but I would like a version of a cluster that can run with passive cooling only from a USB3.x Power Bank if at all possible.

So we need to investigate low power options, including turning off parts of the core not in use.

#### Memory Conveyer
See (Road to Memory Conveyor)[road_to_memory_conveyor.md]

#### Port to Pano G2
Ethernet, max cores, etc

#### Pushing Past the Nangate 45 nm ~1.96 GHz Ceiling
At **1.956 GHz** (511 ps period), the 8-stage `mr4_asic_fakeram` core is near the textbook single-Vt ceiling for academic Nangate 45 nm (~15–20 ps FO4 delay; ~390–430 ps logic budget per stage after FF `clk→Q`, setup, and skew; `sram_clk` already has +0.65 ns slack at `sramDiv=4`). Future levers to explore:
- **Multi-Vt / faster standard-cell library (biggest win, zero RTL change):** Commercial 45 nm/40 nm libraries with LVT/ULVT/SLVT cells typically reach ~2.5–3.5 GHz (matching ASAP7 `mixed` Vt).
- **Deeper pipelining (8 → 10–12 stages):** Splitting the critical EX ALU/forwarding/branch stage may reach ~2.2 GHz, though fixed ~100–130 ps FF overhead and branch mispredict penalties yield diminishing returns.
- **Pre-decode during `IF`/L0 refill:** Push more control decode ahead of the `ID`→`EX` boundary (extending `idConsumesWordQ` and pre-inverted forwarding latches).
- **Latch-based time borrowing (pulsed latches):** Transparent latches can borrow slack across adjacent stages (~10–15% Fmax) at the cost of harder OpenROAD STA/sign-off.
- **Throughput over Fmax (best ROI on 45 nm):** Dual-issue execution on the dual-slot 16-bit ISA or scaling core count beats chasing the last 10–15% of clock speed.

---

## Where do we go from here? (Phase 8)

### Memory Conveyer
See (Road to Memory Conveyor)[road_to_memory_conveyor.md]

### Bank Switching/Simple MMU
Looking at the CL5, ULX3S, and Pano G2 we run out of LUTS before we run out of SDRAM/DDR. This raises the possibility of adding some kind of bank switching/crude memory mapper to the system, so every core could get an additional 64Kx16 bank of memory that could be mapped into regions of memory for additional regions of code/data.  

### Port AWK to Act4/Mr OS
If you can only have one scripting language, let it be awk.  Look at:

- One True AWK https://github.com/onetrueawk/awk
- WAK https://github.com/raygard/wak
- Busybox AWK https://busybox.net/downloads/BusyBox.html
- **chawk https://github.com/Superchig/chawk** our choice
- mawk https://invisible-island.net/mawk/

## Where do we go from here? (Phase X)

At this point we have reached a point of completion where I want to start talking about it in public.  It needs hand some hand written things:

- A presentation/deck that gives an overview of 
    - The history
    - Goals
    - MR4 core
    - Mr OS
        - BootOS
    - Pocket Supercomputer
- The oral history of the project
- The vision of a pocket supercomputer


- All my CPUS
  - built on using CSP
  - built on a network on chip
  - built to have a memory conveyor 
    - Fast Safe Shared Memory with no chance of collisions
  - built to behave like supercomputers
    - a node is 256 cores
    - a cluster is 256 nodes
    - etc
-  MicroRISC4 (aka MR4)
  - Very Fast
  - 4 16 bit registers
  - 22 8 bit instructions
  - 64Kx16 address space
    - With bank switching
  - kinda weird
  - Lots of low precision floating point support
  - Very simple C like language called Act4
    - Based on Action! for atari 8-bit computers
- Particle
  - Not Fast Yet
  - 16 32 bit registers
  - 32 bit address space
  - Very traditional RISC
  - Missing many MR4 features
  - Will be much more advanced
  - Action language
    - Like a hybrid of Go and Rust with Jock invented features
- Operating Systems
  - One core runs the OS
  - All the other cores run a process
  - MR4OS (Mr OS)
    - DOS like monokernel
    - Simple Scripting
    - No loadable drivers
    - Relies on user programs for features
  - ParticleMan
    - "Modern" OS
    - loadable drivers
    - More advanced shell
    - Hybrid Kernel

- MicroRISC4 Project
  - Inspirations:
    - Transmeta
    - Transputer
    - Data General Nova
    - 6502
  -Original Purpose
    - Emulating other CPUs
    - Terrible at it
    - Great testbed for manycore/supercomputer design
    - Spawned Particle/Parcore
  - MicroRISC4 CPU (aka MR4)
    - Highly modular, every feature can be enabled individually
    - 16 bit unsigned integer only CPU with 8 bit long instructions
      - 64Kx16 addresses (128K bytes)
      - 4 registers, no hardware stack
      - Two instructions are packed into a word
      - 22 total instructions
      - Memory Mapped IO triggered coprocessors for everything else
        - FIFOs to talk to each other
        - Serial Port
        - I2S audio
        - Memory Conveyor
          - Top 1Kx16 of memory can be rotated to the next core in line
          - Fast Safe Shared Memory with no chance of collisions
        - Simple MMU
          - There are 4 16Kx16 banks
          - Each core can have between 0-255 banks to put in each slot
          - For additional code/data
        - Floating Point
          - ALU, including Matrix and Vector operations for
            - FP16
            - BF16
            - FP8
            - FP8x2 (two FP8s in one word)
            - FP4
            - FP4x4 (four FP4s in one word, aka a "mini vector)
    - Designed for many cores on a single die interconnected by their own network
    - Pocket Supercomputer
      - 256 cores make a Node
      - 256 nodes make a cluster (65,536 cores)
        -  The size of a credit card
      - 256 clusters make a megacluster (~16.7 million cores)
      - 256 megaclusters make a gigacluster (4.2 billion cores)
  - Act4
    - Programming Language for the MR4 CPU
    - Inspired by the Action! programming language for the Atari 8-bit computer
    - All variables are static on the heap
    - Two small simulated stacks:
      - Return address stack
      - Argument stack if a function has more than 4 arguments
    - Supports all of MR4's features
      - Uses CSP semantics for communicating Core to Core
  - MR4OS ("Mr OS")
    - Simple DOS-like Operating System
      - Inspired by bits of these DOS'
        - MS-DOS
        - RDOS (Data General)
        - RSX-11 (DEC)
        - Helios
          - Unix like OS for transputer
            - One Process per CPU
      - Monolithic Kernel
        - All drivers are built into the Kernel
          - But in the case of networking may rely on code running in a different core
    - Boot from 
      - SD Card
      - Network (via ThinServer)
    - Single user
    - One process per core
    - Simple shell
      - Forground processes (has the console)
      - background processes (doesn't have the console)
      - IO Redirection
      - Pipelines (One process per core, using CSP to communicate)
      - Scripting (like a mix between bourne shell and DOS)
    - Included Programs
      - xi, vi like editor
      - edit, nano like editor
      - ports of the "Software Tools" book
      - AWK clone
      - TCL subset clong
      - Resident assembler and ACT4 compiler
      - some games
        - 2048
        - checkers
        - a rogue-like
- Thin Server
  - Rust program
  - Custom Protocols over UDP & TCP/IP
    - File Serving
    - Clock Services
    - Remote Console
      - Emulated ANSI terminal
    - Network Proxy
    - Immediate Mode UI (via egui)
    - VNC-like remote graphics (not implemented yet)
  - 9P (aka 9P2000) over TCP/IP
    - File serving
    - Mounting local programs as endpoints in the filesystem
- Particle & Parcore
  - Follow on project from MicroRISC4
  - Particle
    - 32-bit CPU
      - 64-bit planned
      - Moves most of the MMIO features to instructions
      - 8/16/32/64 bit word operations
      - Much more classic RISC design
      - 16 Registers
      - 16 bit instructions
      - Coprocessor Interface
        - Floating point (not implemented yet)
        - MMU (not implemented yet)
    - LLVM-Tablegen support
      - All LLVM languages can cross compile to Particle
  - Molecule
    - Any collection of Paricles is called a Molecule
      - Same network on chip as MR4
      - Same Pocket Supercomputer features as MR4
      - Same memory conveyor (not implemented yet)
  - Parcore
    - A molecule dedicated to emulating other CPUs
      - Emulation (implemented for RISC-V)
      - To be implemented
        - Instruction reordering
        - peephole optimizer
        - JIT
        - In core profiling
        - More stuff!
  - Action Programming Language
    - Much more advanced than Act4
    - Code Generators
      - Particle
      - LLVM
        - Supports Windows/macOS/Linux on x86-64 and ARM
    - Inspured by Go and Rust
      - More go like semantics
        - not a slavish copy
      - No Pointers, only references
        - Rust inspired borrow logic
      - All arrays/collections are bounds checked
        - Compiler option to disable for constrained environments
      - No Garbage Collection
        - Might be added as an option
        - As automated cleanup as possible
      - Go/Rust like types (structs)
        - Type composition instead of inheritance
      - Go like package system
      - "Novel Generic Syntax"
        - Declaration:
          - [Self, K, V] V getOrDefault(Self target, K key, V fallback) {...}
        - Must be aliased into concrete form before use:
          - Port.getOrDefault = [Self, K = u16, V = u32] V getOrDefault(Self, K, V);
  - ParticleMan OS
    - Operating System in two parts
      - StubOS 
        - Bootloader/Very minimal OS
          - SD Card
          - ThinServer Protocols
          - 9P2000
    - Inspired by
      - Mr OS
      - Helios
      - Minix
    - The kernal is sort of monolithic
      - Modules
        - Uses position independant code to relocatable
          - Inspired by Motorola 6809/68000
          - First Gen Limited to 64K
            - Larger is possible with some workarounds
        - Modules cooperatively multitask inside the kernel
        - At boot time modules are loaded for
          - Drivers
          - Monitors (services)
          - "Mini Programs"
            - Shell
            - Kernel Internal Cron Tasks
      - Driver interface is inspired by V7 Unix, with modifications
      - Posix compatibility will come from an API layer down the line
      - Currently Single User, will be Multiuser
      - Feels more Unix/Linux like
      - Shell 
        - Forground processes (has the console)
        - background processes (doesn't have the console)
        - IO Redirection
        - Pipelines (One process per core, using CSP to communicate)
        - Scripting (much more bash like)
      - Included Programs
        - xi, vi like editor
        - edit, nano like editor
        - ports of the "Software Tools" book
        - some games
          - 2048
          - checkers
          - a rogue-like
        - To come
          - Resident compiler
          - Resident assembler
          - Scripting Language(s)
