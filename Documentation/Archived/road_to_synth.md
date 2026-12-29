# Road to MR4 Synth

> **Status: Completed & Archived.** For user-facing documentation, pinouts, build commands, and bringing up `SYNTH.PRG`, see [`../mr4_synth_guide.md`](../mr4_synth_guide.md).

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

All additions should be optional behind `CpuConfig` flags. Because primary `CPU_CAPS` (`0x001C`) bits `b0`–`b15` are all assigned, new audio capability bits should live in **`CPU_CAPS2` (`0x001D`)** (currently `b0`=Sleep, `b1`=Conveyor, `b2`=Banking; next free bit is `b3`, e.g., `CAP2_AUDIO_I2S`). Matching MR4 conventions, all MMIO addresses and bitmasks must be defined as named constants in `constants.dart` / `lib/`.

1. **Audio Output Peripheral (Proposed `AUDIO_OUT` / I2S TX FIFO):**
   * Small dual-clock or clock-divided TX FIFO fed by the **final core in the pipeline** (e.g., 64–256 stereo frames / 128–512 words deep).
   * **Registers (proposed new MMIO block above `BANK_SEL0..3` at `0x0060`–`0x0063`, e.g., `0x0068`–`0x006B`):**
     * `AUDIO_DATA` (`0x0068`, W): Push mono or interleaved L/R sample word(s) to TX FIFO.
     * `AUDIO_CTRL` (`0x0069`, R/W): Enable, mono/stereo mode, 16-bit signed/offset-binary input select, FIFO watermark IRQ enable, soft reset/flush.
     * `AUDIO_STAT` (`0x006A`, R): FIFO fill level, empty/full/watermark flags, sticky underrun flag (write-1-to-clear).
     * `AUDIO_DIV` (`0x006B`, R/W): Clock divider preset for sample rate (`BCLK`/`LRCLK`, e.g., 16 kHz, 24 kHz, 32 kHz, 44.1 kHz, 48 kHz; derived from system clock).
   * **Backend options (Colorlight 5A-75B & ULX3S-85F):**
     * **I2S Master TX (Primary):** `BCLK`, `LRCLK`, `SDATA` (plus optional `MCLK`) for clean 16-bit stereo external DAC boards / PMODs (e.g., PCM5102A / UDA1334A).
     * **1-bit Sigma-Delta / PWM DAC (Optional Config Flag):** Minimal-pin-count fallback for quick bring-up on both Colorlight 5A-75B and ULX3S-85F using a simple RC filter.
   * **Single-Core Ownership (`coreId == numCores - 1`):** Only the **highest-numbered core** attaches the `AUDIO_OUT` MMIO block (`0x0068`–`0x006B`) and exposes `CAP2_AUDIO_I2S` in `CPU_CAPS2`. All other cores keep lean wiring with zero extra audio bus fanout.
2. **Audio Frame / Sample-Rate Timer (Optional Interrupt):**
   * Generates a periodic tick (e.g., once per audio block of 32/64 samples, or at control rate ~1 kHz) so the pipeline wakes deterministically and never drifts or underruns the I2S FIFO.
3. **MIDI / Control Input (Low-Hanging Fruit):**
   * Reuse the existing `UART_RX` (`0x000E`) with a configurable baud divider option for standard **31.25 kbps MIDI** (with minimal optocoupler hardware) or USB-UART serial MIDI from a host PC.
4. **Optional Fast Audio Helpers (Measure First):**
   * Profile real voice kernels before adding silicon. Candidate upgrades only if MMIO overhead proves limiting:
     * Single-cycle or low-latency **signed Q1.15 multiply-accumulate** option in `MathAccelerator` (or reusing `VectorEngine` DMA for block ops).
     * Direct hardware **LUT/ROM slice** for a 256- or 1024-word sine wave to save precious RAM on small BRAM cores.

### 4.1 Recommended Floating-Point & Vector DSP Enhancements (Prioritized)

`Fpu16Accelerator` (`0x0030`–`0x0034`) currently uses opcodes `0x0`–`0xD` (**`0xE` and `0xF` are free**). `Bf16Accelerator` (`0x0058`–`0x005C`) uses all `0x0`–`0xF`, so any new BF16 op would use an upper command bit (e.g., `wdata[4]`).

