# Active Work

**Active Roadmap:** None (`Documentation/Archived/road_to_synth.md` complete & archived)
**User Guide:** `Documentation/mr4_synth_guide.md`
**Current Phase:** MR4 Synth Complete (Phases S1–S4 + Polish + CL5 J8 & ULX3S J2 Pinouts)

## Active Step
- **All MR4 Synth Roadmap Items Complete:**
  - **CL5 v8.0 (`J8`):** `hdl/mr4/boards/cl5/cl5_v8_audio.lpf` + `hdl/mr4/lib/cl5_top.dart` (core `N-1`, `cl5_top_test.dart` `4/4`).
  - **ULX3S v2.0/85F (`J2` top 5):** `hdl/mr4/boards/ulx3s/ulx3s_v20_audio.lpf` + `hdl/mr4/lib/ulx3s_top.dart` (core `N-1`, `gp[27..23]` = `D13, B13, D14, C16, B17`).

## Completed Synth Phases & Polish
- **S1:** `tools/mr4sim.py` WAV sink + `synth_lab.a4` (`17,408` frames verified, cycles measured).
- **S2 (Core RTL):** `hdl/mr4/lib/audio_out.dart` (Philips I2S + optional PWM, `CPU_CAPS2.b3`, core `N-1`), `audio_out_test.dart` `3/3` passing.
- **S3:** `lib/synth_worker.a4` + 6 worker `.PRG`s (`2.1K–2.7K`) + `synth_pipe.prg` (`2.3K`), live 3-core `LeanNocFabric` sim verified (`512/512` frames, `mbox` pitch switch).
- **S4:** `synth.prg` (`16K`) ThinServer v1 4-tab GUI + UART console fallback.
- **Polish Complete:**
  - **P1 FPU/BF16 DSP Ops:** `Q1.15` exponent-offset mode (`0x4000`) on `Fpu16` & `Bf16`, `FMAC` (`0xE`), and `FSAT` (`0xF`) on `Fpu16`, mirrored bit-exact in `tools/mr4sim.py` (`fpu16_dsp_test.dart` + `fpu16_accelerator_test.dart` + `fp8_bf16_accelerator_test.dart` + `audio_out_test.dart`: `13/13` passing).
  - **SD `.m4p` Save/Load:** `patch_save` / `patch_load` (`/synth.m4p`, magic `0x344D`) wired to Tab 4 buttons and console keys (`w`/`o`).
  - **MIDI-over-UART:** `midi_feed_byte()` parser (Note On/Off, CC 74/71, running status) wired to Tab 4 toggle and console key (`m`).

## Deferred to End
- **Board Bring-Up:** Wire `AudioOut` onto core `N-1` in `ulx3s_top.dart` / `cl5_top.dart` with chosen I2S DAC PMOD (or PWM RC) pins.
- **Phase S3:** Dynamic spawnable pipeline (`mr4src/act4/lib/synth_worker.a4`, `SINK_CSP`/`SINK_I2S`, core modules `osc.prg`, `svf.prg`, `shaper.prg`, `env.prg`, `delay.prg`, `mixer.prg`).
- **Phase S4:** ThinServer v1 4-tab UI (`SYNTH.PRG`), `lib/term.a4` UART fallback, MIDI/UART control input, and `.m4p` preset save/load.

## Open Follow-Ups (Unscheduled)
- **Multi-FPGA bring-up:** Pending physical multi-board hardware (ULX3S-85F / Colorlight 5A-75B / Tang Nano 20K). See `Documentation/PocketSupercompute_Multi_FPGA_Cluster_Guide.md` and `Documentation/PocketSupercompute_TangNano20K_Testbed_Spec.md`.
- **`mr4cluster_sim`:** Debug worker 2 stall in `node256_boot.hex` after `k=1` reply (`0xC60E` verified).
- **Carrier PCB / MPW:** Pending future `IHP SG13G2` MPW shuttle submission & KiCad layout once package footprint is assigned (`Documentation/PocketSupercompute_Carrier_PCB_Spec.md`).
- **Cluster supporting gaps (not yet built):** `128 KB`/core Node backing DRAM (`VC_MEM` quadrant controllers + hybrid L1 cache), `17×16 → 16×16` spare column / health bitmap / CRC-8/16 link retry, `FBGA-256` pinout / SerDes or UCIe wrapper.