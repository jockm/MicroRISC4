# Road to MR4 Synth

## 1. Concept Overview

MicroRISC4 (MR4) is not designed to compete with a modern 24-bit/96 kHz mastering DSP. Instead, its combination of **CSP-style multi-core messaging**, a **Lean Ring NoC**, and **selectable low-precision floating-point coprocessors** (`f16`, `bf16`, `fp8`, `fp4`) makes it unusually well-suited as a **parallel, modular, character-rich hardware synthesizer**—closer in spirit to a hybrid of a Transputer/Occam mesh, an Ensoniq/Amiga sampler, and a Eurorack patchbay.

The core design rule is **split the signal path by number format**:

* Use **linear integer fixed-point (`u16`)** where precision and phase stability matter (phase accumulators, delay lines, sample summing).
* Use **`f16`** where compact floating-point audio signals and forgiving filters help.
* Use **`bf16`** for wide-headroom modulation math (envelopes, LFOs, gain staging, exponential control) and *deliberate* companded lo-fi coloration.
* Use **`fp8` / `fp4`** creatively as waveshapers, bitcrushers, and quantized spectral/distortion stages.

---

## 2. Number Format Strategy for Audio

Every MR4 floating-point format fits in a single 16-bit word, with distinct sonic and mathematical trade-offs:

| Format | Hardware / MMIO | Resolution & Range | Best Synth Role | Avoid Using For |
| :--- | :--- | :--- | :--- | :--- |
| **`u16` (fixed-point)** | Native ALU (1-cycle `ADD`/`SUB`/`SHIFT`) | 16-bit linear (~96 dB SNR); offset binary (`0x8000` midpoint) or explicit two's complement via `SHIFT.AR` | Phase accumulators, pitch tracking, delay lines, reverbs, sample summing | High-headroom intermediate modulation where wrapping clips harshly |
| **`f16` (binary16)** | [`Fpu16Accelerator`](../hdl/mr4/lib/fpu16_accelerator.dart) (`0x0030`–`0x0034`, `CPU_CAPS.b4`) | 10-bit mantissa (~66 dB SNR), 5-bit exponent | Actual audio sample paths, forgiving state-variable / one-pole filters, wavetable interpolation | Long phase accumulators (tuning drift at high phase) |
| **`bf16` (Brain Float16)** | [`Bf16Accelerator`](../hdl/mr4/lib/bf16_accelerator.dart) (`0x0058`–`0x005C`, `CPU_CAPS.b15`) | 7-bit mantissa (~48 dB SNR), 8-bit exponent (binary32 top half, RNE) | ADSR envelopes, LFOs, exponential pitch/cutoff scaling, gain/pan, soft clipping, lo-fi companded grit | Phase accumulators, tight resonant IIR/biquad coefficients, long feedback delays |
| **`fp8` / `fp8x2`** | [`Fp8x2Accelerator`](../hdl/mr4/lib/fp8x2_accelerator.dart) (`0x0050`–`0x0054`, `CPU_CAPS.b14`) | `E4M3FN` / `E5M2`, 2 lanes per 16-bit word | Gritty waveshapers, harmonic distortion, dual-sample packed lo-fi streams, rough formant tables | Clean audio mixing or tuning |
| **`fp4` / `fp4x4`** | [`Fp4x4Accelerator`](../hdl/mr4/lib/fp4x4_accelerator.dart) (`0x0038`–`0x003C`, `CPU_CAPS.b11`) | MXFP4 `E2M1`, 4 lanes per 16-bit word | Extreme bitcrush / saturation effects, ultra-compact modulation/rhythm lookup tables | General audio signal paths |

### Why BF16 Feels Unique in Audio
Because BF16 trades mantissa bits for an 8-bit exponent, it behaves like an **8-bit companded floating-point converter** with virtually unlimited headroom:
* Quiet envelope tails and reverb decays do not abruptly clip or vanish to zero—they gracefully become grainy and quantized.
* Modulation math (like scaling FM modulation index by velocity and envelope) rarely overflows.
* Its limitation is **noise floor (~48 dB)** and **coefficient quantization** in recursive filters, which is why keeping phase and feedback paths in `u16` (or `f16` where appropriate) keeps the synth musical and in tune.

---

## 3. CSP & Lean Ring NoC as a Modular Patchbay

