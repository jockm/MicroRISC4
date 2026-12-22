// ==============================================================================
// FILE: hdl/mr4/test/fp4x4_accelerator_test.dart
// Comprehensive OCP MXFP4 (E2M1) Fp4x4Accelerator Verification (Phase 5 R.1a)
//   - Exhaustive 256-pair (16x16) 4-lane verification: ADD, SUB, MUL, MIN, MAX
//   - Exhaustive 16-code verification: ABS, NEG, FP4_TO_F16, EXTRACT (all lanes)
//   - Exact RNE boundary sweep for F16_TO_FP4 & lane-selective PACK_F16
//   - Exact 1-cycle 4-lane fused DOT -> IEEE-754 binary16 (zero rounding error)
//   - 2-cycle pipelined DOT_ACC with IEEE-754 f16 RNE, subnormals, Inf/NaN
//   - CpuCore(enableFp4: true/false) CPU_CAPS.b11 + live MMIO program + SV check
// ==============================================================================

import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'package:test/test.dart';
import 'package:rohd/rohd.dart';
import 'package:microrisc4_rohd/constants.dart';
import 'package:microrisc4_rohd/cpu_config.dart';
import 'package:microrisc4_rohd/cpu_core.dart';
import 'package:microrisc4_rohd/fp4x4_accelerator.dart';

/// Pure-Dart reference: exact IEEE-754 binary16 -> double.
double f16ToDouble(int h) {
  final sign = (h & 0x8000) != 0 ? -1.0 : 1.0;
  final exp = (h >> 10) & 0x1F;
  final frac = h & 0x03FF;
  if (exp == 0) {
    if (frac == 0) return sign == -1.0 ? -0.0 : 0.0;
    return sign * (frac / 1024.0) * pow(2.0, -14);
  }
  if (exp == 31) {
    if (frac == 0) return sign * double.infinity;
    return double.nan;
  }
  return sign * (1.0 + frac / 1024.0) * pow(2.0, exp - 15);
}

/// Pure-Dart reference: exact double -> IEEE-754 binary16 (RNE).
int doubleToF16(double x) {
  if (x.isNaN) return Fp4x4Accelerator.qNaN;
  final neg = x.isNegative;
  final signBit = neg ? 0x8000 : 0x0000;
  final ax = x.abs();
  if (ax == 0.0) return signBit;
  if (ax.isInfinite) return signBit | 0x7C00;

  // Subnormal or underflow (< 2^-14)
  final minNorm = pow(2.0, -14).toDouble();
  if (ax < minNorm) {
    final scaled = ax / pow(2.0, -24).toDouble(); // units of 2^-24
    final fl = scaled.floor();
    final rem = scaled - fl;
    var mant = fl;
    if (rem > 0.5 || (rem == 0.5 && (fl & 1) == 1)) mant++;
    if (mant >= 1024) return signBit | 0x0400; // rounds to smallest normal
    return signBit | mant;
  }

  // Normal range
  var e = (log(ax) / ln2).floor();
  while (ax < pow(2.0, e)) {
    e--;
  }
  while (ax >= pow(2.0, e + 1)) {
    e++;
  }
  final sig = (ax / pow(2.0, e) - 1.0) * 1024.0;
  final fl = sig.floor();
  final rem = sig - fl;
  var frac = fl;
  if (rem > 0.5 || (rem == 0.5 && (fl & 1) == 1)) frac++;
  if (frac >= 1024) {
    frac = 0;
    e++;
  }
  final biased = e + 15;
  if (biased >= 31) return signBit | 0x7C00;
  return signBit | (biased << 10) | frac;
}

