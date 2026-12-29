# MR4 Synth User & Hardware Guide

MR4 Synth is a modular, multi-core hardware synthesizer for **MicroRISC4** and **Mr OS**. It pairs CSP-style core-to-core audio streaming over the Lean Ring / 2D Mesh NoC with selectable low-precision floating-point DSP stages (`u16`, `bf16`, `f16`, `fp8`, `fp4`) and a Philips 16-bit stereo **I2S Master TX** output (with an optional 1-bit Sigma-Delta / PWM fallback).

> *Historical design proposal & roadmap:* [`Archived/road_to_synth.md`](Archived/road_to_synth.md)

---

## 1. System Architecture

```text
                [ThinServer v1 GUI / UART Console / MIDI]
                                   |
                                   v
                +-------------------------------------+
                | Core 0: SYNTH.PRG (Host Controller) |
                | - UI, sequencer, presets, .m4p I/O  |
                | - Spawns worker .PRGs via spawn()   |
                | - Sends live Trap 14 MBOX commands  |
                +-------------------------------------+
                    |             |             |
              spawn + cfg       MBOX          MBOX
                    v             v             v
[Core 1: synth_osc.prg] -> [Core 2: synth_svf.prg] -> [Core N-1: synth_shaper.prg]
   sink = SINK_CSP            sink = SINK_CSP             sink = SINK_I2S
                                                                |
                                                                v
                                                    [AudioOut TX FIFO @ 0x0068]
                                                                |
                                                                v
                                                     I2S DAC / Optional PWM
```

* **Default audio profile:** **`32 kHz`** sample rate, **`32`-sample blocks** (`1.0 ms` per block).
* **Single-core audio ownership:** Only the **highest-numbered core (`N-1`)** attaches the `AudioOut` peripheral (`0x0068`–`0x006B`) and exposes `CAP2_AUDIO_I2S` (`CPU_CAPS2.b3`). All upstream cores keep zero audio bus fanout.
* **Dynamic tail routing:** Intermediate workers forward audio blocks over NoC CSP channels (`SINK_CSP`); the final active stage sets `sink_mode = SINK_I2S` and writes directly to `AUDIO_DATA` (`0x0068`).

### Numeric Format Guide (Sound Design Character)

| Format | Coprocessor MMIO | Character / Best Role |
| :--- | :--- | :--- |
| **`u16`** | Native ALU | Clean linear phase accumulators, delay lines, integer filters, summing |
| **`bf16`** | `0x0058`–`0x005C` (`CPU_CAPS.b15`) | Wide-headroom envelopes & gain staging; grainy companded lo-fi tails |
| **`f16`** | `0x0030`–`0x0034` (`CPU_CAPS.b4`) | Forgiving audio-path filters (`svf.prg`) and compact FP signal chains |
| **`fp8`** | `0x0050`–`0x0054` (`CPU_CAPS.b14`) | Gritty `E4M3FN` waveshaping, saturation, and harmonic distortion (`shaper.prg`) |

---

## 2. Hardware Reference

### 2.1 `AudioOut` MMIO Registers (`0x0068`–`0x006B`, Core `N-1` Only)

Capability bit: **`CPU_CAPS2.b3` (`0x0008`, `CAP2_AUDIO_I2S`)**.

| Address | Name | Access | Description |
| :--- | :--- | :--- | :--- |
| `0x0068` | `AUDIO_DATA` | W | Push mono or interleaved L/R 16-bit PCM sample to TX FIFO |
| `0x0069` | `AUDIO_CTRL` | R/W | `b0`=EN, `b1`=STEREO, `b2`=OFFSET_BIN (XOR `0x8000`), `b3`=WM_IRQ, `b4`=RESET |
| `0x006A` | `AUDIO_STAT` | R/W1C | `[8:0]`=fill, `b12`=EMPTY, `b13`=FULL, `b14`=WM (25%), `b15`=UNDERRUN (write `1` to clear) |
| `0x006B` | `AUDIO_DIV` | R/W | Half-BCLK clock divider (`0` selects default `24` ≈ `31.25 kHz` @ `48 MHz`) |

### 2.2 Target-Aware FIFO Backend
`AudioOut` automatically selects its TX FIFO storage from `CpuConfig.memoryTarget` (or explicit `audioUseBram` / `audioFifoDepth` overrides):

