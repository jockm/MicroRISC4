// ==============================================================================
// FILE: hdl/mr4/test/fpu16_dsp_test.dart
// Tests P1 DSP enhancements on Fpu16Accelerator & Bf16Accelerator:
//   - Q1.15 <-> f16 / bf16 conversion (cmdQ15Bit = 0x4000)
//   - FPU16 FSAT (0xF): symmetric clamp to [-|B|, +|B|] and [-1.0, +1.0]
//   - FPU16 FMAC (0xE): RES = RES + A * B
// ==============================================================================

import 'dart:async';
import 'package:rohd/rohd.dart';
import 'package:test/test.dart';
import '../lib/bf16_accelerator.dart';
import '../lib/fpu16_accelerator.dart';

void main() {
  tearDown(() async {
    await Simulator.reset();
  });

  Future<void> wr(
    Logic clk,
    Logic addr,
    Logic wdata,
    Logic we,
    Logic en,
    int a,
    int v,
  ) async {
    addr.put(a);
    wdata.put(v & 0xFFFF);
    we.put(1);
    en.put(1);
    await clk.nextPosedge;
    we.put(0);
    en.put(0);
  }

  Future<int> rd(
    Logic clk,
    Logic addr,
    Logic we,
    Logic en,
    Logic rdata,
    int a,
  ) async {
    addr.put(a);
    we.put(0);
    en.put(1);
    await clk.nextPosedge;
    final val = rdata.value.toInt();
    en.put(0);
    return val;
  }

  Future<int> runFpu(
    Logic clk,
    Logic addr,
    Logic wdata,
    Logic we,
    Logic en,
    Logic rdata,
    Logic busy,
    int a,
    int b,
    int cmd,
  ) async {
    await wr(clk, addr, wdata, we, en, 0x0030, a);
    await wr(clk, addr, wdata, we, en, 0x0031, b);
    await wr(clk, addr, wdata, we, en, 0x0032, cmd);
    for (var i = 0; i < 120; i++) {
      if (busy.value.toInt() == 0) break;
      await clk.nextPosedge;
    }
    return rd(clk, addr, we, en, rdata, 0x0033);
  }

  test('Fpu16 Q1.15, FSAT, and FMAC', () async {
    final clk = SimpleClockGenerator(10).clk;
    final rstN = Logic(name: 'rst_n');
    final addr = Logic(name: 'addr', width: 16);
    final wdata = Logic(name: 'wdata', width: 16);
    final we = Logic(name: 'we');
    final en = Logic(name: 'en');

    final dut = Fpu16Accelerator(
      clk: clk,
      rstN: rstN,
      portBAddr: addr,
      portBWdata: wdata,
      portBWe: we,
      portBEn: en,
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

      // 1) Q1.15 ITOF: 16384 (0x4000) -> +0.5 (0x3800), -16384 (0xC000) -> -0.5 (0xB800)
      var r = await runFpu(
        clk, addr, wdata, we, en, dut.rdata, dut.busy,
        0x4000, 0, Fpu16Accelerator.cmdItof | Fpu16Accelerator.cmdQ15Bit,
      );
      expect(r, equals(0x3800));
      r = await runFpu(
        clk, addr, wdata, we, en, dut.rdata, dut.busy,
        0xC000, 0, Fpu16Accelerator.cmdItof | Fpu16Accelerator.cmdQ15Bit,
      );
      expect(r, equals(0xB800));

      // 2) Q1.15 FTOI: +0.5 (0x3800) -> 16384 (0x4000), +2.0 (0x4000) -> saturates 0x7FFF
      r = await runFpu(
        clk, addr, wdata, we, en, dut.rdata, dut.busy,
        0x3800, 0, Fpu16Accelerator.cmdFtoi | Fpu16Accelerator.cmdQ15Bit,
      );
      expect(r, equals(0x4000));
      r = await runFpu(
        clk, addr, wdata, we, en, dut.rdata, dut.busy,
        0x4000, 0, Fpu16Accelerator.cmdFtoi | Fpu16Accelerator.cmdQ15Bit,
      );
      expect(r, equals(0x7FFF));

      // 3) FSAT (0xF): clamp +2.0 to [-1.0, +1.0] (B=0) -> +1.0 (0x3C00)
      r = await runFpu(
        clk, addr, wdata, we, en, dut.rdata, dut.busy,
        0x4000, 0x0000, Fpu16Accelerator.cmdFsat,
      );
      expect(r, equals(0x3C00));
      // clamp -2.0 (0xC000) to [-0.5, +0.5] (B=0x3800) -> -0.5 (0xB800)
      r = await runFpu(
        clk, addr, wdata, we, en, dut.rdata, dut.busy,
        0xC000, 0x3800, Fpu16Accelerator.cmdFsat,
      );
      expect(r, equals(0xB800));
      // leave +0.5 inside [-1.0, +1.0] unchanged
      r = await runFpu(
        clk, addr, wdata, we, en, dut.rdata, dut.busy,
        0x3800, 0x0000, Fpu16Accelerator.cmdFsat,
      );
      expect(r, equals(0x3800));

      // 4) FMAC (0xE): start RES = 1.0 (0x3C00), then RES += 2.0 * 1.5 = 4.0 (0x4400)
      r = await runFpu(
        clk, addr, wdata, we, en, dut.rdata, dut.busy,
        0x3C00, 0x0000, Fpu16Accelerator.cmdFadd,
      );
      expect(r, equals(0x3C00));
      r = await runFpu(
        clk, addr, wdata, we, en, dut.rdata, dut.busy,
        0x4000, 0x3E00, Fpu16Accelerator.cmdFmac,
      );
      expect(r, equals(0x4400));
    } finally {
      await Simulator.endSimulation();
    }
  });

  test('Bf16 Q1.15 round-trip', () async {
    final clk = SimpleClockGenerator(10).clk;
    final rstN = Logic(name: 'rst_n');
    final addr = Logic(name: 'addr', width: 16);
    final wdata = Logic(name: 'wdata', width: 16);
    final we = Logic(name: 'we');
    final en = Logic(name: 'en');

    final dut = Bf16Accelerator(
      clk: clk,
      rstN: rstN,
      portBAddr: addr,
      portBWdata: wdata,
      portBWe: we,
      portBEn: en,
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

      // Q1.15 ITOF: 16384 (0x4000) -> +0.5 in BF16 (0x3F00)
      await wr(clk, addr, wdata, we, en, 0x0058, 0x4000);
      await wr(
        clk, addr, wdata, we, en, 0x005A,
        Bf16Accelerator.cmdItof | Bf16Accelerator.cmdQ15Bit,
      );
      var r = await rd(clk, addr, we, en, dut.rdata, 0x005B);
      expect(r, equals(0x3F00));

      // Q1.15 FTOI: +0.5 (0x3F00) -> 16384 (0x4000)
      await wr(clk, addr, wdata, we, en, 0x0058, 0x3F00);
      await wr(
        clk, addr, wdata, we, en, 0x005A,
        Bf16Accelerator.cmdFtoi | Bf16Accelerator.cmdQ15Bit,
      );
      r = await rd(clk, addr, we, en, dut.rdata, 0x005B);
      expect(r, equals(0x4000));
    } finally {
      await Simulator.endSimulation();
    }
  });
}