| Priority | Feature | Target Unit | Encoding / Cost | Why It Helps Audio DSP |
| :--- | :--- | :--- | :--- | :--- |
| **P1 (Highest ROI)** | **`Q1.15 ↔ f16` / `bf16` mode** | `Fpu16`, `Bf16` | Control bit (e.g., `wdata[14]`) offsetting exponent by `±15`; near-zero gates | Eliminates a `× 1/32768` / `× 32768` multiply on every sample entering/leaving the FPU |
| **P1** | **`FMA` / `FMAC`** | `Fpu16` | Free opcode `0xE` + accumulator (`RES` or `0x0035 FPU_ACC`) | Cuts filter (`y += c*(x-y)`), SVF, biquad, mix, and crossfade MMIO traffic ~2× with less rounding noise |
| **P1** | **`FSAT` (symmetric clamp)** | `Fpu16` | Free opcode `0xF`; 1-cycle compare reusing `FMIN`/`FMAX` logic | Single-op hard clip to `[-1.0, +1.0]` (or `[-|B|, +|B|]`) before `FTOI` / output |
| **P2** | **Flush-to-Zero (FTZ) toggle** | `Fpu16`, `Bf16` | Optional control bit in `*_CMD_STAT` | Cleanly snaps subnormals to `0` in long filter and reverb feedback tails |
| **P2** | **Block `soft-clip` + `f16 → Q1.15`** | `VectorEngine` (`0x0040`–`0x0047`) | DMA mode/opcode extension | Processes an entire 32-sample block on the `SINK_I2S` tail core in one DMA pass |
| **P3 (Optional)** | **BF16 `exp2` / `log2` approx** | `Bf16` | Upper command bit (`wdata[4]`); small piecewise/poly unit | BF16's 8-bit exponent maps directly to octaves/dB — fast MIDI→Hz, cutoff tracking, and ADSR curves |
| **Skip (Do in SW)** | Hardware `sin`/`cos`/`tanh` ROMs, full biquad engine | — | High LUT/ROM cost | Better served by a 256-word BRAM sine LUT, cheap `x/(1+\|x\|)` soft-clip, and `fp8`/`fp4` waveshapers |

---

## 5. Dynamic Pipeline Architecture (Orchestrator + Spawnable Core Workers)

Rather than compiling one monolithic synth binary, MR4's Mr OS multi-core CSP runtime (`lib/csp.a4`: `spawn()`, `chan`, `send()`, `recv()`, `select {}`) lets a **controller program** assemble, re-wire, and hot-swap live DSP pipelines across worker cores.

### 5.1 System Topology

```text
                       [ThinServer UI / UART Console / MIDI]
                                         |
                                         v
                    +----------------------------------------+
                    | Core 0: Synth Host (SYNTH.PRG)         |
                    | - Owns UI, sequencer, patch table      |
                    | - Spawns/kills worker .PRG binaries    |
                    | - Sends Trap 14 control/param updates  |
                    +----------------------------------------+
                       |         |          |            |
                spawn()+cfg   MBOX       MBOX         MBOX
                       v         v          v            v
  [Core 1: OSC.PRG] --(CSP)--> [Core 2: FILT.PRG] --(CSP)--> [Core 3: DELAY.PRG]
    sink = SINK_CSP              sink = SINK_CSP               sink = SINK_I2S
                                                                      |
                                                                      v
                                                            [I2S TX FIFO @ 0x0068]
                                                                      |
                                                                      v
                                                             External DAC / Audio
```

* **Core 0 (Host / Orchestrator):** Runs `SYNTH.PRG` under Mr OS. It never touches per-sample audio; it manages the patch graph, spawns DSP worker `.PRG` files onto free cores, sends note/CC/parameter messages via Trap 14 (`MBOX_SEND`), and updates the UI.
* **Cores 1..N (DSP Workers):** Each stage (generator, filter, waveshaper, envelope, mixer, delay, reverb) is a standalone Mr OS `.PRG` compiled with `--org 0x0400 --nopreamble` and launched via `spawn("/bin/osc.prg")`.
* **Last Core Writes I2S Instead of CSP:** Every worker supports a configurable **sink mode**. Intermediate cores forward processed audio blocks to `downstream_core` using `send(out_chan, word)`. The **final stage in the pipeline** sets `sink_mode = SINK_I2S` and writes its output block directly to `AUDIO_DATA` (`0x0068`), avoiding an extra core hop solely for output (a dedicated `MIXER.PRG` can also serve as the final `SINK_I2S` core when summing parallel branches).

### 5.2 Uniform Worker Contract (ABI)

Every spawnable DSP module shares a small common header (`mr4src/act4/lib/synth_worker.a4`) so the host can manage any module identically:

1. **Startup Handshake (via `recv(CHAN_RX)`):** Immediately after `spawn()`, the host sends a compact config packet:
   * `host_core` — Core ID of `SYNTH.PRG` for status/ACK replies.
   * `upstream_core` — Source core ID (or `CORE_NONE` for generators).
   * `downstream_core` — Destination `chan` core ID (used when `sink_mode == SINK_CSP`).
   * `sink_mode` — `SINK_CSP` (forward over NoC) or `SINK_I2S` (write to `AUDIO_DATA` MMIO).
   * `num_fmt` — Active arithmetic path (`FMT_U16`, `FMT_F16`, `FMT_BF16`, `FMT_FP8`, `FMT_FP4`) when the module supports selectable precision/character.
   * `block_size` — Samples per block (default `32` or `64` words; power of 2 for cheap masking).