| Target (`CpuConfig.memoryTarget`) | Mode | Storage | Depth | Cushion @ `32 kHz` |
| :--- | :--- | :--- | :--- | :--- |
| **`MemoryTarget.fpgaEcp5`** | BRAM (`useBram: true`) | 1× `TdpBram` (`DP16KD`, ~`0` FFs) | `512` words | `16 ms` mono / `8 ms` stereo |
| **ASIC / Other targets** | FF (`useBram: false`) | Compact FF ring buffer (no SRAM macro) | `64` words | `2 ms` mono / `1 ms` stereo |

### 2.3 P1 Floating-Point DSP Enhancements
Implemented in [`hdl/mr4/lib/fpu16_accelerator.dart`](../hdl/mr4/lib/fpu16_accelerator.dart), [`hdl/mr4/lib/bf16_accelerator.dart`](../hdl/mr4/lib/bf16_accelerator.dart) (sim hook), and mirrored bit-exact in `tools/mr4sim.py`:

* **`Q1.15 ↔ f16` / `bf16` mode (`0x4000` / `wdata[14]`):**
  * `ITOF` (`0x5 | 0x4000`): converts signed `int16` as `A / 32768.0` (exponent offset `-15`).
  * `FTOI` (`0x7 | 0x4000`): converts float as `A * 32768.0`, saturating to `[-32768, 32767]`.
* **`FMAC` (`0xE` on `Fpu16`):** Multi-cycle `RES = RES + A * B`.
* **`FSAT` (`0xF` on `Fpu16`):** 1-cycle symmetric clamp of `A` to `[-|B|, +|B|]` (or `[-1.0, +1.0]` when `B == 0`).

ACT4 constants are exported in [`lib/synth_worker.a4`](../lib/synth_worker.a4): `SYNTH_FP_Q15_BIT`, `SYNTH_FP_FMAC`, `SYNTH_FP_FSAT`.

---

## 3. FPGA Pin Mappings & Wiring

### 3.1 Colorlight 5A-75B rev 8.0 — Header **`J8`**
Constraint file: [`hdl/mr4/boards/cl5/cl5_v8_audio.lpf`](../hdl/mr4/boards/cl5/cl5_v8_audio.lpf)

| Signal | J8 Pin (HUB75) | FPGA Pin | Notes |
| :--- | :--- | :--- | :--- |
| `i2s_bclk` | Pin 1 (`R0`) | `D16` | `LVCMOS33 DRIVE=8 SLEWRATE=FAST` |
| `i2s_lrclk` | Pin 2 (`G0`) | `E15` | `LVCMOS33 DRIVE=8 SLEWRATE=FAST` |
| `i2s_sdata` | Pin 3 (`B0`) | `C16` | `LVCMOS33 DRIVE=8 SLEWRATE=FAST` |
| `GND` | Pin 4 (`GND`) | `GND` | Ground reference |
| `audio_pwm_l` | Pin 5 (`R1`) | `B16` | Optional (`enableAudioPwm = true`) |
| `audio_pwm_r` | Pin 6 (`G1`) | `C15` | Optional (`enableAudioPwm = true`) |

> **Hardware Warning:** On stock Colorlight 5A-75B V8.0 boards, HUB75 headers pass through 5V-powered `74HC245T` level shifters (output-only at 5V). Verify your I2S DAC module tolerates 5V logic, or add resistor dividers for 3.3V-only DACs.

### 3.2 ULX3S-85F (v2.0+) — Header **`J2`** Top 5 Pins
Constraint file: [`hdl/mr4/boards/ulx3s/ulx3s_v20_audio.lpf`](../hdl/mr4/boards/ulx3s/ulx3s_v20_audio.lpf)

| Signal | J2 Header Pin | FPGA Pin | Notes |
| :--- | :--- | :--- | :--- |
| `i2s_bclk` | `gp[27]` | `D13` | Direct 3.3V `LVCMOS33 DRIVE=8 SLEWRATE=FAST` |
| `i2s_lrclk` | `gp[26]` | `B13` | Direct 3.3V `LVCMOS33 DRIVE=8 SLEWRATE=FAST` |
| `i2s_sdata` | `gp[25]` | `D14` | Direct 3.3V `LVCMOS33 DRIVE=8 SLEWRATE=FAST` |
| `audio_pwm_l` | `gp[24]` | `C16` | Optional (`enableAudioPwm = true`) |
| `audio_pwm_r` | `gp[23]` | `B17` | Optional (`enableAudioPwm = true`) |

---

## 4. Building Software & Running in the Simulator

Always build from the repository root using `./mbuild`.