/// Reference E2M1 quantization of exact finite double (RNE, saturating).
int refDoubleToFp4(double x, {bool negZero = false}) {
  if (x.isNaN) return 0;
  final neg = x == 0.0 ? negZero : x.isNegative;
  final ax = x.abs();
  int code;
  if (ax <= 0.25) {
    code = 0; // 0.0 (tie at 0.25 -> even 0)
  } else if (ax < 0.75) {
    code = 1; // 0.5
  } else if (ax <= 1.25) {
    code = 2; // 1.0 (ties at 0.75, 1.25 -> even 2)
  } else if (ax < 1.75) {
    code = 3; // 1.5
  } else if (ax <= 2.5) {
    code = 4; // 2.0 (ties at 1.75, 2.5 -> even 4)
  } else if (ax < 3.5) {
    code = 5; // 3.0
  } else if (ax <= 5.0) {
    code = 6; // 4.0 (ties at 3.5, 5.0 -> even 6)
  } else {
    code = 7; // 6.0 (saturating)
  }
  return (neg ? 8 : 0) | code;
}

int refAddSub(int a, int b, {required bool sub}) {
  final sa = (a & 8) != 0;
  final sb = sub ? ((b & 8) == 0) : ((b & 8) != 0);
  final va = Fp4x4Accelerator.decodeE2m1(a);
  final vb = sub ? -Fp4x4Accelerator.decodeE2m1(b) : Fp4x4Accelerator.decodeE2m1(b);
  final sum = va + vb;
  // Signed zero: IEEE-754 RNE says (-0)+(-0)=-0, exact cancellation -> +0
  final negZ = (va == 0.0 && vb == 0.0 && sa && sb);
  return refDoubleToFp4(sum, negZero: negZ);
}

int refMul(int a, int b) {
  final neg = (((a >> 3) ^ (b >> 3)) & 1) != 0;
  final prod = Fp4x4Accelerator.decodeE2m1(a) * Fp4x4Accelerator.decodeE2m1(b);
  return refDoubleToFp4(prod, negZero: neg);
}

int refMinMax(int a, int b, {required bool isMax}) {
  // Total order with -0.0 < +0.0
  final va = Fp4x4Accelerator.decodeE2m1(a);
  final vb = Fp4x4Accelerator.decodeE2m1(b);
  bool aLtB;
  if (va == 0.0 && vb == 0.0) {
    aLtB = ((a & 8) != 0) && ((b & 8) == 0);
  } else {
    aLtB = va < vb;
  }
  return isMax ? (aLtB ? b : a) : (aLtB ? a : b);
}

int pack4(int l0, int l1, int l2, int l3) =>
    (l0 & 0xF) | ((l1 & 0xF) << 4) | ((l2 & 0xF) << 8) | ((l3 & 0xF) << 12);