2. **Audio Block Frame (Core-to-Core over NoC):**
   * `header` — Packet tag (`TAG_AUDIO_BLOCK`), flags (e.g., mono vs interleaved stereo, silent/bypass hint), and block sequence ID.
   * `payload[block_size]` (or `2 * block_size` for stereo) — 16-bit sample words.
3. **Live Control Messages (via Trap 14 `MBOX_SEND`):**
   * Never blocks inside the audio stream. Encodes compact 16-bit command/value pairs or multi-word updates for:
     * `CMD_NOTE_ON` / `CMD_NOTE_OFF` / `CMD_PITCH_BEND`
     * `CMD_SET_PARAM` (param ID + 16-bit value — cutoff, resonance, drive, ADSR, feedback, mix, etc.)
     * `CMD_SET_FMT` (switch `u16`/`f16`/`bf16`/`fp8`/`fp4` live for instant A/B auditioning)
     * `CMD_SET_SINK` (change downstream core ID or flip between `SINK_CSP` and `SINK_I2S` during hot re-wiring)
     * `CMD_BYPASS` (pass input block straight through untouched)
     * `CMD_QUIT` (cleanly stop loop and call `sys_exit(0)` so Mr OS frees the core)

### 5.3 Clocking, Backpressure & Re-Patching

* **Natural Backpressure:** On the `SINK_I2S` core, blocking (or yielding) when `AUDIO_STAT` reports the TX FIFO above watermark paces the entire upstream CSP pipeline at the exact DAC sample rate—no separate global sample clock is needed on every core.
* **Headroom Telemetry:** Each worker tracks cycles per block (or FIFO watermark margin on the I2S core) and periodically reports utilization / underrun counts to `SYNTH.PRG` over `MBOX_SEND`.
* **Safe Hot-Rewiring:** To insert, remove, or reorder a stage without crashes:
  1. Host sends `CMD_PAUSE` (or switches the upstream stage to `CMD_BYPASS` / old sink).
  2. Host spawns the new `.PRG` and sends its startup config.
  3. Host sends `CMD_SET_SINK` to the upstream stage to point at the new core.
  4. Host sends `CMD_QUIT` to the replaced stage.
  5. If `spawn()` returns `0` (all cores busy or missing `.PRG`), the host keeps the existing graph running and logs the error.
* **Highest-Numbered Core Owns Audio Out (`Core N-1`):** Hardware attaches `AUDIO_OUT` (`0x0068`–`0x006B`) exclusively to **core `N-1`** (the highest core ID). `SYNTH.PRG` always pins whichever module is currently the terminal stage (`SINK_I2S`) onto core `N-1`, while cores `1 .. N-2` run upstream `SINK_CSP` stages and can be freely spawned, killed, or reordered.

### 5.4 Sample Rate & Block Size Profiles

| Profile | Sample Rate | Block Size | Block Period | Latency (256-frame FIFO) | Best Fit |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Default (Recommended)** | **`32 kHz`** | **`32` samples** | `1.0 ms` | `~4–8 ms` | Snappy live MIDI/slider control, plenty of cycle headroom for `f16`/`bf16` math, clean `AUDIO_DIV` |
| **Hi-Fi Preset** | `48 kHz` | `64` samples | `1.33 ms` | `~5.3 ms` | Leaner `u16` / `VectorEngine` pipelines needing full 20 kHz bandwidth |
| **Lo-Fi / Heavy-FX Preset** | `16 kHz` | `32` samples | `2.0 ms` | `~8–16 ms` | Maximum cycles/sample on slow cores or intentionally gritty retro patches |

At **`32 kHz`**, a single sample period is **`31.25 µs`**. On a **50 MHz** core that gives **`~1,560 cycles/sample` (`~50,000 cycles/block` of 32 samples)**—or half that (`~780 cycles/sample`, `~25,000 cycles/block`) at **25 MHz**. Because each stage runs on its own core in parallel, a `32`-sample block keeps NoC handoff overhead small while leaving comfortable room for control-rate `bf16`/`f16` updates once per millisecond.

---

## 6. Music Production Feature Set & Module Catalog

### 6.1 Spawnable DSP Module Catalog

