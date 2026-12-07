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