void main() {
  tearDown(() async {
    await Simulator.reset();
  });

  group('Fp4x4Accelerator OCP MXFP4 (E2M1) Hardware Tests', () {
    test('Exhaustive 256-pair 4-lane SIMD ops, conversions, DOT, and 2-cycle DOT_ACC',
        () async {
      final clk = SimpleClockGenerator(10).clk;
      final rstN = Logic(name: 'rst_n');
      final addr = Logic(name: 'port_b_addr', width: 16);
      final wdata = Logic(name: 'port_b_wdata', width: 16);
      final we = Logic(name: 'port_b_we');
      final en = Logic(name: 'port_b_en');

      final fp4 = Fp4x4Accelerator(
        clk: clk,
        rstN: rstN,
        portBAddr: addr,
        portBWdata: wdata,
        portBWe: we,
        portBEn: en,
      );
      await fp4.build();

      rstN.put(0);
      en.put(0);
      we.put(0);
      addr.put(0);
      wdata.put(0);

      Future<void> tick() async {
        await clk.nextPosedge;
        await Simulator.postTick.first;
      }

      unawaited(Simulator.run());
      try {
        Future<void> writeReg(int a, int v) async {
          en.put(1);
          we.put(1);
          addr.put(a);
          wdata.put(v & 0xFFFF);
          await tick();
          en.put(0);
          we.put(0);
        }

        int readRegComb(int a) {
          en.put(0);
          we.put(0);
          addr.put(a);
          expect(fp4.match.value.toInt(), equals(1));
          return fp4.rdata.value.toInt();
        }

        Future<int> runOp1(int a, int b, int cmd) async {
          await writeReg(MicroRISC4Constants.addrFp4A, a);
          await writeReg(MicroRISC4Constants.addrFp4B, b);
          await writeReg(MicroRISC4Constants.addrFp4CmdStat, cmd);
          expect(readRegComb(MicroRISC4Constants.addrFp4CmdStat), equals(0));
          return readRegComb(MicroRISC4Constants.addrFp4Res);
        }

        // Reset pulse
        await tick();
        await tick();
        rstN.put(1);
        await tick();

        // Address decode boundaries: 0x0037 and 0x003D must NOT match
        addr.put(0x0037);
        expect(fp4.match.value.toInt(), equals(0));
        addr.put(0x003D);
        expect(fp4.match.value.toInt(), equals(0));
        addr.put(0x0038);
        expect(fp4.match.value.toInt(), equals(1));

        // 1. Exhaustive 16x16 = 256 pairs for ADD, SUB, MUL, MIN, MAX (packed 4/word)
        for (var a = 0; a < 16; a++) {
          for (var bBase = 0; bBase < 16; bBase += 4) {
            final wordA = pack4(a, a, a, a);
            final wordB = pack4(bBase, bBase + 1, bBase + 2, bBase + 3);

            final expAdd = pack4(
              refAddSub(a, bBase + 0, sub: false),
              refAddSub(a, bBase + 1, sub: false),
              refAddSub(a, bBase + 2, sub: false),
              refAddSub(a, bBase + 3, sub: false),
            );
            final expSub = pack4(
              refAddSub(a, bBase + 0, sub: true),
              refAddSub(a, bBase + 1, sub: true),
              refAddSub(a, bBase + 2, sub: true),
              refAddSub(a, bBase + 3, sub: true),
            );
            final expMul = pack4(
              refMul(a, bBase + 0),
              refMul(a, bBase + 1),
              refMul(a, bBase + 2),
              refMul(a, bBase + 3),
            );
            final expMin = pack4(
              refMinMax(a, bBase + 0, isMax: false),
              refMinMax(a, bBase + 1, isMax: false),
              refMinMax(a, bBase + 2, isMax: false),
              refMinMax(a, bBase + 3, isMax: false),
            );
            final expMax = pack4(
              refMinMax(a, bBase + 0, isMax: true),
              refMinMax(a, bBase + 1, isMax: true),
              refMinMax(a, bBase + 2, isMax: true),
              refMinMax(a, bBase + 3, isMax: true),
            );

            await writeReg(MicroRISC4Constants.addrFp4A, wordA);
            await writeReg(MicroRISC4Constants.addrFp4B, wordB);

            await writeReg(MicroRISC4Constants.addrFp4CmdStat, Fp4x4Accelerator.cmdAdd);
            expect(readRegComb(MicroRISC4Constants.addrFp4Res), equals(expAdd),
                reason: 'ADD mismatch a=$a bBase=$bBase');

            await writeReg(MicroRISC4Constants.addrFp4CmdStat, Fp4x4Accelerator.cmdSub);
            expect(readRegComb(MicroRISC4Constants.addrFp4Res), equals(expSub),
                reason: 'SUB mismatch a=$a bBase=$bBase');

            await writeReg(MicroRISC4Constants.addrFp4CmdStat, Fp4x4Accelerator.cmdMul);
            expect(readRegComb(MicroRISC4Constants.addrFp4Res), equals(expMul),
                reason: 'MUL mismatch a=$a bBase=$bBase');

            await writeReg(MicroRISC4Constants.addrFp4CmdStat, Fp4x4Accelerator.cmdMin);
            expect(readRegComb(MicroRISC4Constants.addrFp4Res), equals(expMin),
                reason: 'MIN mismatch a=$a bBase=$bBase');

            await writeReg(MicroRISC4Constants.addrFp4CmdStat, Fp4x4Accelerator.cmdMax);
            expect(readRegComb(MicroRISC4Constants.addrFp4Res), equals(expMax),
                reason: 'MAX mismatch a=$a bBase=$bBase');
          }
        }

        // 2. Exhaustive ABS, NEG, EXTRACT, FP4_TO_F16 across all 16 codes & 4 lanes
        for (var base = 0; base < 16; base += 4) {
          final w = pack4(base, base + 1, base + 2, base + 3);
          final expAbs = pack4(
              base & 7, (base + 1) & 7, (base + 2) & 7, (base + 3) & 7);
          final expNeg = pack4(
              base ^ 8, (base + 1) ^ 8, (base + 2) ^ 8, (base + 3) ^ 8);

          expect(await runOp1(w, 0, Fp4x4Accelerator.cmdAbs), equals(expAbs));
          expect(await runOp1(w, 0, Fp4x4Accelerator.cmdNeg), equals(expNeg));

          for (var lane = 0; lane < 4; lane++) {
            final code = base + lane;
            expect(
              await runOp1(w, lane, Fp4x4Accelerator.cmdExtract),
              equals(code),
              reason: 'EXTRACT lane=$lane code=$code',
            );
            final expF16 = ((code & 8) != 0 ? 0x8000 : 0) |
                Fp4x4Accelerator.e2m1F16PosTable[code & 7];
            expect(
              await runOp1(w, lane, Fp4x4Accelerator.cmdFp4ToF16),
              equals(expF16),
              reason: 'FP4_TO_F16 lane=$lane code=$code',
            );
          }
        }

        // 3. Exact RNE boundary sweep for F16_TO_FP4 (both signs + NaN/Inf/subnormals)
        final f16Probe = <int>[
          0x0000, 0x8000, // +0.0, -0.0
          0x0001, 0x03FF, // smallest/largest subnormal -> 0.0
          0x33FF, 0x3400, 0x3401, // 0.25-ulp, 0.25 (tie->0), 0.25+ulp (->0.5)
          0x3800, // 0.5
          0x39FF, 0x3A00, 0x3A01, // 0.75-ulp (->0.5), 0.75 (tie->1.0), 0.75+ulp
          0x3C00, // 1.0
          0x3CFF, 0x3D00, 0x3D01, // 1.25-ulp, 1.25 (tie->1.0), 1.25+ulp (->1.5)
          0x3E00, // 1.5
          0x3EFF, 0x3F00, 0x3F01, // 1.75-ulp (->1.5), 1.75 (tie->2.0), 1.75+ulp
          0x4000, // 2.0
          0x40FF, 0x4100, 0x4101, // 2.5-ulp, 2.5 (tie->2.0), 2.5+ulp (->3.0)
          0x4200, // 3.0
          0x42FF, 0x4300, 0x4301, // 3.5-ulp (->3.0), 3.5 (tie->4.0), 3.5+ulp
          0x4400, // 4.0
          0x44FF, 0x4500, 0x4501, // 5.0-ulp, 5.0 (tie->4.0), 5.0+ulp (->6.0)
          0x4600, 0x7BFF, 0x7C00, // 6.0, 65504, +Inf -> sat 6.0
          0x7E00, 0x7C01, 0xFE00, // qNaN, sNaN, -qNaN -> +0.0
        ];
        for (final h in f16Probe) {
          for (final flipSign in [0x0000, 0x8000]) {
            final f16 = h ^ flipSign;
            final d = f16ToDouble(f16);
            final expected = d.isNaN
                ? 0
                : refDoubleToFp4(d, negZero: (f16 & 0x8000) != 0);
            expect(
              await runOp1(f16, 0, Fp4x4Accelerator.cmdF16ToFp4),
              equals(expected),
              reason: 'F16_TO_FP4 mismatch for f16=0x${f16.toRadixString(16)}',
            );
          }
        }

        // 4. Lane-selective PACK_F16 (build {-6.0, +1.5, -0.5, +4.0} into RES)
        await writeReg(MicroRISC4Constants.addrFp4A, 0x4400); // +4.0 -> 0x6
        await writeReg(MicroRISC4Constants.addrFp4CmdStat,
            (0 << 4) | Fp4x4Accelerator.cmdPackF16);
        await writeReg(MicroRISC4Constants.addrFp4A, 0xB800); // -0.5 -> 0x9
        await writeReg(MicroRISC4Constants.addrFp4CmdStat,
            (1 << 4) | Fp4x4Accelerator.cmdPackF16);
        await writeReg(MicroRISC4Constants.addrFp4A, 0x3E00); // +1.5 -> 0x3
        await writeReg(MicroRISC4Constants.addrFp4CmdStat,
            (2 << 4) | Fp4x4Accelerator.cmdPackF16);
        await writeReg(MicroRISC4Constants.addrFp4A, 0xC600); // -6.0 -> 0xF
        await writeReg(MicroRISC4Constants.addrFp4CmdStat,
            (3 << 4) | Fp4x4Accelerator.cmdPackF16);
        expect(readRegComb(MicroRISC4Constants.addrFp4Res),
            equals(pack4(0x6, 0x9, 0x3, 0xF)));

        // 5. Exact 4-lane fused DOT -> IEEE-754 f16 (corner cases + 64 PRNG vectors)
        final dotCorners = <(int, int)>[
          (0x0000, 0x0000), // 0
          (0x7777, 0x7777), // +144.0 (max positive)
          (0x7777, 0xFFFF), // -144.0 (max negative)
          (0x1000, 0x1000), // +0.25 (min positive non-zero)
          (0x1000, 0x9000), // -0.25
          (0x7777, 0xF7F7), // exact cancellation: 36-36+36-36 = +0.0
          (pack4(0x3, 0x5, 0xA, 0xE), pack4(0x1, 0x7, 0x4, 0x6)),
        ];
        final rng = Random(0x4D523404);
        for (var i = 0; i < 64; i++) {
          dotCorners.add((rng.nextInt(0x10000), rng.nextInt(0x10000)));
        }
        for (final (wa, wb) in dotCorners) {
          var exact = 0.0;
          for (var lane = 0; lane < 4; lane++) {
            exact += Fp4x4Accelerator.decodeE2m1((wa >> (lane * 4)) & 0xF) *
                Fp4x4Accelerator.decodeE2m1((wb >> (lane * 4)) & 0xF);
          }
          final expF16 = exact == 0.0 ? 0x0000 : doubleToF16(exact);
          expect(
            await runOp1(wa, wb, Fp4x4Accelerator.cmdDot),
            equals(expF16),
            reason:
                'DOT mismatch wa=0x${wa.toRadixString(16)} wb=0x${wb.toRadixString(16)} exact=$exact',
          );
        }

        // 6. 2-cycle pipelined DOT_ACC: busy handshake, pipelined back-to-back,
        //    RNE ties, subnormals, overflow, Inf/NaN
        await writeReg(MicroRISC4Constants.addrFp4Acc, 0x3C00); // seed = 1.0
        await writeReg(MicroRISC4Constants.addrFp4A, pack4(0x2, 0x3, 0x4, 0x5)); // [1,1.5,2,3]
        await writeReg(MicroRISC4Constants.addrFp4B, pack4(0x2, 0x2, 0x2, 0x2)); // [1,1,1,1] -> dot=7.5
        await writeReg(MicroRISC4Constants.addrFp4CmdStat, Fp4x4Accelerator.cmdDotAcc);
        // Immediately after Stage-1 posedge, busy MUST be 1
        expect(readRegComb(MicroRISC4Constants.addrFp4CmdStat), equals(1));
        // Pipeline next operands WHILE Stage-2 finishes!
        await writeReg(MicroRISC4Constants.addrFp4A, pack4(0x9, 0xA, 0x0, 0x0)); // [-0.5,-1,0,0]
        // Stage-2 just completed on the writeReg posedge above -> busy=0, ACC=8.5 (0x4840)
        expect(readRegComb(MicroRISC4Constants.addrFp4CmdStat), equals(0));
        expect(readRegComb(MicroRISC4Constants.addrFp4Acc), equals(doubleToF16(8.5)));
        expect(readRegComb(MicroRISC4Constants.addrFp4Res), equals(doubleToF16(8.5)));

        // Issue second DOT_ACC: dot([-0.5,-1,0,0], [1,1,1,1]) = -1.5 -> ACC = 7.0 (0x4700)
        await writeReg(MicroRISC4Constants.addrFp4CmdStat, Fp4x4Accelerator.cmdDotAcc);
        await tick(); // Stage-2 completes
        expect(readRegComb(MicroRISC4Constants.addrFp4CmdStat), equals(0));
        expect(readRegComb(MicroRISC4Constants.addrFp4Acc), equals(doubleToF16(7.0)));

        // Back-to-back DOT_ACC every cycle (2 ops back-to-back: +144 +144 = 295.0)
        await writeReg(MicroRISC4Constants.addrFp4A, 0x7777);
        await writeReg(MicroRISC4Constants.addrFp4B, 0x7777);
        await writeReg(MicroRISC4Constants.addrFp4CmdStat, Fp4x4Accelerator.cmdDotAcc);
        await writeReg(MicroRISC4Constants.addrFp4CmdStat, Fp4x4Accelerator.cmdDotAcc);
        await tick();
        expect(readRegComb(MicroRISC4Constants.addrFp4Acc), equals(doubleToF16(295.0)));

        // RNE tie-to-even in DOT_ACC:
        //   1024.0 (0x6400, ulp=1.0) + 0.5 (half ulp) -> 1024.0 (even!)
        //   1025.0 (0x6401, ulp=1.0) + 0.5 (half ulp) -> 1026.0 (0x6402, even!)
        await writeReg(MicroRISC4Constants.addrFp4A, pack4(0x1, 0, 0, 0)); // 0.5
        await writeReg(MicroRISC4Constants.addrFp4B, pack4(0x2, 0, 0, 0)); // 1.0 -> dot=0.5
        await writeReg(MicroRISC4Constants.addrFp4Acc, 0x6400);
        await writeReg(MicroRISC4Constants.addrFp4CmdStat, Fp4x4Accelerator.cmdDotAcc);
        await tick();
        expect(readRegComb(MicroRISC4Constants.addrFp4Acc), equals(0x6400));

        await writeReg(MicroRISC4Constants.addrFp4Acc, 0x6401);
        await writeReg(MicroRISC4Constants.addrFp4CmdStat, Fp4x4Accelerator.cmdDotAcc);
        await tick();
        expect(readRegComb(MicroRISC4Constants.addrFp4Acc), equals(0x6402));

        // Exact cancellation in DOT_ACC: -0.5 + 0.5 = +0.0 (0x0000)
        await writeReg(MicroRISC4Constants.addrFp4Acc, 0xB800);
        await writeReg(MicroRISC4Constants.addrFp4CmdStat, Fp4x4Accelerator.cmdDotAcc);
        await tick();
        expect(readRegComb(MicroRISC4Constants.addrFp4Acc), equals(0x0000));

        // Subnormal seed preserved when adding +0.0: 0x0001 + 0.0 = 0x0001
        await writeReg(MicroRISC4Constants.addrFp4A, 0x0000);
        await writeReg(MicroRISC4Constants.addrFp4Acc, 0x0001);
        await writeReg(MicroRISC4Constants.addrFp4CmdStat, Fp4x4Accelerator.cmdDotAcc);
        await tick();
        expect(readRegComb(MicroRISC4Constants.addrFp4Acc), equals(0x0001));

        // Overflow to +Inf: 65504 (0x7BFF) + 144.0 -> +Inf (0x7C00)
        await writeReg(MicroRISC4Constants.addrFp4A, 0x7777);
        await writeReg(MicroRISC4Constants.addrFp4B, 0x7777);
        await writeReg(MicroRISC4Constants.addrFp4Acc, 0x7BFF);
        await writeReg(MicroRISC4Constants.addrFp4CmdStat, Fp4x4Accelerator.cmdDotAcc);
        await tick();
        expect(readRegComb(MicroRISC4Constants.addrFp4Acc), equals(0x7C00));

        // NaN propagation: qNaN + 144.0 -> qNaN (0x7E00)
        await writeReg(MicroRISC4Constants.addrFp4Acc, 0x7C01);
        await writeReg(MicroRISC4Constants.addrFp4CmdStat, Fp4x4Accelerator.cmdDotAcc);
        await tick();
        expect(readRegComb(MicroRISC4Constants.addrFp4Acc), equals(Fp4x4Accelerator.qNaN));
      } finally {
        await Simulator.endSimulation();
      }
    });

    test('CpuCore(enableFp4: true/false) CPU_CAPS.b11, MMIO program & clean SV',
        () async {
      // 1. Verify CPU_CAPS bit 11 reflects enableFp4 cleanly
      const cfgOff = CpuConfig(enableFp4: false);
      const cfgOn = CpuConfig(enableFp4: true);
      expect(cfgOff.cpuCapsWord & MicroRISC4Constants.capFp4, equals(0));
      expect(cfgOn.cpuCapsWord & MicroRISC4Constants.capFp4,
          equals(MicroRISC4Constants.capFp4));

      // 2. Verify SystemVerilog emission of standalone Fp4x4Accelerator has zero FPGA primitives
      final svMod = Fp4x4Accelerator(
        clk: Logic(name: 'clk'),
        rstN: Logic(name: 'rst_n'),
        portBAddr: Logic(name: 'a', width: 16),
        portBWdata: Logic(name: 'w', width: 16),
        portBWe: Logic(name: 'we'),
        portBEn: Logic(name: 'en'),
      );
      await svMod.build();
      final sv = svMod.dumpSystemVerilog();
      expect(sv, isNot(contains('EHXPLLL')));
      expect(sv, isNot(contains('ODDRX1F')));
      expect(sv, isNot(contains('ram_style')));
      expect(sv, isNot(contains('syn_useioff')));
      expect(sv, isNot(contains(r'$readmemh')));

      // 3. End-to-end ACT4 program driving MMIO 0x0038..0x003C on CpuCore (4-stage & 8-stage)
      final tmpDir = Directory.systemTemp.createTempSync('mr4_fp4_hw_test_');
      try {
        final srcFile = File('${tmpDir.path}/fp4_hw.a4');
        final asmFile = File('${tmpDir.path}/fp4_hw.asm');
        final hexFile = File('${tmpDir.path}/fp4_hw.hex');

        srcFile.writeAsStringSync('''
u16 cpu_caps  @ 0x001C;
u16 fp4_a     @ 0x0038;
u16 fp4_b     @ 0x0039;
u16 fp4_cmd   @ 0x003A;
u16 fp4_res   @ 0x003B;
u16 fp4_acc   @ 0x003C;

u16 out_cap   @ 0x0600;
u16 out_add   @ 0x0601;
u16 out_mul   @ 0x0602;
u16 out_dot   @ 0x0603;
u16 out_acc   @ 0x0604;
u16 out_q     @ 0x0605;
u16 out_f16   @ 0x0606;
u16 out_done  @ 0x0607;

void main(void) {
    out_cap = (cpu_caps >> 11) & 1;

    // A = [1.0(2), 1.5(3), 2.0(4), -3.0(D)] = 0xD432
    // B = [0.5(1), 2.0(4), -1.0(A), 1.5(3)] = 0x3A41
    fp4_a = 0xD432;
    fp4_b = 0x3A41;

    // ADD: [1.5(3), 3.5->4.0(6), 1.0(2), -1.5(B)] = 0xB263
    fp4_cmd = 0;
    out_add = fp4_res;

    // MUL: [0.5(1), 3.0(5), -2.0(C), -4.5->-4.0(E)] = 0xEC51
    fp4_cmd = 2;
    out_mul = fp4_res;

    // DOT: 0.5 + 3.0 - 2.0 - 4.5 = -3.0 = 0xC200
    fp4_cmd = 7;
    out_dot = fp4_res;

    // DOT_ACC: seed +10.0 (0x4900) + (-3.0) + (-3.0) = +4.0 (0x4400)
    fp4_acc = 0x4900;
    fp4_cmd = 8;
    while ((fp4_cmd & 1) != 0) {}
    fp4_cmd = 8;
    while ((fp4_cmd & 1) != 0) {}
    out_acc = fp4_acc;

    // F16_TO_FP4(-3.5 = 0xC300) -> -4.0 (0xE, tie-to-even)
    fp4_a = 0xC300;
    fp4_cmd = 9;
    out_q = fp4_res;

    // FP4_TO_F16(lane 3 of 0xD432 = 0xD = -3.0) -> 0xC200
    fp4_a = 0xD432;
    fp4_b = 3;
    fp4_cmd = 10;
    out_f16 = fp4_res;

    out_done = 0xCAFE;
    while (true) {}
}
''');

        final repoRoot = Directory.current.parent.parent.path;
        final cRes = Process.runSync('python3', [
          '$repoRoot/tools/act4c.py',
          '-I',
          '$repoRoot/lib',
          srcFile.path,
          '-o',
          asmFile.path,
        ]);
        expect(cRes.exitCode, equals(0), reason: 'act4c failed: ${cRes.stderr}');

        final aHexRes = Process.runSync('python3', [
          '$repoRoot/tools/mr4asm.py',
          '-I',
          '$repoRoot/lib',
          asmFile.path,
          '--hex',
          '-o',
          hexFile.path,
        ]);
        expect(aHexRes.exitCode, equals(0),
            reason: 'mr4asm hex failed: ${aHexRes.stderr}');

        for (final depth in [4, 8]) {
          await Simulator.reset();
          final clk = SimpleClockGenerator(10).clk;
          final rstN = Logic(name: 'rst_n');
          final cpu = CpuCore(
            clk: clk,
            rstN: rstN,
            config: CpuConfig(
              coreId: 0,
              enableCpuid: false,
              enableUart: true,
              enableFp4: true,
              pipelineDepth: depth,
              btbEntries: depth == 8 ? 16 : 0,
              trapTableBase: 0x0100,
              memWords: 65536,
            ),
            initHexFile: hexFile.path,
          );
          await cpu.build();
          rstN.put(0);
          Simulator.registerAction(22, () => rstN.put(1));
          Simulator.setMaxSimTime(25 + 4000 * 10);
          await Simulator.run();

          final hwVals = [for (var i = 0; i < 8; i++) cpu.ram.mem[0x0600 + i]];
          expect(
            hwVals,
            equals([1, 0xB263, 0xEC51, 0xC200, 0x4400, 0x000E, 0xC200, 0xCAFE]),
            reason: 'CpuCore(pipelineDepth=$depth, enableFp4=true) mismatch!',
          );
        }
      } finally {
        tmpDir.deleteSync(recursive: true);
      }
    });
  });
}