| Category | Module (`.PRG`) | Recommended Format | Key Parameters |
| :--- | :--- | :--- | :--- |
| **Generators** | `osc.prg` (Poly/Mono Osc) | `u16` phase, `u16`/`f16` out | Waveform (sine/saw/tri/square/pulse), pitch, detune, pulse width, sub-osc |
| | `fm2.prg` / `fm4.prg` (FM/PM) | `u16` phase, `bf16` mod index | Ratio, mod index, feedback, env amount, algorithm |
| | `noise.prg` (Noise Gen) | `u16` LFSR | White / pink / metallic / clocked sample-and-hold |
| | `pluck.prg` (Karplus-Strong) | `u16` delay line, `f16` damping | Pitch, decay/damping, excitation brightness, pluck position |
| | `sampler.prg` (Loop/One-shot) | `u16` / `fp8` packed | Sample slot (SD/banked RAM), start/end loop, pitch shift, reverse |
| **Filters & Tone** | `filt_1p.prg` (One-Pole) | `u16` or `f16` | Mode (LP/HP), cutoff, keytrack, input drive |
| | `svf.prg` (State-Variable) | `f16` (A/B vs `u16`) | Mode (LP/BP/HP/Notch), cutoff, resonance, drive, env depth |
| | `ladder.prg` (Resonant LP) | `u16` / `f16` | Cutoff, self-osc resonance, saturation, bass boost |
| | `comb.prg` (Comb / Formant) | `u16` delay | Delay time, feedback, polarity, wet/dry |
| **Character & FX** | `shaper.prg` (Waveshaper) | `fp8` / `fp4` / `bf16` | Mode (MXFP4 crush, FP8 curve, soft clip, fold, quantize), drive, mix |
| | `bitcrush.prg` (Lo-Fi) | `bf16` / `fp8` / `fp4` | Bit depth / float format, sample-rate hold factor, wet/dry |
| | `ringmod.prg` (Ring/AM Mod) | `u16` / `bf16` | Carrier freq, mod depth, mix |
| | `delay.prg` (Echo / Delay) | `u16` SRAM (or banked RAM) | Delay time (ms or beat sync), feedback, damping LP, ping-pong, mix |
| | `chorus.prg` (Chorus/Flanger) | `u16` + `bf16` LFO | Rate, depth, feedback, stereo spread, mix |
| | `reverb.prg` (Compact Reverb) | `u16` delays + `bf16` tail | Room size, decay, damping, pre-delay, mix |
| **Mod & Utility** | `env.prg` (ADSR / VCA) | `bf16` control-rate | Attack, decay, sustain, release, curve, velocity sens |
| | `lfo.prg` (Modulator) | `bf16` | Shape (sine/tri/saw/square/S&H), rate/sync, depth, target param |
| | `mixer.prg` (Summing / Out) | `u16` / `VectorEngine` `f16` | 2–4 input gains, pan, mute/solo, master soft-clip, `SINK_I2S` |
| | `split.prg` (Parallel Send) | `u16` zero-math copy | Fans 1 input block to 2 downstream cores (e.g., dry + FX send) |

### 6.2 Production Workflow Features

* **Format-as-a-Sound-Design-Knob:** Any stage supporting multiple numeric formats exposes a live `u16 / f16 / bf16 / fp8 / fp4` selector so musicians can deliberately dial in clean linear headroom, forgiving `f16`, companded grainy `bf16` tails, or aggressive `fp8`/`fp4` harmonic grit.
* **Polyphony & Layering:** Multiple `osc.prg` / `fm2.prg` worker cores can feed a `mixer.prg` core in parallel (round-robin or voice-stealing managed by `SYNTH.PRG`).
* **Performance & Sequencing:**
  * Built-in 16-step pattern sequencer / mini-tracker (pitch, gate, velocity, per-step parameter lock).
  * BPM clock (e.g., 40–240 BPM) with swing/shuffle and tap tempo.
  * Live MIDI input (Note On/Off, Velocity, Pitch Bend, Mod Wheel, CC mappings) over `UART_RX` or host USB-MIDI bridge.
  * Per-stage **Mute / Bypass / Solo** toggles for live jamming.
* **Patch Persistence:** Save and load entire pipeline graphs + module parameters as compact files on the SD card (e.g., `/patches/acid_fp4.m4p`).
* **Signature Starter Patches:**
  * *BF16 Companded Pad* — `osc(u16)` → `svf(f16)` → `env(bf16)` → `reverb(u16+bf16)` → `I2S`
  * *MXFP4 Acid Bass* — `osc(u16)` → `ladder(u16)` → `shaper(fp4)` → `env(bf16)` → `I2S`
  * *Crystal FM Bell* — `fm2(u16+bf16)` → `chorus(u16)` → `delay(u16)` → `I2S`
  * *Bitcrush Drum Bus* — `noise(u16)` → `shaper(fp8)` → `env(bf16)` → `I2S`

---

## 7. User Interface Proposals

MR4 already has **ThinServer v1 (`lib/ui.a4`)** for rich host-rendered GUIs and **`lib/term.a4`** for serial consoles. `SYNTH.PRG` should support ThinServer as its primary interface, with a lightweight UART console fallback.

### 7.1 Primary UI: ThinServer v1 Patchbay (`lib/ui.a4`)

Uses only existing ThinServer v1 widgets (`TAB_SET`, `UI_LAYOUT_AUTO`/`COLS`/`ROWS`, `GROUP`, `LABEL`, `CHOICE`, `SLIDER`, `TOGGLE`, `BUTTON`, `GAUGE`, `INPUT`, `LOG`, `DIVIDER`)—no protocol changes required to get started. Remember to call `ui_ping()` while idle to keep the 60-second session lease alive, and batch layout builds with `ui_begin_display()` / `ui_commit_display()`.

