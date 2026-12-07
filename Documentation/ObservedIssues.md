# Observed Issues

## Resident compiler bug:

The program `/work/hi.a4`:

```
// HI.A4 - Your classic Hello World example, only briefer
// From /WORK, compile, assemble and run it with:
//   ! ACT4C HI.A4 HI.ASM
//   ! ASM HI.ASM HI.PRG
//   ! HI.PRG

import "sys.a4";

void main(void) {
    sys_puts("Hi World!\\r\\n");
    sys_exit(0);
}
```

Cannot compile because it gives an error about too many tokens (NB get exact error).  You have to comment out sys.a4.  However if you do, you get the error:

```
mr4:/WORK> !act4c hi.a4 hi.asm
act4c: hi.a4:9:5: parse error: unknown function
```

which is complaining about sys_puts(), it has to be s_puts() and s_exit().  Which means the same program won't cross compile and compile resident.  For the compiler to be truly resident it needs to be able to run the exact same symbols for syscalls

## XI is Glacial

Editing a file and navigating down, without changing anything, redraws the entire screen every time.

At minimum movement shouldn't redraw, redraws should be localized to the line affected.

From the (kernel.md)[https://github.com/jockm/Particle/blob/main/Documentation/ParticleMan/kernel.md] document in the Particle project, there are some core reasons for the slowness:

    In Mr4OS, starting a program or reading a file is very slow. From reading its code (not measured), the causes are:

    * **The SD card is read a byte at a time:** one register write and a busy-wait per byte over SPI (about 12 MHz at most), through a function call each.
    * **Every word costs a subroutine call.** The worker stub's copy loop calls `_noc_rx_word` for each 16-bit word, and its jumps are built with `LOAD16`: about ten instructions to move two bytes. Core 0 pushes each word from ACT4 the same way.
    * **One request at a time, polled.** Core 0 serves OS calls from the same loop as the shell (`msg_pending`), with one shared sector buffer, and each read moves a small, fixed number of words and waits a full round trip before the next.
    * **Small receive FIFOs** (16 words) with flow control, so a sender often stalls.

So to improve performance we need structural changes in Mr OS, and in xi. I have done a minor tweak to uart_puts, but the whole thing should be hand optimized assembly, but the big problem is syscalls back to the kernel

---

We are not done.  We have to address a couple of things:

## Resident compiler

I have no idea what act4_sh is or what it does.  I think it is a wrapper for compiling the compiler giving some needed support, but I am not sure.   The name SH.PRG for it is not good, since it makes it sound like it is an alternate command shell.  Additionally it uses different names for the syscalls.  So I cannot compile and run the new HI.A4 program for two reasons:

1. the syscall differnces
2. the import statement generates an error that there are too many symbols.

I accept the resident compiler may not be able to include the library, but we need a workaround (much like we do with common.inc) so I can both cross compile and resident compile any program the same way with simular commands

I would like to get to a point where one day we can develop the OS, new tools, etc inside of the OS and it not be horribly painful

## MR4OS Performance
Program loading is glacial, the xi editor also has glacial screen updates, and both come from the same place: syscalls are slow when transfering more than a handful of bytes.  As I plan for an operating system for your sister project (Particle), I asked for an analysis of why these things are slow.  You can find it here: https://github.com/jockm/Particle/blob/main/Documentation/ParticleMan/kernel.md

I don't want to change SPI now; optimizing sys_puts() would be nice, and I did a small bit of it already; but fifo stalls feel like the biggest issue.  Do you agree, and what can we do about it?

## Ultimate speed goal
We have done amazing work and I am very impressed with how fast we can run.  What I am curious about is how far we can go.  What do you think is a reasonable estimate of how fast we can get at 130nm, 45nm, and 7nm?