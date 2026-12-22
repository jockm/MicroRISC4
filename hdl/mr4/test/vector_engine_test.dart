// ==============================================================================
// FILE: hdl/mr4/test/vector_engine_test.dart
// Comprehensive SRAM-Streaming VectorEngine Verification (Phase 5 Track R.3a)
//   - All 16 opcodes (0x0..0xF): fp4x4 & f16 ADD/SUB/MUL/MIN/MAX/SCALE/DOT/RELU,
//     F16_QUANT_FP4, FP4_DEQUANT_F16
//   - Adversarial DMA backpressure (random dmaGrant=0 pauses every few cycles)
//   - Strided gather/scatter (strideA, strideB, strideDst, and 0-stride broadcast)
//   - Exact IEEE-754 f16 RNE multiplier edge cases (subnormals, ties, Inf, NaN)
//   - Full CpuCore(enableVec: true, 4-stage & 8-stage) with concurrent SRAM R/W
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
import 'package:microrisc4_rohd/tdp_bram.dart';
import 'package:microrisc4_rohd/vector_engine.dart';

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

int doubleToF16(double x) {
  if (x.isNaN) return Fp4x4Accelerator.qNaN;
  final neg = x.isNegative;
  final signBit = neg ? 0x8000 : 0x0000;
  final ax = x.abs();
  if (ax == 0.0) return signBit;
  if (ax.isInfinite) return signBit | 0x7C00;
  final minNorm = pow(2.0, -14).toDouble();
  if (ax < minNorm) {
    final scaled = ax / pow(2.0, -24).toDouble();
    final fl = scaled.floor();
    final rem = scaled - fl;
    var mant = fl;
    if (rem > 0.5 || (rem == 0.5 && (fl & 1) == 1)) mant++;
    if (mant >= 1024) return signBit | 0x0400;
    return signBit | mant;
  }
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

int refF16Mul(int a, int b) {
  final da = f16ToDouble(a);
  final db = f16ToDouble(b);
  final p = da * db;
  if (p.isNaN) return Fp4x4Accelerator.qNaN;
  if (p == 0.0) {
    return (((a ^ b) & 0x8000) != 0) ? 0x8000 : 0x0000;
  }
  return doubleToF16(p);
}

int refF16Add(int a, int b) {
  final da = f16ToDouble(a);
  final db = f16ToDouble(b);
  final s = da + db;
  if (s.isNaN) return Fp4x4Accelerator.qNaN;
  if (s == 0.0) {
    final bothNegZero = (a == 0x8000) && (b == 0x8000);
    return bothNegZero ? 0x8000 : 0x0000;
  }
  return doubleToF16(s);
}

int pack4(int l0, int l1, int l2, int l3) =>
    (l0 & 0xF) | ((l1 & 0xF) << 4) | ((l2 & 0xF) << 8) | ((l3 & 0xF) << 12);

void main() {
  tearDown(() async {
    await Simulator.reset();
  });

  group('VectorEngine SRAM-Streaming DMA Hardware Tests', () {
    test('All 16 opcodes, strides, f16 RNE specials & random DMA backpressure',
        () async {
      final clk = SimpleClockGenerator(10).clk;
      final rstN = Logic(name: 'rst_n');
      final mmioAddr = Logic(name: 'mmio_addr', width: 16);
      final mmioWdata = Logic(name: 'mmio_wdata', width: 16);
      final mmioWe = Logic(name: 'mmio_we');
      final mmioEn = Logic(name: 'mmio_en');
      final dmaGrant = Logic(name: 'dma_grant');
      final dmaRdata = Logic(name: 'dma_rdata', width: 16);

      final vec = VectorEngine(
        clk: clk,
        rstN: rstN,
        portBAddr: mmioAddr,
        portBWdata: mmioWdata,
        portBWe: mmioWe,
        portBEn: mmioEn,
        dmaGrant: dmaGrant,
        dmaRdata: dmaRdata,
        memReadLatency: 2,
      );

      final bram = TdpBram(
        clk: clk,
        portAAddr: Const(0, width: 10),
        portAEn: Const(0),
        portBAddr: vec.dmaAddr.slice(9, 0),
        portBWdata: vec.dmaWdata,
        portBWe: vec.dmaWe,
        portBEn: vec.dmaEn,
        depth: 1024,
        dataWidth: 16,
      );
      dmaRdata <= bram.portBRdata;

      await vec.build();
      await bram.build();

      rstN.put(0);
      mmioAddr.put(0);
      mmioWdata.put(0);
      mmioWe.put(0);
      mmioEn.put(0);
      dmaGrant.put(1);

      final rng = Random(0x56454333);

      Future<void> tick({bool jitterGrant = false}) async {
        if (jitterGrant) {
          // Randomly deassert dmaGrant on ~25% of cycles to stress arbitration!
          dmaGrant.put(rng.nextInt(4) == 0 ? 0 : 1);
        } else {
          dmaGrant.put(1);
        }
        await clk.nextPosedge;
        await Simulator.postTick.first;
      }

      unawaited(Simulator.run());
      try {
        Future<void> writeReg(int a, int v) async {
          mmioEn.put(1);
          mmioWe.put(1);
          mmioAddr.put(a);
          mmioWdata.put(v & 0xFFFF);
          await tick();
          mmioEn.put(0);
          mmioWe.put(0);
        }

        int readRegComb(int a) {
          mmioEn.put(0);
          mmioWe.put(0);
          mmioAddr.put(a);
          expect(vec.match.value.toInt(), equals(1));
          return vec.rdata.value.toInt();
        }

        Future<void> runVec({
          required int cmd,
          required int dst,
          required int srcA,
          required int srcB,
          required int len,
          int stride = 0x0101,
          int dstStride = 1,
          bool clrAcc = false,
          int? seedAcc,
          bool jitter = true,
        }) async {
          await writeReg(MicroRISC4Constants.addrVecDst, dst);
          await writeReg(MicroRISC4Constants.addrVecSrcA, srcA);
          await writeReg(MicroRISC4Constants.addrVecSrcB, srcB);
          await writeReg(MicroRISC4Constants.addrVecLen, len);
          await writeReg(MicroRISC4Constants.addrVecStride, stride);
          await writeReg(MicroRISC4Constants.addrVecDstStride, dstStride);
          if (seedAcc != null) {
            await writeReg(MicroRISC4Constants.addrVecAcc, seedAcc);
          }
          await writeReg(
              MicroRISC4Constants.addrVecCmdStat, (clrAcc ? 0x8000 : 0) | cmd);
          var guard = 0;
          while ((readRegComb(MicroRISC4Constants.addrVecCmdStat) & 1) != 0) {
            await tick(jitterGrant: jitter);
            guard++;
            expect(guard, lessThan(2000),
                reason: 'VectorEngine timed out on cmd=$cmd');
          }
          dmaGrant.put(1);
        }

        // Reset pulse
        await tick();
        await tick();
        rstN.put(1);
        await tick();

        // Check reset defaults
        expect(readRegComb(MicroRISC4Constants.addrVecStride), equals(0x0101));
        expect(readRegComb(MicroRISC4Constants.addrVecDstStride), equals(0x0001));

        // Zero-length no-op + clr_acc test
        await writeReg(MicroRISC4Constants.addrVecAcc, 0x3C00);
        await runVec(
            cmd: VectorEngine.cmdFp4Dot,
            dst: 0,
            srcA: 0,
            srcB: 0,
            len: 0,
            clrAcc: true);
        expect(readRegComb(MicroRISC4Constants.addrVecAcc), equals(0x0000));

        // Seed BRAM with fp4x4 test vectors:
        //   A @ 0x0100: [0xD432, 0x7777, 0x9A51, 0xE208]
        //   B @ 0x0110: [0x3A41, 0x2222, 0x1111, 0x6421]
        final fp4A = [0xD432, 0x7777, 0x9A51, 0xE208];
        final fp4B = [0x3A41, 0x2222, 0x1111, 0x6421];
        for (var i = 0; i < 4; i++) {
          bram.mem[0x100 + i] = fp4A[i];
          bram.mem[0x110 + i] = fp4B[i];
        }

        // 1. VEC_FP4_ADD / SUB / MUL / MIN / MAX / SCALE / RELU
        await runVec(
            cmd: VectorEngine.cmdFp4Add,
            dst: 0x120,
            srcA: 0x100,
            srcB: 0x110,
            len: 4);
        expect(bram.mem[0x120], equals(0xB263)); // [1+0.5, 1.5+2, 2-1, -3+1.5]
        expect(bram.mem[0x121], equals(0x7777)); // 6+1 -> sat 6

        await runVec(
            cmd: VectorEngine.cmdFp4Sub,
            dst: 0x120,
            srcA: 0x100,
            srcB: 0x110,
            len: 4);
        expect(bram.mem[0x120], equals(0xE591)); // [0.5, -0.5, 3.0, -4.0]
        expect(bram.mem[0x121], equals(0x6666)); // 6-1 = 5 -> RNE tie 4.0 (0x6)

        await runVec(
            cmd: VectorEngine.cmdFp4Mul,
            dst: 0x120,
            srcA: 0x100,
            srcB: 0x110,
            len: 4);
        expect(bram.mem[0x120], equals(0xEC51));
        expect(bram.mem[0x121], equals(0x7777)); // 6*1 = 6

        await runVec(
            cmd: VectorEngine.cmdFp4Min,
            dst: 0x120,
            srcA: 0x100,
            srcB: 0x110,
            len: 4);
        expect(bram.mem[0x120], equals(0xDA31));

        await runVec(
            cmd: VectorEngine.cmdFp4Max,
            dst: 0x120,
            srcA: 0x100,
            srcB: 0x110,
            len: 4);
        expect(bram.mem[0x120], equals(0x3442));

        // SCALE by 0.5 in all 4 lanes (0x1111)
        await runVec(
            cmd: VectorEngine.cmdFp4Scale,
            dst: 0x120,
            srcA: 0x100,
            srcB: 0x1111,
            len: 2);
        // 0xD432 * 0.5 = [-1.5(B), 1.0(2), 0.75->1.0(2), 0.5(1)] = 0xB221
        expect(bram.mem[0x120], equals(0xB221));
        expect(bram.mem[0x121], equals(0x5555)); // 6 * 0.5 = 3.0 (0x5)

        // RELU: negatives -> +0.0 (0x0), positives preserved!
        await runVec(
            cmd: VectorEngine.cmdFp4Relu,
            dst: 0x120,
            srcA: 0x100,
            srcB: 0,
            len: 4);
        expect(bram.mem[0x120], equals(0x0432));
        expect(bram.mem[0x122], equals(0x0051));
        expect(bram.mem[0x123], equals(0x0200)); // -0.0 -> +0.0!

        // 2. VEC_FP4_DOT with bias seed + clr_acc test
        // Word 0: dot(0xD432, 0x3A41) = -3.0
        // Word 1: dot(0x7777, 0x2222) = +24.0
        // Seed +10.0 -> 10.0 - 3.0 + 24.0 = +31.0 (0x4FC0)
        await runVec(
            cmd: VectorEngine.cmdFp4Dot,
            dst: 0,
            srcA: 0x100,
            srcB: 0x110,
            len: 2,
            seedAcc: doubleToF16(10.0));
        expect(readRegComb(MicroRISC4Constants.addrVecAcc),
            equals(doubleToF16(31.0)));

        // Same with clr_acc=1 -> -3.0 + 24.0 = +21.0
        await runVec(
            cmd: VectorEngine.cmdFp4Dot,
            dst: 0,
            srcA: 0x100,
            srcB: 0x110,
            len: 2,
            clrAcc: true);
        expect(readRegComb(MicroRISC4Constants.addrVecAcc),
            equals(doubleToF16(21.0)));

        // 3. IEEE-754 f16 streaming ops + edge cases (subnormals, ties, Inf, NaN)
        final f16A = [
          0x3E00, //  1.5
          0xC080, // -2.25
          0x0001, // smallest subnormal (2^-24)
          0x03FF, // largest subnormal
          0x7BFF, // max finite 65504
          0x0000, // +0.0
          0x8000, // -0.0
          0x3C01, // 1.0 + 1 ulp
        ];
        final f16B = [
          0x4080, //  2.25
          0x3E00, //  1.5
          0x4000, //  2.0 -> subnormal * 2 = 0x0002
          0x3C01, //  1.0+1ulp -> rounds up to 0x0400 (smallest normal!)
          0x4000, //  2.0 -> overflow to +Inf (0x7C00)
          0x7C00, // +Inf -> 0*Inf = qNaN (0x7E00)
          0x3C00, //  1.0 -> -0 * 1 = -0.0 (0x8000)
          0x3C01, //  (1+2^-10)^2 = 1 + 2^-9 + 2^-20 -> RNE 0x3C02
        ];
        for (var i = 0; i < 8; i++) {
          bram.mem[0x200 + i] = f16A[i];
          bram.mem[0x210 + i] = f16B[i];
        }

        await runVec(
            cmd: VectorEngine.cmdF16Add,
            dst: 0x220,
            srcA: 0x200,
            srcB: 0x210,
            len: 8);
        for (var i = 0; i < 8; i++) {
          expect(bram.mem[0x220 + i], equals(refF16Add(f16A[i], f16B[i])),
              reason: 'VEC_F16_ADD mismatch at i=$i');
        }

        await runVec(
            cmd: VectorEngine.cmdF16Sub,
            dst: 0x220,
            srcA: 0x200,
            srcB: 0x210,
            len: 8);
        for (var i = 0; i < 8; i++) {
          expect(
              bram.mem[0x220 + i], equals(refF16Add(f16A[i], f16B[i] ^ 0x8000)),
              reason: 'VEC_F16_SUB mismatch at i=$i');
        }

        await runVec(
            cmd: VectorEngine.cmdF16Mul,
            dst: 0x220,
            srcA: 0x200,
            srcB: 0x210,
            len: 8);
        for (var i = 0; i < 8; i++) {
          expect(bram.mem[0x220 + i], equals(refF16Mul(f16A[i], f16B[i])),
              reason: 'VEC_F16_MUL mismatch at i=$i');
        }

        await runVec(
            cmd: VectorEngine.cmdF16Scale,
            dst: 0x220,
            srcA: 0x200,
            srcB: 0x4000, // * 2.0
            len: 4);
        for (var i = 0; i < 4; i++) {
          expect(bram.mem[0x220 + i], equals(refF16Mul(f16A[i], 0x4000)));
        }

        await runVec(
            cmd: VectorEngine.cmdF16Relu,
            dst: 0x220,
            srcA: 0x200,
            srcB: 0,
            len: 7);
        expect(bram.mem[0x220], equals(0x3E00));
        expect(bram.mem[0x221], equals(0x0000)); // -2.25 -> +0.0
        expect(bram.mem[0x226], equals(0x0000)); // -0.0 -> +0.0

        // VEC_F16_DOT on 4 finite elements: [1.5, -2.25, 2.0, -1.0] . [2.25, 1.5, 3.0, -4.0]
        // = 3.375 - 3.375 + 6.0 + 4.0 = 10.0 (+ seed 0.5 = 10.5)
        final dA = [0x3E00, 0xC080, 0x4000, 0xBC00];
        final dB = [0x4080, 0x3E00, 0x4200, 0xC400];
        for (var i = 0; i < 4; i++) {
          bram.mem[0x240 + i] = dA[i];
          bram.mem[0x250 + i] = dB[i];
        }
        await runVec(
            cmd: VectorEngine.cmdF16Dot,
            dst: 0,
            srcA: 0x240,
            srcB: 0x250,
            len: 4,
            seedAcc: doubleToF16(0.5));
        expect(readRegComb(MicroRISC4Constants.addrVecAcc),
            equals(doubleToF16(10.5)));

        // 4. VEC_F16_QUANT_FP4 & VEC_FP4_DEQUANT_F16 round-trip
        final qIn = [
          0x4400, 0xB800, 0x3E00, 0xC600, // +4.0(6), -0.5(9), +1.5(3), -6.0(F) -> 0xF396
          0x3400, 0x3A00, 0xC300, 0x7C00, // 0.25->0, 0.75->1.0(2), -3.5->-4.0(E), +Inf->6.0(7) -> 0x7E20
        ];
        for (var i = 0; i < 8; i++) {
          bram.mem[0x260 + i] = qIn[i];
        }
        await runVec(
            cmd: VectorEngine.cmdF16Quant,
            dst: 0x270,
            srcA: 0x260,
            srcB: 0,
            len: 2);
        expect(bram.mem[0x270], equals(0xF396));
        expect(bram.mem[0x271], equals(0x7E20));

        await runVec(
            cmd: VectorEngine.cmdFp4Dequant,
            dst: 0x280,
            srcA: 0x270,
            srcB: 0,
            len: 2);
        expect(
          [for (var i = 0; i < 8; i++) bram.mem[0x280 + i]],
          equals([
            0x4400, 0xB800, 0x3E00, 0xC600,
            0x0000, 0x3C00, 0xC400, 0x4600,
          ]),
        );

        // 5. Strided matrix column-gather & scattered write (Track R.4 foundation!)
        // 4x2 f16 matrix M @ 0x300 (row-major): col 1 is at 0x301, 0x303, 0x305, 0x307 (strideA=2)
        // Broadcast single bias 1.0 @ 0x310 (strideB=0!), write every 3rd word @ 0x320 (dstStride=3)
        bram.mem[0x301] = doubleToF16(1.0);
        bram.mem[0x303] = doubleToF16(2.0);
        bram.mem[0x305] = doubleToF16(3.0);
        bram.mem[0x307] = doubleToF16(4.0);
        bram.mem[0x310] = doubleToF16(1.0);
        await runVec(
          cmd: VectorEngine.cmdF16Add,
          dst: 0x320,
          srcA: 0x301,
          srcB: 0x310,
          len: 4,
          stride: 0x0002, // strideB=0 (broadcast!), strideA=2 (column gather!)
          dstStride: 3,
        );
        expect(bram.mem[0x320], equals(doubleToF16(2.0)));
        expect(bram.mem[0x323], equals(doubleToF16(3.0)));
        expect(bram.mem[0x326], equals(doubleToF16(4.0)));
        expect(bram.mem[0x329], equals(doubleToF16(5.0)));
      } finally {
        await Simulator.endSimulation();
      }
    });

    test('CpuCore(enableVec: true, 4-stage & 8-stage) concurrent SRAM + clean SV',
        () async {
      // 1. CPU_CAPS.b12 verification
      const cfgOff = CpuConfig(enableVec: false);
      const cfgOn = CpuConfig(enableVec: true);
      expect(cfgOff.cpuCapsWord & MicroRISC4Constants.capVec, equals(0));
      expect(cfgOn.cpuCapsWord & MicroRISC4Constants.capVec,
          equals(MicroRISC4Constants.capVec));

      // 2. Clean SystemVerilog (zero FPGA primitives)
      final svMod = VectorEngine(
        clk: Logic(name: 'clk'),
        rstN: Logic(name: 'rst_n'),
        portBAddr: Logic(name: 'a', width: 16),
        portBWdata: Logic(name: 'w', width: 16),
        portBWe: Logic(name: 'we'),
        portBEn: Logic(name: 'en'),
        dmaGrant: Logic(name: 'g'),
        dmaRdata: Logic(name: 'rd', width: 16),
      );
      await svMod.build();
      final sv = svMod.dumpSystemVerilog();
      expect(sv, isNot(contains('EHXPLLL')));
      expect(sv, isNot(contains('ODDRX1F')));
      expect(sv, isNot(contains('ram_style')));
      expect(sv, isNot(contains('syn_useioff')));
      expect(sv, isNot(contains(r'$readmemh')));

      // 3. Live compiled ACT4 program on 4-stage & 8-stage CpuCore(enableVec: true)
      //    including CONCURRENT CPU SRAM reads/writes while VectorEngine is busy!
      final tmpDir = Directory.systemTemp.createTempSync('mr4_vec_hw_test_');
      try {
        final srcFile = File('${tmpDir.path}/vec_hw.a4');
        final asmFile = File('${tmpDir.path}/vec_hw.asm');
        final hexFile = File('${tmpDir.path}/vec_hw.hex');

        srcFile.writeAsStringSync('''
u16 cpu_caps       @ 0x001C;
u16 vec_dst        @ 0x0040;
u16 vec_src_a      @ 0x0041;
u16 vec_src_b      @ 0x0042;
u16 vec_len        @ 0x0043;
u16 vec_cmd        @ 0x0044;
u16 vec_acc        @ 0x0045;
u16 vec_stride     @ 0x0046;
u16 vec_dst_stride @ 0x0047;

fp4x4 va[4] = {
    fp4x4(1.0, 1.5, 2.0, -3.0),
    fp4x4(6.0, 6.0, 6.0,  6.0),
    fp4x4(0.5, 1.0, 1.5,  2.0),
    fp4x4(-1.0, 2.0, -3.0, 4.0)
};
fp4x4 vb[4] = {
    fp4x4(0.5, 2.0, -1.0, 1.5),
    fp4x4(1.0, 1.0,  1.0, 1.0),
    fp4x4(2.0, 2.0,  2.0, 2.0),
    fp4x4(1.0, 1.0,  1.0, 1.0)
};
fp4x4 vdst[4];
f16   f16_buf[8];
u16   cpu_scratch[4];

u16 out_cap   @ 0x7E00;
u16 out_add0  @ 0x7E01;
u16 out_dot   @ 0x7E02;
u16 out_deq3  @ 0x7E03;
u16 out_fdot  @ 0x7E04;
u16 out_conc  @ 0x7E05;
u16 out_done  @ 0x7E07;

void main(void) {
    u16 sum = 0;
    u16 k = 0;

    out_cap = (cpu_caps >> 12) & 1;

    // 1. VEC_FP4_ADD (len=4) WITH CONCURRENT CPU SRAM R/W while DMA streams!
    vec_dst = &vdst[0];
    vec_src_a = &va[0];
    vec_src_b = &vb[0];
    vec_len = 4;
    vec_cmd = 0; // VEC_FP4_ADD

    // Hammer Port B SRAM from the CPU while VectorEngine is actively streaming!
    k = 0;
    while (k < 4) {
        cpu_scratch[k] = (k << 3) + (k << 1) + k + 11;
        sum += cpu_scratch[k];
        k++;
    }
    while ((vec_cmd & 1) != 0) {}
    out_add0 = fp4x4_bits(vdst[0]); // 0xB263
    out_conc = sum;                 // 11+22+33+44 = 110

    // 2. VEC_FP4_DOT (len=4, clr_acc=1):
    //    w0=-3.0, w1=+24.0, w2=+10.0, w3=+2.0 -> total = +33.0 (0x5020)
    vec_cmd = 0x8006; // clr_acc | VEC_FP4_DOT
    while ((vec_cmd & 1) != 0) {}
    out_dot = vec_acc;

    // 3. VEC_FP4_DEQUANT_F16 on va[0..1] (2 words -> 8 f16 words in f16_buf)
    vec_dst = &f16_buf[0];
    vec_src_a = &va[0];
    vec_len = 2;
    vec_cmd = 15; // VEC_FP4_DEQUANT_F16
    while ((vec_cmd & 1) != 0) {}
    out_deq3 = f16_bits(f16_buf[3]); // -3.0 = 0xC200

    // 4. VEC_F16_DOT of f16_buf[0..3] with itself:
    //    1^2 + 1.5^2 + 2^2 + (-3)^2 = 1 + 2.25 + 4 + 9 = 16.25 (0x4C10)
    vec_src_a = &f16_buf[0];
    vec_src_b = &f16_buf[0];
    vec_len = 4;
    vec_cmd = 0x800C; // clr_acc | VEC_F16_DOT
    while ((vec_cmd & 1) != 0) {}
    out_fdot = vec_acc;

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
              enableVec: true,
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
          clk.posedge.listen((_) {
            if (cpu.ram.mem[0x7E07] == 0xCAFE) {
              unawaited(Simulator.endSimulation());
            }
          });
          Simulator.setMaxSimTime(25 + 2500 * 10);
          await Simulator.run();

          final hwVals = [for (var i = 0; i < 8; i++) cpu.ram.mem[0x7E00 + i]];
          expect(
            hwVals,
            equals([1, 0xB263, 0x5020, 0xC200, 0x4C10, 110, 0, 0xCAFE]),
            reason: 'CpuCore(pipelineDepth=$depth, enableVec=true) mismatch!',
          );
        }
      } finally {
        tmpDir.deleteSync(recursive: true);
      }
    });
  });
}