#### Tab 1: **Patchbay (Pipeline Builder)**
Top-to-bottom ordered chain of core slots with inline controls:
* Header row: `[+ Add Stage]` `[Start Audio]` `[Stop]` `[Reload All]` buttons + I2S FIFO `GAUGE` (`OK` / `UNDERRUN`).
* One compact row per worker slot (`Core 1` .. `Core N`):
  * `LABEL`: Slot / Core ID (e.g., `C1`).
  * `CHOICE`: Module binary (`osc`, `fm2`, `noise`, `pluck`, `filt_1p`, `svf`, `ladder`, `shaper`, `delay`, `reverb`, `env`, `mixer`).
  * `CHOICE`: Numeric format (`u16`, `f16`, `bf16`, `fp8`, `fp4`).
  * `CHOICE`: Output routing (`→ Next`, `→ C2..CN`, `→ I2S`). Automatically enforces/highlights the terminal `SINK_I2S` stage.
  * `TOGGLE`: Bypass / Active.
  * `BUTTON`s: `Edit` (opens Tab 2 for that core), `↑` / `↓` (reorder), `Spawn` / `Kill`.
  * `GAUGE`: Worker block-load headroom / status.

#### Tab 2: **Module Inspector**
Context-sensitive parameter editor for the currently selected core:
* `LABEL` header: `Core 2: svf.prg [Format: f16] [Out: → C3]` + quick `CHOICE` to swap format live.
* Grouped `SLIDER`s (0–100 or scaled musical units) and `CHOICE`s for that module's parameters (e.g., Cutoff, Resonance, Drive, Mode LP/BP/HP, Env Amount).
* Live updates: dragging a `SLIDER` fires `UI_EVT_CHANGE` → `SYNTH.PRG` immediately pushes `CMD_SET_PARAM` to that worker core over Trap 14 (`MBOX_SEND`) with zero audio interruption.
* Quick audition row: `BUTTON`s `[C3] [D3] [E3] [F3] [G3] [A3] [B3] [C4]` and `[Panic / All Notes Off]`.

#### Tab 3: **Sequencer & Perform**
* Transport bar: `[Play]` `[Stop]` `[Loop]` `BUTTON`s, `BPM` `SLIDER` (40–240), `Swing` `SLIDER`, MIDI channel `CHOICE`.
* 16-step pattern grid: rows of `TOGGLE`s (gate on/off) + compact `CHOICE` / `INPUT` for step note & velocity (grouped into 4-beat bars with `DIVIDER`s).
* Output monitor: `GAUGE` bars for Master Peak, I2S FIFO fill, Active Voices, and a Reset Underruns `BUTTON`.

#### Tab 4: **Presets & Diagnostics**
* `CHOICE` list of `.m4p` patches on SD card + `[Load]` `[Save]` `BUTTON`s and filename `INPUT`.
* `LOG` widget displaying `spawn()` results, core assignments, hot-rewire events, MIDI events, and I2S underrun alerts.
* A/B quick-compare `BUTTON`s to flip the selected stage between `u16` / `f16` / `bf16` / `fp8` / `fp4` with a single click.

### 7.2 Fallback UI: UART Console / Tracker Mode (`lib/term.a4`)

When ThinServer is not connected (e.g., direct ULX3S serial bring-up), `SYNTH.PRG` drops cleanly into a compact text patchbay:

```text
MR4 SYNTH  |  48000 Hz I2S  |  120 BPM  |  FIFO: 142/256  |  UNDERRUNS: 0
--------------------------------------------------------------------------
[C1] osc.prg     fmt=u16   -> C2    [ACTIVE]  pitch=C3  wave=saw
[C2] svf.prg     fmt=f16   -> C3    [ACTIVE]  cut=42    res=68  mode=LP
[C3] shaper.prg  fmt=fp8   -> C4    [ACTIVE]  drv=55    mix=70
[C4] delay.prg   fmt=u16   -> I2S   [SINK  ]  time=375ms fb=45  mix=30
--------------------------------------------------------------------------
> set c2 cut 65 | fmt c3 fp4 | spawn c3 reverb | sink c4 i2s | play | save
```

Single-key live controls (up/down select slot, left/right tweak parameter, `f` cycle format, `b` bypass, `Space` play/stop, `a`–`k` mini keyboard) plus command-line patching (`spawn`, `kill`, `wire`, `sink`, `fmt`, `set`, `bpm`, `play`, `load`, `save`).

### 7.3 Optional Future ThinServer v2 Enhancements

If music production becomes a major MR4 showcase, a few optional ThinServer v2 widgets would elevate the UI beyond v1 controls:
* **Waveform / Oscilloscope Canvas** (driven by low-rate decimated tap blocks from the `SINK_I2S` core).
* **Node-and-Wire Patchbay View** (drag-to-connect cores visually instead of ordered rows).
* **XY Performance Pad** (map X/Y directly to two `CMD_SET_PARAM` targets, e.g., Cutoff × `fp4` Drive).