Audio synthesis is naturally a **dataflow graph**:

```text
[Control / MIDI / Seq Core]  --(Trap 14 MBOX)-->  [Voice Cores]
                                                       |
   [Oscillator] -> [Waveshaper (fp8/fp4)] -> [Env/VCA (bf16)]
                                                       |
                                              (NoC chan blocks)
                                                       v
                                          [Mixer / FX Core (u16 / Vec)]
                                                       |
                                                       v
                                               [Audio DAC FIFO]
```

Key architectural principles:

1. **One Core = One Voice or Module:** Dedicating cores to oscillators, voices, effects, or mixing eliminates lock contention and cache-coherency jitter.
2. **Block-Rate Streaming over Per-Sample Messaging:** Sending blocks of **16–64 samples** (16-bit words) per NoC transfer amortizes loop and `TX_DATA`/`RX_DATA` (`0x0020`–`0x0024`) overhead far better than per-sample handoffs.
3. **Trap 14 (`MBOX_SEND`) for Control Events:** Note-on/off, pitch bend, patch selection, and CC automation ride on `0x0025`–`0x0027` asynchronously without polling inside tight sample loops.
4. **Control-Rate vs. Audio-Rate Split:** Because `Fpu16Accelerator` and `Bf16Accelerator` are MMIO coprocessors (and `Fpu16Accelerator` uses iterative zero-DSP engines), run heavy FP modulation math at **control rate** (once per block, e.g., every 32–64 samples) and keep inner per-sample loops in tight `u16` integer math or minimal coprocessor calls.
5. **Synergy with `VectorEngine` (`0x0040`–`0x0047`, `CPU_CAPS.b12`):** The existing SRAM-streaming vector engine (`f16` DMA + stride + accumulator) is a natural fit for block-rate mixing, gain ramps, and short FIR/convolution filters on a dedicated mixer/FX core.

*(Future synergy: on cached SDRAM-backed builds, the Memory Conveyor described in [`road_to_memory_conveyor.md`](road_to_memory_conveyor.md) could rotate entire audio blocks between pipeline stages at sample-block boundaries without per-word NoC framing.)*

---

## 4. What Needs to Be Added (Hardware)

All additions should be optional behind `CpuConfig` flags and expose capability bits in `CPU_CAPS` / `CPU_CAPS2` (matching MR4 conventions, no magic numbers):

1. **Audio Output Peripheral (Proposed `AUDIO_OUT` FIFO):**
   * Small dual-clock or clock-divided TX FIFO fed from the mixer core (e.g., 64–256 words deep).
   * **Registers (proposed new MMIO block, unallocated above `0x005C`):**
     * `AUDIO_DATA` (W): Push stereo or mono sample word(s) to TX FIFO.
     * `AUDIO_CTRL` (R/W): Enable, mono/stereo mode, sample-rate divider preset, FIFO watermark IRQ enable.
     * `AUDIO_STAT` (R): FIFO level, empty/full/underrun flags.
   * **Backend options:**
     * **1-bit Sigma-Delta / PWM DAC** for minimal pin count on FPGA dev boards (e.g., simple RC filter).
     * **I2S Master TX** (`BCLK`, `LRCLK`, `SDATA`) for clean 16-bit external DAC boards / PMODs (e.g., on ULX3S).
2. **Audio Frame / Sample-Rate Timer (Optional Interrupt):**
   * Generates a periodic tick (e.g., once per audio block of 32/64 samples, or at control rate 1 kHz) so the mixer core wakes deterministically and never drifts or underruns the DAC FIFO.
3. **MIDI / Control Input (Low-Hanging Fruit):**
   * Reuse the existing `UART_RX` (`0x000E`) with a configurable baud divider option for standard **31.25 kbps MIDI** (with minimal optocoupler hardware) or USB-UART serial MIDI from a host PC.
4. **Optional Fast Audio Helpers (Measure First):**
   * Profile real voice kernels before adding silicon. Candidate upgrades only if MMIO overhead proves limiting:
     * Single-cycle or low-latency **signed Q1.15 multiply-accumulate** option in `MathAccelerator` (or reusing `VectorEngine` DMA for block ops).
     * Direct hardware **LUT/ROM slice** for a 256- or 1024-word sine wave to save precious RAM on small BRAM cores.