### 4.1 Build Commands
```bash
# Single-core offline WAV lab demo
./mbuild -v -o build/synth/synth_lab.bin mr4src/act4/apps/synth_lab.a4

# Spawnable DSP worker modules (copy to /bin/ on your Mr OS SD image)
mkdir -p build/synth/workers
for m in synth_osc synth_svf synth_shaper synth_env synth_delay synth_mixer synth_pipe; do
    ./mbuild --org 0x0400 --nopreamble --format sparsebin \
        -o build/synth/workers/${m}.prg mr4src/act4/apps/${m}.a4
done

# Main host UI & pipeline orchestrator (copy to /bin/synth.prg)
./mbuild -v --org 0x0400 --nopreamble --format sparsebin \
    -o build/synth/synth.prg mr4src/act4/apps/synth.a4
```

### 4.2 Offline WAV Render (Simulator)
```bash
python3 tools/mr4sim.py --enable-fpu --enable-bf16 --enable-fp8 \
    --audio-out build/synth/synth_lab.wav --sample-rate 32000 \
    --max-steps 10000000 build/synth/synth_lab.bin
```
This renders a 4-note melody (C4, E4, G4, C5) across `u16`, `bf16`, `f16`, and `fp8` paths into `build/synth/synth_lab.wav` (`17,408` mono frames, `0.544 s @ 32 kHz`).

---

## 5. Launching & Using `SYNTH.PRG`

### 5.1 SD Card Installation
Copy these binaries into `/bin/` on your Mr OS SD card image:
* `build/synth/synth.prg` → `/bin/synth.prg`
* `build/synth/workers/synth_osc.prg` → `/bin/synth_osc.prg`
* `build/synth/workers/synth_svf.prg` → `/bin/synth_svf.prg`
* `build/synth/workers/synth_shaper.prg` → `/bin/synth_shaper.prg`
* `build/synth/workers/synth_env.prg` → `/bin/synth_env.prg`
* `build/synth/workers/synth_delay.prg` → `/bin/synth_delay.prg`
* `build/synth/workers/synth_mixer.prg` → `/bin/synth_mixer.prg`

At the Mr OS prompt, run:
```text
synth
```

### 5.2 ThinServer v1 GUI (Primary, 4 Tabs)
If ThinServer is connected, `SYNTH.PRG` automatically launches a 4-tab GUI (and sends periodic `ui_ping()` keepalives):

1. **Patchbay**
   * Four ordered pipeline slots with module selector (`osc|svf|shaper|env|delay|mixer`), live numeric format selector (`u16|bf16|f16|fp8`), `Bypass` toggle, and `Edit` button.
   * **`Start Audio`** spawns active worker `.PRG`s, links intermediate stages with `SINK_CSP`, and assigns **`SINK_I2S`** to the last active stage.
   * **`Rewire`** restarts the chain after module changes; **`Stop`** sends `CMD_QUIT` to all workers cleanly.
2. **Inspector**
   * Adjusts the selected slot's live format & bypass, plus **Wave** (`0`=tri, `1`=saw, `2`=sq), **Filter Cutoff**, **Shaper Drive**, and **FX Wet/Dry Mix** sliders.
   * Includes **`Panic / Note Off`** and an 8-button **`C4`–`C5`** audition keyboard.
3. **Sequencer**
   * **`Play`** / **`Stop`**, **`BPM`** slider (`60–200`), 8-step gate toggle grid, and live step progress gauge.
4. **Presets**
   * 4 starter patches: **BF16 Companded Pad**, **FP8 Acid Bass**, **F16 Filtered Saw**, **U16 Clean Tri**.
   * **`Save /synth.m4p`** / **`Load /synth.m4p`** (compact 32-word binary format, magic `0x344D`, version `1`).
   * **`MIDI RX on UART`** toggle (enables Note On `0x90`, Note Off `0x80`/vel 0, CC `0xB0` with **CC 74 → Cutoff** & **CC 71 → Drive**, and running status).
   * Status **`LOG`** readout.

### 5.3 UART Console Fallback (No ThinServer)
If ThinServer is not connected, `SYNTH.PRG` prints a compact slot table and accepts single-key controls:

| Key(s) | Action |
| :--- | :--- |
| `1` – `4` | Select pipeline slot |
| `f` | Cycle numeric format (`u16` → `bf16` → `f16` → `fp8`) on selected slot |
| `b` | Toggle bypass on selected slot |
| `r` | Start / respawn & rewire pipeline |
| `p` | Play / stop 8-step sequencer |
| `a s d g h j k l` | Play notes `C4`–`C5` |
| `w` / `o` | Save / load `/synth.m4p` |
| `m` | Switch UART input into raw MIDI RX mode (`Ctrl-C` exits) |
| `q` | Quit and shut down all worker cores cleanly |