---

## 8. Compiler, Simulator & OS Support

1. **Simulator Audio Sink (`mr4sim.py`):**
   * Add an optional simulated `AUDIO_OUT` peripheral flag (e.g., `--audio-out out.wav --sample-rate 32000`) that captures words written to `AUDIO_DATA` (`0x0068`) directly into a standard `.wav` file.
   * This lets developers **actually hear** `u16` vs `f16` vs `bf16` vs `fp8` quantization before touching FPGA hardware.
2. **ACT4 Audio Conventions & Intrinsics:**
   * ACT4 only has unsigned `u16` integers; provide clear helper macros/inlines for:
     * Offset-binary (`0x8000` midpoint) conversions to/from `f16`, `bf16`, `fp8`.
     * Soft-clipping and saturating `u16` mixing.
     * Optional `VectorEngine` block-mix / FIR intrinsics when `CPU_CAPS.b12` is present.
3. **Mr OS / Multi-Core Loader Support:**
   * Common worker runtime header (`mr4src/act4/lib/synth_worker.a4`) implementing the startup handshake, block-frame send/recv, `SINK_CSP` vs `SINK_I2S` output dispatch, and Trap 14 parameter handling.
   * Ensure Mr OS `spawn()` cleanly reports free core pool count and supports core-affinity hints when only specific core(s) are wired to the physical I2S peripheral.

---

## 9. Software Ecosystem to Build

1. **Core DSP Library (`mr4src/act4/lib/synth_dsp.a4`) & Worker ABI (`synth_worker.a4`):**
   * `u16` phase-accumulator oscillators (sine LUT, saw, square, triangle, noise LFSR).
   * `bf16` / `f16` control-rate ADSR envelope generator and LFOs.
   * `fp8` / `fp4` creative waveshaper / bitcrusher distortion blocks.
   * One-pole / state-variable filter (`u16` and `f16` variants for A/B listening).
   * Simple Karplus-Strong plucked-string and 2–4 operator FM voices.
   * Block mixer with optional saturation/soft-clipping.
2. **Host Controller App (`mr4src/act4/apps/synth.a4` → `SYNTH.PRG`):**
   * Manages the worker core pool, patch graph, hot re-wiring, sequencer, MIDI bridge, SD preset save/load, ThinServer v1 UI, and UART console fallback.
3. **Host MIDI / Audio Helper Scripts:**
   * Python bridge script forwarding live USB-MIDI or keyboard input into MR4's UART/NoC control channel.
   * Automated offline comparison script generating `.wav` renders, SNR/THD measurements, and spectrograms across `u16`, `f16`, `bf16`, `fp8`, and `fp4` paths so design choices are backed by both ears and numbers.

---

## 10. Suggested Phased Roadmap

### Phase S1: Offline Sound Lab (Simulator Only)
* Add `--audio-out <file.wav>` capture to `mr4sim.py` listening on `AUDIO_DATA` (`0x0068`).
* Build a single-core ACT4 demo rendering a test melody through `u16` phase accumulation + `bf16` ADSR/mod-index vs `f16` vs `fp8` waveshaping.
* Measure cycle counts per 64-sample block and listen to the quantization character.

### Phase S2: Hardware I2S Peripheral (ROHD + FPGA)
* Implement the optional `AudioOut` FIFO peripheral in Dart/ROHD with **I2S Master TX** (`BCLK`, `LRCLK`, `SDATA`, optional `MCLK`) and `CPU_CAPS2.b3` (`CAP2_AUDIO_I2S`). (Optionally keep PWM/Sigma-Delta as a secondary backend.)
* Add a ROHD testbench verifying FIFO flow control, watermark/underrun flags, clock divider accuracy, and exact I2S bit timing.
* Target both **ULX3S-85F** and **Colorlight 5A-75B** with I2S DAC PMOD support (plus optional PWM/Sigma-Delta output flag), attaching `AUDIO_OUT` strictly to **core `N-1`**. Verify LUT/FF/BRAM overhead stays small.

### Phase S3: Dynamic Spawnable Pipeline (`SINK_CSP` / `SINK_I2S`)
* Define `mr4src/act4/lib/synth_worker.a4` with the startup handshake, block-frame format, Trap 14 control commands, and `SINK_CSP` vs `SINK_I2S` output switch.
* Port initial modules (`osc.prg`, `svf.prg`, `shaper.prg`, `env.prg`, `delay.prg`, `mixer.prg`).
* Run a 4–8 core pipeline under Mr OS: `SYNTH.PRG` spawns workers dynamically, wires them over Lean Ring/Mesh NoC, and configures the terminal core to output directly over I2S.
* Test live hot-rewiring, format switching (`u16`/`f16`/`bf16`/`fp8`/`fp4`), and `VectorEngine` block mixing.

