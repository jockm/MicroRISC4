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