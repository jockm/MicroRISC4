// ==============================================================================
// FILE: hdl/mr4/test/audio_out_test.dart
// Phase S2: ROHD testbench for AudioOut (I2S Master TX + optional PWM/SD)
// ==============================================================================

import 'dart:async';
import '../lib/audio_out.dart';
import '../lib/constants.dart';
import '../lib/cpu_config.dart';
import '../lib/memory_factory.dart';
import 'package:rohd/rohd.dart';
import 'package:test/test.dart';

void main() {
  tearDown(() async {
    await Simulator.reset();
  });

  Future<void> mmioWrite(
    Logic clk,
    Logic addr,
    Logic wdata,
    Logic we,
    Logic en,
    int a,
    int val,
  ) async {
    addr.put(a);
    wdata.put(val & 0xFFFF);
    we.put(1);
    en.put(1);
    await clk.nextPosedge;
    we.put(0);
    en.put(0);
  }

  int mmioRead(
    AudioOut dut,
    Logic addr,
    Logic we,
    Logic en,
    int a,
  ) {
    addr.put(a);
    we.put(0);
    en.put(1);
    return dut.rdata.value.toInt();
  }

  test('CpuConfig exposes CAP2_AUDIO_I2S only when enableAudioOut is set', () {
    const offCfg = CpuConfig(coreId: 0, enableAudioOut: false);
    const onCfg = CpuConfig(coreId: 3, enableAudioOut: true);
    expect(offCfg.cpuCaps2Word & MicroRISC4Constants.cap2AudioI2s, equals(0));
    expect(
      onCfg.cpuCaps2Word & MicroRISC4Constants.cap2AudioI2s,
      equals(MicroRISC4Constants.cap2AudioI2s),
    );
    const fpgaCfg = CpuConfig(
      enableAudioOut: true,
      memoryTarget: MemoryTarget.fpgaEcp5,
    );
    const asicCfg = CpuConfig(
      enableAudioOut: true,
      memoryTarget: MemoryTarget.asicSram,
    );
    expect(fpgaCfg.effectiveAudioUseBram, isTrue);
    expect(fpgaCfg.effectiveAudioFifoDepth, equals(512));
    expect(asicCfg.effectiveAudioUseBram, isFalse);
    expect(asicCfg.effectiveAudioFifoDepth, equals(64));
  });

  test('BRAM FIFO mode (Option B, FPGA ECP5) outputs exact Philips I2S stereo pair', () async {
    final clk = SimpleClockGenerator(10).clk;
    final rstN = Logic(name: 'rst_n');
    final addr = Logic(name: 'addr', width: 16);
    final wdata = Logic(name: 'wdata', width: 16);
    final we = Logic(name: 'we');
    final en = Logic(name: 'en');

    final dut = AudioOut(
      clk: clk,
      rstN: rstN,
      portBAddr: addr,
      portBWdata: wdata,
      portBWe: we,
      portBEn: en,
      fifoDepth: 512,
      useBram: true,
    );
    await dut.build();

    rstN.put(0);
    addr.put(0);
    wdata.put(0);
    we.put(0);
    en.put(0);

    unawaited(Simulator.run());
    try {
      await clk.nextPosedge;
      rstN.put(1);
      await clk.nextPosedge;

      await mmioWrite(clk, addr, wdata, we, en, MicroRISC4Constants.addrAudioDiv, 1);
      await mmioWrite(clk, addr, wdata, we, en, MicroRISC4Constants.addrAudioData, 0xA55A);
      await mmioWrite(clk, addr, wdata, we, en, MicroRISC4Constants.addrAudioData, 0x3C96);
      // Allow 2-cycle synchronous TdpBram Port A prefetch to settle before enable
      for (var i = 0; i < 4; i++) {
        await clk.nextPosedge;
      }
      await mmioWrite(
        clk,
        addr,
        wdata,
        we,
        en,
        MicroRISC4Constants.addrAudioCtrl,
        MicroRISC4Constants.audioCtrlEn |
            MicroRISC4Constants.audioCtrlStereo |
            MicroRISC4Constants.audioCtrlOffsetBin,
      );

      var prevBclk = dut.i2sBclk.value.toInt();
      var prevLrclk = dut.i2sLrclk.value.toInt();
      final leftBits = <int>[];
      final rightBits = <int>[];
      var capturing = false;
      var channel = -1;

      for (var cyc = 0; cyc < 300; cyc++) {
        await clk.nextPosedge;
        final bclk = dut.i2sBclk.value.toInt();
        final lrclk = dut.i2sLrclk.value.toInt();
        final sdata = dut.i2sSdata.value.toInt();
        if (prevBclk == 0 && bclk == 1) {
          if (lrclk != prevLrclk) {
            if (lrclk == 0 && !capturing) {
              capturing = true;
              channel = 0;
            } else if (capturing && lrclk == 1 && channel == 0) {
              if (leftBits.length < 16) leftBits.add(sdata);
              channel = 1;
            } else if (capturing && lrclk == 0 && channel == 1) {
              if (rightBits.length < 16) rightBits.add(sdata);
              break;
            }
          } else if (capturing) {
            if (channel == 0 && leftBits.length < 16) leftBits.add(sdata);
            else if (channel == 1 && rightBits.length < 16) rightBits.add(sdata);
          }
          prevLrclk = lrclk;
        }
        prevBclk = bclk;
      }

      int bitsToWord(List<int> bits) => bits.fold(0, (v, b) => (v << 1) | (b & 1));
      expect(leftBits.length, equals(16));
      expect(rightBits.length, equals(16));
      expect(bitsToWord(leftBits), equals(0x255A));
      expect(bitsToWord(rightBits), equals(0xBC96));
    } finally {
      await Simulator.endSimulation();
    }
  });

  test('FIFO push, fill/full/empty/wm flags, and soft reset', () async {
    final clk = SimpleClockGenerator(10).clk;
    final rstN = Logic(name: 'rst_n');
    final addr = Logic(name: 'addr', width: 16);
    final wdata = Logic(name: 'wdata', width: 16);
    final we = Logic(name: 'we');
    final en = Logic(name: 'en');

    final dut = AudioOut(
      clk: clk,
      rstN: rstN,
      portBAddr: addr,
      portBWdata: wdata,
      portBWe: we,
      portBEn: en,
      fifoDepth: 8,
    );
    await dut.build();

    rstN.put(0);
    addr.put(0);
    wdata.put(0);
    we.put(0);
    en.put(0);

    unawaited(Simulator.run());
    try {
      await clk.nextPosedge;
      rstN.put(1);
      await clk.nextPosedge;

      // Reset state: EMPTY=1, WM=1, FULL=0, fill=0
      var stat = mmioRead(dut, addr, we, en, MicroRISC4Constants.addrAudioStat);
      expect(stat & 0x1FF, equals(0));
      expect(stat & MicroRISC4Constants.audioStatEmpty, isNonZero);
      expect(stat & MicroRISC4Constants.audioStatWm, isNonZero);
      expect(stat & MicroRISC4Constants.audioStatFull, equals(0));

      // Push 3 samples (fill=3 > watermark 2 -> WM clears)
      for (var i = 0; i < 3; i++) {
        await mmioWrite(
          clk, addr, wdata, we, en, MicroRISC4Constants.addrAudioData, 0x1000 + i,
        );
      }
      stat = mmioRead(dut, addr, we, en, MicroRISC4Constants.addrAudioStat);
      expect(stat & 0x1FF, equals(3));
      expect(stat & MicroRISC4Constants.audioStatEmpty, equals(0));
      expect(stat & MicroRISC4Constants.audioStatWm, equals(0));

      // Fill remaining 5 slots to reach FULL (depth = 8)
      for (var i = 3; i < 10; i++) {
        await mmioWrite(
          clk, addr, wdata, we, en, MicroRISC4Constants.addrAudioData, 0x1000 + i,
        );
      }
      stat = mmioRead(dut, addr, we, en, MicroRISC4Constants.addrAudioStat);
      expect(stat & 0x1FF, equals(8));
      expect(stat & MicroRISC4Constants.audioStatFull, isNonZero);

      // Soft reset clears FIFO
      await mmioWrite(
        clk,
        addr,
        wdata,
        we,
        en,
        MicroRISC4Constants.addrAudioCtrl,
        MicroRISC4Constants.audioCtrlReset,
      );
      stat = mmioRead(dut, addr, we, en, MicroRISC4Constants.addrAudioStat);
      expect(stat & 0x1FF, equals(0));
      expect(stat & MicroRISC4Constants.audioStatEmpty, isNonZero);
      expect(stat & MicroRISC4Constants.audioStatFull, equals(0));
    } finally {
      await Simulator.endSimulation();
    }
  });

  test('I2S Philips 16-bit stereo framing, mono duplication, offset-binary & underrun W1C', () async {
    final clk = SimpleClockGenerator(10).clk;
    final rstN = Logic(name: 'rst_n');
    final addr = Logic(name: 'addr', width: 16);
    final wdata = Logic(name: 'wdata', width: 16);
    final we = Logic(name: 'we');
    final en = Logic(name: 'en');

    final dut = AudioOut(
      clk: clk,
      rstN: rstN,
      portBAddr: addr,
      portBWdata: wdata,
      portBWe: we,
      portBEn: en,
      fifoDepth: 8,
      enablePwm: true,
    );
    await dut.build();

    rstN.put(0);
    addr.put(0);
    wdata.put(0);
    we.put(0);
    en.put(0);

    unawaited(Simulator.run());
    try {
      await clk.nextPosedge;
      rstN.put(1);
      await clk.nextPosedge;

      // Fastest BCLK divider (1 clk per half-BCLK)
      await mmioWrite(
        clk, addr, wdata, we, en, MicroRISC4Constants.addrAudioDiv, 1,
      );
      // Push stereo pair: L = 0xA55A, R = 0x3C96 (with OFFSET_BIN=1 -> L=0x255A, R=0xBC96)
      await mmioWrite(
        clk, addr, wdata, we, en, MicroRISC4Constants.addrAudioData, 0xA55A,
      );
      await mmioWrite(
        clk, addr, wdata, we, en, MicroRISC4Constants.addrAudioData, 0x3C96,
      );

      // Enable stereo + offset-binary + watermark IRQ
      await mmioWrite(
        clk,
        addr,
        wdata,
        we,
        en,
        MicroRISC4Constants.addrAudioCtrl,
        MicroRISC4Constants.audioCtrlEn |
            MicroRISC4Constants.audioCtrlStereo |
            MicroRISC4Constants.audioCtrlOffsetBin |
            MicroRISC4Constants.audioCtrlWmIrq,
      );

      // Capture I2S bits sampled on rising edge of BCLK after LRCLK transitions.
      // Run enough cycles to capture a complete stereo pair plus underrun.
      var prevBclk = dut.i2sBclk.value.toInt();
      var prevLrclk = dut.i2sLrclk.value.toInt();
      final leftBits = <int>[];
      final rightBits = <int>[];
      var capturing = false;
      var channel = -1; // 0 = L, 1 = R
      var pwmToggles = 0;
      var prevPwmL = dut.audioPwmL.value.toInt();

      for (var cyc = 0; cyc < 300; cyc++) {
        await clk.nextPosedge;
        final bclk = dut.i2sBclk.value.toInt();
        final lrclk = dut.i2sLrclk.value.toInt();
        final sdata = dut.i2sSdata.value.toInt();
        final pwmL = dut.audioPwmL.value.toInt();
        if (pwmL != prevPwmL) pwmToggles++;
        prevPwmL = pwmL;

        if (prevBclk == 0 && bclk == 1) {
          if (lrclk != prevLrclk) {
            // Philips I2S: the rising BCLK edge coinciding with LRCLK transition
            // carries the trailing LSB (bit 0) of the PREVIOUS channel; MSB of the
            // new channel arrives on the following rising BCLK edge.
            if (lrclk == 0 && !capturing) {
              capturing = true;
              channel = 0;
            } else if (capturing && lrclk == 1 && channel == 0) {
              if (leftBits.length < 16) leftBits.add(sdata);
              channel = 1;
            } else if (capturing && lrclk == 0 && channel == 1) {
              if (rightBits.length < 16) rightBits.add(sdata);
              break;
            }
          } else if (capturing) {
            if (channel == 0 && leftBits.length < 16) {
              leftBits.add(sdata);
            } else if (channel == 1 && rightBits.length < 16) {
              rightBits.add(sdata);
            }
          }
          prevLrclk = lrclk;
        }
        prevBclk = bclk;
      }

      int bitsToWord(List<int> bits) {
        var v = 0;
        for (final b in bits) {
          v = (v << 1) | (b & 1);
        }
        return v;
      }

      expect(leftBits.length, equals(16));
      expect(rightBits.length, equals(16));
      // 0xA55A ^ 0x8000 = 0x255A, 0x3C96 ^ 0x8000 = 0xBC96
      expect(bitsToWord(leftBits), equals(0x255A));
      expect(bitsToWord(rightBits), equals(0xBC96));
      expect(pwmToggles, greaterThan(0));

      // Keep running with empty FIFO to trigger underrun flag
      for (var cyc = 0; cyc < 120; cyc++) {
        await clk.nextPosedge;
      }
      var stat = mmioRead(dut, addr, we, en, MicroRISC4Constants.addrAudioStat);
      expect(stat & MicroRISC4Constants.audioStatEmpty, isNonZero);
      expect(stat & MicroRISC4Constants.audioStatUnderrun, isNonZero);
      expect(dut.wmIrq.value.toInt(), equals(1));

      // Write-1-to-clear underrun flag
      await mmioWrite(
        clk,
        addr,
        wdata,
        we,
        en,
        MicroRISC4Constants.addrAudioStat,
        MicroRISC4Constants.audioStatUnderrun,
      );
      stat = mmioRead(dut, addr, we, en, MicroRISC4Constants.addrAudioStat);
      expect(stat & MicroRISC4Constants.audioStatUnderrun, equals(0));
    } finally {
      await Simulator.endSimulation();
    }
  });
}