### Phase S4: ThinServer UI & Playable Instrument
* Build the 4-tab **ThinServer v1** UI in `SYNTH.PRG` (Patchbay, Module Inspector, Sequencer/Perform, Presets/Diagnostics) plus the `lib/term.a4` UART console fallback.
* Add MIDI/UART control input (31.25 kbps or host serial bridge) and `.m4p` SD preset save/load.
* Ship a starter library of signature MR4 patches highlighting what `bf16`, `f16`, `fp8`, and `fp4` uniquely sound like.

---

## 11. Implementation & Bring-Up Guide (As Built)

Phases **S1–S4**, the **P1 FPU/BF16 DSP enhancements**, **`.m4p` save/load**, **MIDI-over-UART**, **target-aware FIFO sizing**, and **CL5 `J8` / ULX3S `J2` pinouts** are implemented (commits `2be955a`, `f58594e`).

### 11.1 Hardware Summary & Target-Aware FIFO
* **Peripheral:** [`hdl/mr4/lib/audio_out.dart`](../hdl/mr4/lib/audio_out.dart) at **`0x0068`–`0x006B`**, advertised in **`CPU_CAPS2.b3` (`0x0008`, `CAP2_AUDIO_I2S`)**.
* **Single-Core Ownership:** Attached **exclusively to core `N-1`** (`cores.last`) in both `cl5_top.dart` and `ulx3s_top.dart`.
* **Automatic FIFO Selection** (via `CpuConfig.memoryTarget`, overridable with `audioUseBram` / `audioFifoDepth`):
  * **FPGA (`MemoryTarget.fpgaEcp5`):** `useBram = true`, **`512`-word `TdpBram`** (1× `DP16KD`, ~`0` FFs, `16 ms` mono / `8 ms` stereo @ `32 kHz`).
  * **ASIC (`MemoryTarget.asicSram`, etc.):** `useBram = false`, **`64`-word compact FF ring buffer** (no SRAM macro, zero FPGA primitives, `2 ms` mono / `1 ms` stereo @ `32 kHz`).
* **P1 FPU/BF16 DSP Ops** (bit-exact in `tools/mr4sim.py`):
  * `Q1.15 ↔ f16` / `bf16`: set bit `14` (`0x4000`) in `FPU_CMD_STAT` / `BF16_CMD_STAT` on `ITOF` (`0x5`) or `FTOI` (`0x7`).
  * `FMAC` (`0xE` on `Fpu16`): `RES = RES + A * B`.
  * `FSAT` (`0xF` on `Fpu16`): symmetric 1-cycle clamp `A` to `[-|B|, +|B|]` (or `[-1.0, +1.0]` when `B == 0`).
* **Constants:** Exported in [`lib/synth_worker.a4`](../lib/synth_worker.a4) (`SYNTH_FP_FMAC`, `SYNTH_FP_FSAT`, `SYNTH_FP_Q15_BIT`).

### 11.2 FPGA Pin Mappings (Core `N-1`)

#### Colorlight 5A-75B rev 8.0 — Header **`J8`** ([`cl5_v8_audio.lpf`](../hdl/mr4/boards/cl5/cl5_v8_audio.lpf))
| Signal | J8 Pin (HUB75) | FPGA Pin | Notes |
| :--- | :--- | :--- | :--- |
| `i2s_bclk` | Pin 1 (`R0`) | `D16` | `LVCMOS33 DRIVE=8 SLEWRATE=FAST` |
| `i2s_lrclk` | Pin 2 (`G0`) | `E15` | `LVCMOS33 DRIVE=8 SLEWRATE=FAST` |
| `i2s_sdata` | Pin 3 (`B0`) | `C16` | `LVCMOS33 DRIVE=8 SLEWRATE=FAST` |
| `GND` | Pin 4 (`GND`) | `GND` | Reference ground |
| `audio_pwm_l` | Pin 5 (`R1`) | `B16` | Optional (`enableAudioPwm = true`) |
| `audio_pwm_r` | Pin 6 (`G1`) | `C15` | Optional (`enableAudioPwm = true`) |

> **5V Buffer Warning:** On stock Colorlight 5A-75B V8.0 boards, HUB75 headers pass through 5V-powered `74HC245T` level shifters (output-only at 5V). Confirm your I2S DAC accepts 5V logic, or add resistor dividers for 3.3V-only DAC boards.

#### ULX3S-85F (v2.0+) — Header **`J2`** Top 5 Pins ([`ulx3s_v20_audio.lpf`](../hdl/mr4/boards/ulx3s/ulx3s_v20_audio.lpf))
| Signal | J2 Header Pin | FPGA Pin | Notes |
| :--- | :--- | :--- | :--- |
| `i2s_bclk` | `gp[27]` | `D13` | Direct 3.3V `LVCMOS33 DRIVE=8 SLEWRATE=FAST` |
| `i2s_lrclk` | `gp[26]` | `B13` | Direct 3.3V `LVCMOS33 DRIVE=8 SLEWRATE=FAST` |
| `i2s_sdata` | `gp[25]` | `D14` | Direct 3.3V `LVCMOS33 DRIVE=8 SLEWRATE=FAST` |
| `audio_pwm_l` | `gp[24]` | `C16` | Optional (`enableAudioPwm = true`) |
| `audio_pwm_r` | `gp[23]` | `B17` | Optional (`enableAudioPwm = true`) |