---

## 5. Compiler, Simulator & OS Support

1. **Simulator Audio Sink (`mr4sim.py`):**
   * Add an optional simulated `AUDIO_OUT` peripheral flag (e.g., `--audio-out out.wav --sample-rate 32000`) that captures words written to `AUDIO_DATA` directly into a standard `.wav` file.
   * This lets developers **actually hear** `u16` vs `f16` vs `bf16` vs `fp8` quantization before touching FPGA hardware.
2. **ACT4 Audio Conventions & Intrinsics:**
   * ACT4 only has unsigned `u16` integers; provide clear helper macros/inlines for:
     * Offset-binary (`0x8000` midpoint) conversions to/from `f16`, `bf16`, `fp8`.
     * Soft-clipping and saturating `u16` mixing.
     * Optional `VectorEngine` block-mix / FIR intrinsics when `CPU_CAPS.b12` is present.
3. **Mr OS / Multi-Core Loader Support:**
   * Minimal audio-worker bootstrap image (or `mr4os` `.PRG` loader) that pins voice kernels to specific NoC core IDs and establishes the ring routing table.
   * Lock-free audio block pacing conventions between voice cores and the mixer core.

---

## 6. Software Ecosystem to Build

1. **Core DSP Library (`mr4src/act4/lib/synth_dsp.a4`):**
   * `u16` phase-accumulator oscillators (sine LUT, saw, square, triangle, noise LFSR).
   * `bf16` / `f16` control-rate ADSR envelope generator and LFOs.
   * `fp8` / `fp4` creative waveshaper / bitcrusher distortion blocks.
   * One-pole / state-variable filter (`u16` and `f16` variants for A/B listening).
   * Simple Karplus-Strong plucked-string and 2–4 operator FM voices.
   * Block mixer with optional saturation/soft-clipping.
2. **Patch & Routing Runtime:**
   * Lightweight message protocol over `MBOX_SEND` (note-on, note-off, velocity, pitch bend, CC, patch-load).
   * Declarative patch topology mapping logical modules to core IDs along the Lean Ring NoC.
3. **Sequencer / Tracker / MIDI Bridge:**
   * A compact console tracker or pattern sequencer running on a control core (or Mr OS app) over UART.
   * Host Python bridge script forwarding live USB-MIDI or keyboard input into MR4's UART/NoC control channel.
4. **Audio Analysis & Testbench Scripts:**
   * Automated offline comparison script generating `.wav` renders, SNR/THD measurements, and spectrograms across `u16`, `f16`, `bf16`, `fp8`, and `fp4` paths so design choices are backed by both ears and numbers.

---

## 7. Suggested Phased Roadmap

### Phase S1: Offline Sound Lab (Simulator Only)
* Add `--audio-out <file.wav>` capture to `mr4sim.py`.
* Build a single-core ACT4 demo rendering a test melody through `u16` phase accumulation + `bf16` ADSR/mod-index vs `f16` vs `fp8` waveshaping.
* Measure cycle counts per 64-sample block and listen to the quantization character.

### Phase S2: Multi-Core Ring Patchbay (Simulator + ROHD Test)
* Run a 4–8 core ring: 1 control/sequencer core, 2–6 voice cores, 1 mixer/FX core.
* Stream 32- or 64-sample blocks over Lean Ring NoC (`0x0020`–`0x0024`) with note events on Trap 14 (`0x0025`–`0x0027`).
* Experiment with `VectorEngine` block mixing on the mixer core.

### Phase S3: Hardware Audio Output (ROHD + FPGA)
* Implement the optional `AudioOut` FIFO peripheral in Dart/ROHD with `I2S` and/or `PWM/Sigma-Delta` backends and a `CPU_CAPS` feature bit.
* Add a ROHD testbench verifying FIFO flow control, underrun flags, and exact bit output.
* Target ULX3S (or equivalent FPGA board) and verify LUT/FF/BRAM overhead stays small.

### Phase S4: Playable Instrument
* Add MIDI/UART control input (31.25 kbps or host serial bridge).
* Build a compact Mr OS tracker/patch-editor app or live interactive shell control.
* Ship a small collection of signature MR4 patches highlighting what `bf16`, `f16`, `fp8`, and `fp4` uniquely sound like.
