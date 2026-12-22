// ==============================================================================
// FILE: hdl/mr4/test/fp8_bf16_accelerator_test.dart
// Phase 6 Track 6.4b/c: Exhaustive & Edge-Case Tests + mr4sim Parity for
// Fp8x2Accelerator (OCP E4M3FN / E5M2) and Bf16Accelerator (IEEE RNE).
// ==============================================================================

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:microrisc4_rohd/bf16_accelerator.dart';
import 'package:microrisc4_rohd/constants.dart';
import 'package:microrisc4_rohd/cpu_config.dart';
import 'package:microrisc4_rohd/fp8x2_accelerator.dart';
import 'package:rohd/rohd.dart';
import 'package:test/test.dart';

void main() {
  setUp(() async {
    await Simulator.reset();
  });

  group('Fp8x2Accelerator (OCP E4M3FN / E5M2)', () {
    test('Exhaustive 256-entry E4M3FN and E5M2 <-> f16 round-trip', () {
      for (var b = 0; b < 256; b++) {
        // E4M3FN
        final e4f16 = Fp8x2Accelerator.e4m3ToF16Bits(b);
        final e4Back = Fp8x2Accelerator.f16ToE4m3Bits(e4f16);
        if (((b >> 3) & 0xF) == 15 && (b & 7) == 7) {
          expect(e4Back & 0x7F, equals(Fp8x2Accelerator.e4m3QNaN));
        } else {
          expect(e4Back, equals(b),
              reason: 'E4M3FN round-trip mismatch at 0x${b.toRadixString(16)}');
        }

        // E5M2
        final e5f16 = Fp8x2Accelerator.e5m2ToF16Bits(b);
        final e5Back = Fp8x2Accelerator.f16ToE5m2Bits(e5f16);
        if (((b >> 2) & 0x1F) == 31 && (b & 3) != 0) {
          expect(e5Back & 0x7F, equals(Fp8x2Accelerator.e5m2QNaN));
        } else {
          expect(e5Back, equals(b),
              reason: 'E5M2 round-trip mismatch at 0x${b.toRadixString(16)}');
        }
      }
    });

    test('ROHD MMIO ops match reference across E4M3FN and E5M2', () async {
      final clk = SimpleClockGenerator(10).clk;
      final rstN = Logic(name: 'rst_n');
      final addr = Logic(name: 'addr', width: 16);
      final wdata = Logic(name: 'wdata', width: 16);
      final we = Logic(name: 'we');
      final en = Logic(name: 'en');

      final dut = Fp8x2Accelerator(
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

      Future<void> mmioWrite(int a, int v) async {
        addr.put(a);
        wdata.put(v);
        we.put(1);
        en.put(1);
        await clk.nextPosedge;
        we.put(0);
        en.put(0);
      }

      Future<int> mmioRead(int a) async {
        addr.put(a);
        we.put(0);
        en.put(1);
        await clk.nextPosedge;
        final val = dut.rdata.value.toInt();
        en.put(0);
        return val;
      }

      unawaited(Simulator.run());
      try {
        await clk.nextPosedge;
        await clk.nextPosedge;
        rstN.put(1);
        await clk.nextPosedge;

        // 1.0 = 0x38, 2.0 = 0x40 in E4M3FN; 1.0 = 0x3C, 2.0 = 0x40 in E5M2
        const aE4 = 0x4038; // {2.0, 1.0}
        const bE4 = 0x3840; // {1.0, 2.0}
        await mmioWrite(MicroRISC4Constants.addrFp8A, aE4);
        await mmioWrite(MicroRISC4Constants.addrFp8B, bE4);
        await mmioWrite(MicroRISC4Constants.addrFp8Acc, 0x3C00); // 1.0 in f16

        for (final cmd in [
          Fp8x2Accelerator.cmdAdd,
          Fp8x2Accelerator.cmdSub,
          Fp8x2Accelerator.cmdMul,
          Fp8x2Accelerator.cmdMin,
          Fp8x2Accelerator.cmdMax,
          Fp8x2Accelerator.cmdAbs,
          Fp8x2Accelerator.cmdNeg,
          Fp8x2Accelerator.cmdDot,
          Fp8x2Accelerator.cmdDotAcc,
          Fp8x2Accelerator.cmdFp8ToF16,
          Fp8x2Accelerator.cmdExtract,
        ]) {
          final accBefore = await mmioRead(MicroRISC4Constants.addrFp8Acc);
          final exp = Fp8x2Accelerator.evalCmd(
              cmd, Fp8x2Accelerator.fmtE4M3Fn, 0, aE4, bE4, accBefore);
          await mmioWrite(MicroRISC4Constants.addrFp8CmdStat, cmd);
          final got = await mmioRead(MicroRISC4Constants.addrFp8Res);
          expect(got, equals(exp), reason: 'E4M3FN cmd=0x${cmd.toRadixString(16)}');
        }

        // E5M2 mode check (fmt = 1 -> bit 6)
        const aE5 = 0x403C; // {2.0, 1.0}
        const bE5 = 0x3C40; // {1.0, 2.0}
        await mmioWrite(MicroRISC4Constants.addrFp8A, aE5);
        await mmioWrite(MicroRISC4Constants.addrFp8B, bE5);
        await mmioWrite(
            MicroRISC4Constants.addrFp8CmdStat, (1 << 6) | Fp8x2Accelerator.cmdDot);
        final dotE5 = await mmioRead(MicroRISC4Constants.addrFp8Res);
        expect(dotE5, equals(0x4400)); // 1*2 + 2*1 = 4.0 in f16 (0x4400)
      } finally {
        await Simulator.endSimulation();
      }
    });
  });

  group('Bf16Accelerator (IEEE RNE)', () {
    test('ROHD MMIO ops, NaN/Inf/signed-zero & sticky flags', () async {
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

      Future<void> mmioWrite(int a, int v) async {
        addr.put(a);
        wdata.put(v);
        we.put(1);
        en.put(1);
        await clk.nextPosedge;
        we.put(0);
        en.put(0);
      }

      Future<int> mmioRead(int a) async {
        addr.put(a);
        we.put(0);
        en.put(1);
        await clk.nextPosedge;
        final val = dut.rdata.value.toInt();
        en.put(0);
        return val;
      }

      unawaited(Simulator.run());
      try {
        await clk.nextPosedge;
        await clk.nextPosedge;
        rstN.put(1);
        await clk.nextPosedge;

        // 3.0 = 0x4040, 4.0 = 0x4080 -> 3.0 + 4.0 = 7.0 (0x40E0)
        await mmioWrite(MicroRISC4Constants.addrBf16A, 0x4040);
        await mmioWrite(MicroRISC4Constants.addrBf16B, 0x4080);
        await mmioWrite(MicroRISC4Constants.addrBf16CmdStat,
            0x8000 | Bf16Accelerator.cmdFadd);
        expect(await mmioRead(MicroRISC4Constants.addrBf16Res), equals(0x40E0));
        expect(await mmioRead(MicroRISC4Constants.addrBf16Flags), equals(0));

        // 1.0 / 0.0 -> +Inf (0x7F80) + DZ flag (0x8)
        await mmioWrite(MicroRISC4Constants.addrBf16A, 0x3F80);
        await mmioWrite(MicroRISC4Constants.addrBf16B, 0x0000);
        await mmioWrite(MicroRISC4Constants.addrBf16CmdStat,
            0x8000 | Bf16Accelerator.cmdFdiv);
        expect(await mmioRead(MicroRISC4Constants.addrBf16Res), equals(0x7F80));
        expect(await mmioRead(MicroRISC4Constants.addrBf16Flags),
            equals(Bf16Accelerator.flagDz));

        // sqrt(-1.0) -> qNaN (0x7FC0) + NV flag (0x10)
        await mmioWrite(MicroRISC4Constants.addrBf16A, 0xBF80);
        await mmioWrite(
            MicroRISC4Constants.addrBf16CmdStat, Bf16Accelerator.cmdFsqrt);
        expect(await mmioRead(MicroRISC4Constants.addrBf16Res),
            equals(Bf16Accelerator.qNaN));
        expect(await mmioRead(MicroRISC4Constants.addrBf16Flags),
            equals(Bf16Accelerator.flagDz | Bf16Accelerator.flagNv));

        // f16 5.0 (0x4500) <-> bf16 5.0 (0x40A0)
        await mmioWrite(MicroRISC4Constants.addrBf16A, 0x4500);
        await mmioWrite(MicroRISC4Constants.addrBf16CmdStat,
            0x8000 | Bf16Accelerator.cmdF16ToBf16);
        expect(await mmioRead(MicroRISC4Constants.addrBf16Res), equals(0x40A0));
        await mmioWrite(MicroRISC4Constants.addrBf16A, 0x40A0);
        await mmioWrite(
            MicroRISC4Constants.addrBf16CmdStat, Bf16Accelerator.cmdBf16ToF16);
        expect(await mmioRead(MicroRISC4Constants.addrBf16Res), equals(0x4500));
      } finally {
        await Simulator.endSimulation();
      }
    });
  });

  test('CpuConfig defaults OFF and sets CAP_FP8/CAP_BF16 when enabled', () {
    const def = CpuConfig();
    expect(def.enableFp8, isFalse);
    expect(def.enableBf16, isFalse);
    expect(def.cpuCapsWord & MicroRISC4Constants.capFp8, equals(0));
    expect(def.cpuCapsWord & MicroRISC4Constants.capBf16, equals(0));

    const both = CpuConfig(enableFp8: true, enableBf16: true);
    expect(both.cpuCapsWord & MicroRISC4Constants.capFp8,
        equals(MicroRISC4Constants.capFp8));
    expect(both.cpuCapsWord & MicroRISC4Constants.capBf16,
        equals(MicroRISC4Constants.capBf16));
  });

  test('Exact Dart <-> tools/mr4sim.py parity for FP8x2 and BF16', () {
    final repoRoot = Directory.current.parent.parent.path;
    final pyRes = Process.runSync('python3', [
      '-c',
      '''
import json, sys
sys.path.insert(0, "$repoRoot/tools")
import mr4sim

s = mr4sim.MicroRISC4Sim()
s.enable_fp8 = True
s.enable_bf16 = True

out = {"e4": [], "e5": [], "bf16": []}
for b in range(256):
    out["e4"].append(s._fp8_to_f16_bits(b, 0))
    out["e5"].append(s._fp8_to_f16_bits(b, 1))

pairs = [(0x4040, 0x4080), (0x3F80, 0x0000), (0xBF80, 0x3F80), (0x7F80, 0xFF80), (0x4500, 0x0000)]
for a, b in pairs:
    for cmd in range(16):
        s.write_mem(0x0058, a)
        s.write_mem(0x0059, b)
        s.write_mem(0x005A, 0x8000 | cmd)
        out["bf16"].append([s.read_mem(0x005B), s.read_mem(0x005C)])

print(json.dumps(out))
''',
    ]);
    expect(pyRes.exitCode, equals(0), reason: 'python parity failed: ${pyRes.stderr}');
    final data = jsonDecode(pyRes.stdout as String) as Map<String, dynamic>;

    final pyE4 = (data['e4'] as List).cast<int>();
    final pyE5 = (data['e5'] as List).cast<int>();
    for (var b = 0; b < 256; b++) {
      expect(Fp8x2Accelerator.e4m3ToF16Bits(b), equals(pyE4[b]));
      expect(Fp8x2Accelerator.e5m2ToF16Bits(b), equals(pyE5[b]));
    }

    final pairs = [
      (0x4040, 0x4080),
      (0x3F80, 0x0000),
      (0xBF80, 0x3F80),
      (0x7F80, 0xFF80),
      (0x4500, 0x0000),
    ];
    final pyBf16 = (data['bf16'] as List);
    var idx = 0;
    for (final (a, b) in pairs) {
      for (var cmd = 0; cmd < 16; cmd++) {
        final (res, fl) = Bf16Accelerator.evalCmd(cmd, a, b);
        final pyPair = (pyBf16[idx++] as List).cast<int>();
        expect(res, equals(pyPair[0]), reason: 'BF16 res cmd=$cmd a=$a b=$b');
        expect(fl, equals(pyPair[1]), reason: 'BF16 flags cmd=$cmd a=$a b=$b');
      }
    }
  });
}