### 11.3 Build & Simulator Commands

```bash
# 1. Offline single-core WAV demo (Phase S1)
./mbuild -v -o build/synth/synth_lab.bin mr4src/act4/apps/synth_lab.a4
python3 tools/mr4sim.py --enable-fpu --enable-bf16 --enable-fp8 \
    --audio-out build/synth/synth_lab.wav --sample-rate 32000 \
    --max-steps 10000000 build/synth/synth_lab.bin

# 2. Spawnable DSP worker modules (place in /bin/ on SD image)
mkdir -p build/synth/workers
for m in synth_osc synth_svf synth_shaper synth_env synth_delay synth_mixer synth_pipe; do
    ./mbuild --org 0x0400 --nopreamble --format sparsebin \
        -o build/synth/workers/${m}.prg mr4src/act4/apps/${m}.a4
done

# 3. Host UI & pipeline controller (place in /bin/synth.prg on SD image)
./mbuild -v --org 0x0400 --nopreamble --format sparsebin \
    -o build/synth/synth.prg mr4src/act4/apps/synth.a4
```

### 11.4 Launching & Using `SYNTH.PRG`
Copy `synth.prg` and the worker `.prg` files (`synth_osc.prg`, `synth_svf.prg`, `synth_shaper.prg`, `synth_env.prg`, `synth_delay.prg`, `synth_mixer.prg`) into `/bin/` on your Mr OS SD card, then run `synth` from the shell:

* **With ThinServer connected (Primary 4-tab GUI):**
  1. **Patchbay:** Choose module (`osc|svf|shaper|env|delay|mixer`), live numeric format (`u16|bf16|f16|fp8`), and bypass per slot. Click **`Start Audio`** to `spawn()` workers and automatically route the final active stage to **`SINK_I2S` (`0x0068`)**. Click **`Rewire`** after changing modules; **`Stop`** tears workers down cleanly.
  2. **Inspector:** Edit Wave, Cutoff, Drive, Wet/Dry Mix, live format/bypass, **`Panic / Note Off`**, and audition with **`C4`–`C5`** buttons.
  3. **Sequencer:** **`Play`** / **`Stop`**, **`BPM`** (`60–200`), 8-step gate toggles, and step progress gauge.
  4. **Presets:** Load 4 starter patches (*BF16 Companded Pad*, *FP8 Acid Bass*, *F16 Filtered Saw*, *U16 Clean Tri*), **`Save /synth.m4p`** / **`Load /synth.m4p`** (32-word binary, magic `0x344D`), toggle **`MIDI RX on UART`** (Note On/Off, CC 74 Cutoff, CC 71 Drive, running status), and view the status **`LOG`**.
* **Without ThinServer (UART Console Fallback):**
  * **`1`–`4`** select slot, **`f`** cycle format (`u16`/`bf16`/`f16`/`fp8`), **`b`** toggle bypass, **`r`** start/respawn chain, **`p`** play/stop sequencer, **`a s d g h j k l`** play `C4`–`C5`, **`w`** save `/synth.m4p`, **`o`** load `/synth.m4p`, **`m`** enable MIDI RX on UART, **`q`** quit cleanly.

### 11.5 Enabling Audio in FPGA Builds
1. Pass `enableAudioOut: true` (and optionally `enableAudioPwm: true`) in the `CpuConfig` passed to `Cl5Top` or `Ulx3sTop` (e.g., inside `hdl/mr4/bin/generate_cl5.dart` or `generate_ulx3s.dart`). With `memoryTarget: MemoryTarget.fpgaEcp5` (the default), `AudioOut` automatically uses the **512-word `TdpBram` FIFO** on **core `N-1`**.
2. Append the board audio constraint file alongside the base `.lpf` when running `nextpnr-ecp5`:
   * **Colorlight 5A-75B:** `--lpf hdl/mr4/boards/cl5/cl5_v8.lpf --lpf hdl/mr4/boards/cl5/cl5_v8_audio.lpf`
   * **ULX3S-85F:** `--lpf hdl/mr4/boards/ulx3s/ulx3s_v20.lpf --lpf hdl/mr4/boards/ulx3s/ulx3s_v20_audio.lpf`
3. Run verification tests:
   ```bash
   cd hdl/mr4 && dart test test/audio_out_test.dart test/fpu16_dsp_test.dart test/cl5_top_test.dart test/ulx3s_noc_mmio_test.dart
   ```