---

## 6. Included DSP Worker Modules

All workers share [`lib/synth_worker.a4`](../lib/synth_worker.a4) and support both `SINK_CSP` and `SINK_I2S`:

| Binary | Source | Formats | Function |
| :--- | :--- | :--- | :--- |
| `synth_osc.prg` (`2.2K`) | [`synth_osc.a4`](../mr4src/act4/apps/synth_osc.a4) | `u16` | Phase-accumulator oscillator (tri / saw / square) |
| `synth_svf.prg` (`2.4K`) | [`synth_svf.a4`](../mr4src/act4/apps/synth_svf.a4) | `f16`, `u16` | One-pole low-pass filter |
| `synth_shaper.prg` (`2.5K`) | [`synth_shaper.a4`](../mr4src/act4/apps/synth_shaper.a4) | `fp8`, `bf16`, `u16` | `E4M3FN` waveshaper / compander / bitcrusher |
| `synth_env.prg` (`2.7K`) | [`synth_env.a4`](../mr4src/act4/apps/synth_env.a4) | `bf16`, `u16` | Control-rate attack-decay envelope / VCA |
| `synth_delay.prg` (`2.1K`) | [`synth_delay.a4`](../mr4src/act4/apps/synth_delay.a4) | `u16` | 512-word feedback delay / echo |
| `synth_mixer.prg` (`2.1K`) | [`synth_mixer.a4`](../mr4src/act4/apps/synth_mixer.a4) | `u16` | 2-input summing mixer with headroom halving |
| `synth_pipe.prg` (`2.3K`) | [`synth_pipe.a4`](../mr4src/act4/apps/synth_pipe.a4) | — | Minimal headless `OSC → SVF → SHAPER → I2S` launcher |

### Writing a Custom Worker Module
1. `import "synth_worker.a4";` and declare a global `SynthWorkerCfg cfg;` and `u16 buf[SYNTH_MAX_BLOCK];`.
2. Call `synth_worker_init(&cfg);` at the start of `main()` (receives the 6-word startup handshake `[host, src, dst, sink_mode, num_fmt, block_size]`).
3. Loop while `cfg.quit == 0`:
   * Poll `synth_worker_poll_ctrl(&cfg);` (non-blocking `CHAN_MBOX` / Trap 14 handler).
   * Call `synth_recv_block(buf, SYNTH_MAX_BLOCK);` (skip for generators).
   * Process `buf` when `cfg.bypass == 0`.
   * Call `synth_emit_block(&cfg, buf, n);` (handles `SINK_CSP` vs `SINK_I2S` + FIFO backpressure automatically).
4. Finish with `sys_exit(0);` and compile with `--org 0x0400 --nopreamble --format sparsebin`.

---

## 7. Building for FPGA & Running Hardware Tests

### 7.1 Enabling `AudioOut` in `Cl5Top` / `Ulx3sTop`
Pass `enableAudioOut: true` (and optionally `enableAudioPwm: true`) inside the `CpuConfig` passed to `Cl5Top` or `Ulx3sTop` (e.g., in `hdl/mr4/bin/generate_cl5.dart` or `hdl/mr4/bin/generate_ulx3s.dart`). With the default `memoryTarget: MemoryTarget.fpgaEcp5`, `AudioOut` automatically uses a **512-word `TdpBram` FIFO** attached solely to **core `N-1`**.

When running `nextpnr-ecp5`, pass the matching audio `.lpf` alongside the base board `.lpf`:
* **Colorlight 5A-75B:** `--lpf hdl/mr4/boards/cl5/cl5_v8.lpf --lpf hdl/mr4/boards/cl5/cl5_v8_audio.lpf`
* **ULX3S-85F:** `--lpf hdl/mr4/boards/ulx3s/ulx3s_v20.lpf --lpf hdl/mr4/boards/ulx3s/ulx3s_v20_audio.lpf`

### 7.2 Verification Tests
```bash
cd hdl/mr4
dart test test/audio_out_test.dart test/fpu16_dsp_test.dart test/cl5_top_test.dart test/ulx3s_noc_mmio_test.dart
```
All `15` tests cover Philips I2S L/R framing, BRAM (`512w`) and FF (`64w`) FIFO modes, PWM output toggling, underrun W1C, `Q1.15`/`FMAC`/`FSAT`, and both FPGA board wrappers.
