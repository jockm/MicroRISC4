// ==============================================================================
// FILE: hdl/mr4/test/fpu16_accelerator_test.dart
// Comprehensive IEEE-754 Binary16 (fp16) Fpu16Accelerator Verification (Track G.3)
//   - All 14 opcodes (FADD/FSUB/FMUL/FDIV/FSQRT/ITOF/UTOF/FTOI/FTOU/FCMP/FABS/FNEG/FMIN/FMAX)
//   - Subnormals, RNE tie-to-even, signed zero, Inf, qNaN/sNaN, all 5 sticky flags
//   - CpuCore integration (CPU_CAPS.b4 = 0 when disabled, 1 when enabled)
//   - End-to-end ACT4 lib/fp16.a4 program running on both CpuCore and mr4sim.py!
// ==============================================================================

import 'dart:async';
import 'dart:io';
import 'package:test/test.dart';
import 'package:rohd/rohd.dart';
import 'package:microrisc4_rohd/constants.dart';
import 'package:microrisc4_rohd/cpu_config.dart';
import 'package:microrisc4_rohd/cpu_core.dart';
import 'package:microrisc4_rohd/fpu16_accelerator.dart';

void main() {
  tearDown(() async {
    await Simulator.reset();
  });

  group('Fpu16Accelerator IEEE-754 Binary16 Hardware Tests', () {
    test('Verifies all 14 opcodes, subnormals, RNE rounding, specials, and sticky flags', () async {
      final clk = SimpleClockGenerator(10).clk;
      final rstN = Logic(name: 'rst_n');
      final addr = Logic(name: 'port_b_addr', width: 16);
      final wdata = Logic(name: 'port_b_wdata', width: 16);
      final we = Logic(name: 'port_b_we');
      final en = Logic(name: 'port_b_en');

      final fpu = Fpu16Accelerator(
        clk: clk,
        rstN: rstN,
        portBAddr: addr,
        portBWdata: wdata,
        portBWe: we,
        portBEn: en,
      );

      await fpu.build();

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

      Future<int> readReg(int a) async {
        en.put(0);
        we.put(0);
        addr.put(a);
        await tick();
        expect(fpu.match.value.toInt(), equals(1));
        return fpu.rdata.value.toInt();
      }

      /// Runs op with flag clear bit (b15=1) so returned flags are exact for this op.
      Future<(int res, int flags)> runOp(int a, int b, int cmd) async {
        await writeReg(0x0030, a);
        await writeReg(0x0031, b);
        await writeReg(0x0032, 0x8000 | (cmd & 0xF));

        var polls = 0;
        var stat = 0;
        while (polls < 60) {
          stat = await readReg(0x0032);
          if ((stat & 1) == 0) break;
          polls++;
        }
        expect(stat & 1, equals(0), reason: 'Fpu16Accelerator timed out on cmd=$cmd');

        final res = await readReg(0x0033);
        final flags = await readReg(0x0034);
        expect((stat >> 1) & 0x1F, equals(flags));
        return (res, flags);
      }

      // Reset pulse
      await tick();
      await tick();
      rstN.put(1);
      await tick();

      // Verify non-matching address deasserts match
      addr.put(0x0035);
      await tick();
      expect(fpu.match.value.toInt(), equals(0));

      // --- FADD / FSUB ---
      // 1.5 (0x3E00) + 2.25 (0x4080) = 3.75 (0x4380), exact
      expect(await runOp(0x3E00, 0x4080, Fpu16Accelerator.cmdFadd), equals((0x4380, 0)));
      // 1.5 - 2.25 = -0.75 (0xBA00), exact
      expect(await runOp(0x3E00, 0x4080, Fpu16Accelerator.cmdFsub), equals((0xBA00, 0)));
      // Exact cancellation: 3.5 - 3.5 = +0.0 (0x0000)
      expect(await runOp(0x4300, 0x4300, Fpu16Accelerator.cmdFsub), equals((0x0000, 0)));
      // Signed zeros: (-0) + (-0) = -0; (+0) + (-0) = +0
      expect(await runOp(0x8000, 0x8000, Fpu16Accelerator.cmdFadd), equals((0x8000, 0)));
      expect(await runOp(0x0000, 0x8000, Fpu16Accelerator.cmdFadd), equals((0x0000, 0)));
      // Subnormal addition & graduation to normal: 0x03FF + 0x0001 = 0x0400 (exact!)
      expect(await runOp(0x03FF, 0x0001, Fpu16Accelerator.cmdFadd), equals((0x0400, 0)));
      // RNE tie-to-even: 1.0 (0x3C00) + 0.5 ulp (2^-11 = 0x1000) -> 0x3C00 (even) + NX
      expect(await runOp(0x3C00, 0x1000, Fpu16Accelerator.cmdFadd),
          equals((0x3C00, Fpu16Accelerator.flagNx)));
      // 1.0+1ulp (0x3C01) + 0.5 ulp (0x1000) -> 0x3C02 (rounds up to even) + NX
      expect(await runOp(0x3C01, 0x1000, Fpu16Accelerator.cmdFadd),
          equals((0x3C02, Fpu16Accelerator.flagNx)));
      // Overflow: max finite 65504 (0x7BFF) + 32 (0x5000) -> +Inf (0x7C00) + OF|NX
      expect(await runOp(0x7BFF, 0x5000, Fpu16Accelerator.cmdFadd),
          equals((0x7C00, Fpu16Accelerator.flagOf | Fpu16Accelerator.flagNx)));
      // +Inf + (-Inf) -> qNaN + NV
      expect(await runOp(0x7C00, 0xFC00, Fpu16Accelerator.cmdFadd),
          equals((0x7E00, Fpu16Accelerator.flagNv)));

      // --- FMUL ---
      // 3.0 (0x4200) * 4.5 (0x4480) = 13.5 (0x4AC0), exact
      expect(await runOp(0x4200, 0x4480, Fpu16Accelerator.cmdFmul), equals((0x4AC0, 0)));
      // -2.5 (0xC100) * 1.5 (0x3E00) = -3.75 (0xC380)
      expect(await runOp(0xC100, 0x3E00, Fpu16Accelerator.cmdFmul), equals((0xC380, 0)));
      // Subnormal * 2.0: 0x0001 * 0x4000 = 0x0002 (exact!)
      expect(await runOp(0x0001, 0x4000, Fpu16Accelerator.cmdFmul), equals((0x0002, 0)));
      // Normal * subnormal: 0x0400 * 0x3800 (0.5) = 0x0200 (exact subnormal, NO UF!)
      expect(await runOp(0x0400, 0x3800, Fpu16Accelerator.cmdFmul), equals((0x0200, 0)));
      // Deep underflow: 0x0001 * 0x0001 -> +0.0 + UF|NX
      expect(await runOp(0x0001, 0x0001, Fpu16Accelerator.cmdFmul),
          equals((0x0000, Fpu16Accelerator.flagUf | Fpu16Accelerator.flagNx)));
      // Inf * 0 -> qNaN + NV
      expect(await runOp(0x7C00, 0x0000, Fpu16Accelerator.cmdFmul),
          equals((0x7E00, Fpu16Accelerator.flagNv)));
      // 3.140625 (0x4248) * 100.0 (0x5640) = 314.0625 -> nearest fp16 is 314.0 (0x5CE8) + NX
      expect(await runOp(0x4248, 0x5640, Fpu16Accelerator.cmdFmul),
          equals((0x5CE8, Fpu16Accelerator.flagNx)));

      // --- FDIV ---
      // 7.0 (0x4700) / 2.0 (0x4000) = 3.5 (0x4300), exact
      expect(await runOp(0x4700, 0x4000, Fpu16Accelerator.cmdFdiv), equals((0x4300, 0)));
      // 1.0 (0x3C00) / 3.0 (0x4200) = 0.33325195... (0x3555) + NX
      expect(await runOp(0x3C00, 0x4200, Fpu16Accelerator.cmdFdiv),
          equals((0x3555, Fpu16Accelerator.flagNx)));
      // Subnormal div: 0x0004 / 0x0002 = 2.0 (0x4000), exact!
      expect(await runOp(0x0004, 0x0002, Fpu16Accelerator.cmdFdiv), equals((0x4000, 0)));
      // Divide by zero: -5.0 (0xC500) / +0.0 -> -Inf (0xFC00) + DZ
      expect(await runOp(0xC500, 0x0000, Fpu16Accelerator.cmdFdiv),
          equals((0xFC00, Fpu16Accelerator.flagDz)));
      // 0 / 0 -> qNaN + NV
      expect(await runOp(0x0000, 0x0000, Fpu16Accelerator.cmdFdiv),
          equals((0x7E00, Fpu16Accelerator.flagNv)));

      // --- FSQRT ---
      // sqrt(4.0 = 0x4400) = 2.0 (0x4000), exact
      expect(await runOp(0x4400, 0, Fpu16Accelerator.cmdFsqrt), equals((0x4000, 0)));
      // sqrt(25.0 = 0x4E40) = 5.0 (0x4500), exact
      expect(await runOp(0x4E40, 0, Fpu16Accelerator.cmdFsqrt), equals((0x4500, 0)));
      // sqrt(2.0 = 0x4000) = 1.4140625 (0x3DA8) + NX
      expect(await runOp(0x4000, 0, Fpu16Accelerator.cmdFsqrt),
          equals((0x3DA8, Fpu16Accelerator.flagNx)));
      // sqrt(smallest subnormal 2^-24 = 0x0001) = 2^-12 (0x0C00), exact!
      expect(await runOp(0x0001, 0, Fpu16Accelerator.cmdFsqrt), equals((0x0C00, 0)));
      // sqrt(-0.0) = -0.0; sqrt(-1.0) = qNaN + NV
      expect(await runOp(0x8000, 0, Fpu16Accelerator.cmdFsqrt), equals((0x8000, 0)));
      expect(await runOp(0xBC00, 0, Fpu16Accelerator.cmdFsqrt),
          equals((0x7E00, Fpu16Accelerator.flagNv)));

      // --- ITOF / UTOF ---
      expect(await runOp(0, 0, Fpu16Accelerator.cmdItof), equals((0x0000, 0)));
      expect(await runOp(1, 0, Fpu16Accelerator.cmdItof), equals((0x3C00, 0)));
      expect(await runOp(0xFFFD, 0, Fpu16Accelerator.cmdItof), equals((0xC200, 0))); // -3 -> -3.0
      expect(await runOp(0x8000, 0, Fpu16Accelerator.cmdItof), equals((0xF800, 0))); // -32768 -> -32768.0
      expect(await runOp(65504, 0, Fpu16Accelerator.cmdUtof), equals((0x7BFF, 0))); // exact max finite
      expect(await runOp(65519, 0, Fpu16Accelerator.cmdUtof),
          equals((0x7BFF, Fpu16Accelerator.flagNx))); // rounds down to 65504
      expect(await runOp(65520, 0, Fpu16Accelerator.cmdUtof),
          equals((0x7C00, Fpu16Accelerator.flagOf | Fpu16Accelerator.flagNx))); // tie-to-even -> +Inf!

      // --- FTOI / FTOU ---
      expect(await runOp(0x4380, 0, Fpu16Accelerator.cmdFtoi),
          equals((3, Fpu16Accelerator.flagNx))); // 3.75 -> 3 + NX
      expect(await runOp(0xC380, 0, Fpu16Accelerator.cmdFtoi),
          equals((0xFFFD, Fpu16Accelerator.flagNx))); // -3.75 -> -3 + NX
      expect(await runOp(0xF800, 0, Fpu16Accelerator.cmdFtoi), equals((0x8000, 0))); // -32768.0 exact
      expect(await runOp(0x7BFF, 0, Fpu16Accelerator.cmdFtoi),
          equals((0x7FFF, Fpu16Accelerator.flagNv))); // 65504 saturates int16 + NV
      expect(await runOp(0x7BFF, 0, Fpu16Accelerator.cmdFtou), equals((65504, 0))); // exact uint16
      expect(await runOp(0xBC00, 0, Fpu16Accelerator.cmdFtou),
          equals((0, Fpu16Accelerator.flagNv))); // -1.0 -> 0 + NV
      expect(await runOp(0xB800, 0, Fpu16Accelerator.cmdFtou),
          equals((0, Fpu16Accelerator.flagNx))); // -0.5 truncs to 0 + NX (valid!)

      // --- 1-Cycle Ops: FCMP / FABS / FNEG / FMIN / FMAX ---
      expect(await runOp(0x0000, 0x8000, Fpu16Accelerator.cmdFcmp), equals((0x0002, 0))); // +0 == -0
      expect(await runOp(0xBC00, 0x3C00, Fpu16Accelerator.cmdFcmp), equals((0x0001, 0))); // -1 < +1
      expect(await runOp(0x4000, 0x3C00, Fpu16Accelerator.cmdFcmp), equals((0x0004, 0))); // 2 > 1
      expect(await runOp(0x7E00, 0x3C00, Fpu16Accelerator.cmdFcmp), equals((0x0008, 0))); // NaN unordered
      expect(await runOp(0xC200, 0, Fpu16Accelerator.cmdFabs), equals((0x4200, 0))); // |-3| = 3
      expect(await runOp(0x4200, 0, Fpu16Accelerator.cmdFneg), equals((0xC200, 0))); // -(3) = -3
      expect(await runOp(0x0000, 0x8000, Fpu16Accelerator.cmdFmin), equals((0x8000, 0))); // min(+0,-0)=-0
      expect(await runOp(0x0000, 0x8000, Fpu16Accelerator.cmdFmax), equals((0x0000, 0))); // max(+0,-0)=+0
      expect(await runOp(0x7E00, 0x4200, Fpu16Accelerator.cmdFmin), equals((0x4200, 0))); // minNum(NaN,3)=3
      expect(await runOp(0x4200, 0x7E00, Fpu16Accelerator.cmdFmax), equals((0x4200, 0))); // maxNum(3,NaN)=3
      } finally {
        await Simulator.endSimulation();
      }
    });

    test('End-to-end ACT4 lib/fp16.a4 program on CpuCore (enableFpu=true) matches mr4sim --enable-fpu', () async {
      // Verify OFF by default in CpuConfig!
      expect(const CpuConfig().enableFpu, isFalse);
      expect(const CpuConfig().cpuCapsWord & MicroRISC4Constants.capFpu, equals(0));
      expect(const CpuConfig(enableFpu: true).cpuCapsWord & MicroRISC4Constants.capFpu,
          equals(MicroRISC4Constants.capFpu));

      final tmpDir = Directory.systemTemp.createTempSync('mr4_fp16_test_');
      try {
        final srcFile = File('${tmpDir.path}/fp16_demo.a4');
        final asmFile = File('${tmpDir.path}/fp16_demo.asm');
        final hexFile = File('${tmpDir.path}/fp16_demo.hex');
        final binFile = File('${tmpDir.path}/fp16_demo.bin');

        // ACT4 program exercising lib/fp16.a4:
        //   out[0] = fp16_present()                 -> 1
        //   out[1] = sqrt(3^2 + 4^2)                -> 5.0 (0x4500)
        //   out[2] = fp16_to_int(out[1])            -> 5
        //   out[3] = fp16_div(1.0, 3.0)             -> 0x3555 (0.33325...)
        //   out[4] = fp16_to_int(fp16_mul(PI, 100)) -> 314
        //   out[5] = fp16_lt(-1.0, 2.0)             -> 1
        //   out[6] = fp16_flags()                   -> NX (1)
        srcFile.writeAsStringSync('''
import "fp16.a4";

u16 out_present @ 0x0600;
u16 out_hyp     @ 0x0601;
u16 out_hyp_i   @ 0x0602;
u16 out_third   @ 0x0603;
u16 out_pi100   @ 0x0604;
u16 out_lt      @ 0x0605;
u16 out_flags   @ 0x0606;
u16 out_done    @ 0x0607;

void main(void) {
    u16 a;
    u16 b;
    u16 c;
    fp16_clear_flags();
    out_present = fp16_present();
    a = fp16_from_int(3);
    b = fp16_from_int(4);
    c = fp16_sqrt(fp16_add(fp16_mul(a, a), fp16_mul(b, b)));
    out_hyp = c;
    out_hyp_i = fp16_to_int(c);
    out_third = fp16_div(FP16_ONE, a);
    out_pi100 = fp16_to_int(fp16_mul(FP16_PI, fp16_from_int(100)));
    out_lt = fp16_lt(FP16_NEG_ONE, FP16_TWO);
    out_flags = fp16_flags();
    out_done = 0xCAFE;
    while (true) {
    }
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
        expect(aHexRes.exitCode, equals(0), reason: 'mr4asm hex failed: ${aHexRes.stderr}');

        final aBinRes = Process.runSync('python3', [
          '$repoRoot/tools/mr4asm.py',
          '-I',
          '$repoRoot/lib',
          asmFile.path,
          '-o',
          binFile.path,
        ]);
        expect(aBinRes.exitCode, equals(0), reason: 'mr4asm bin failed: ${aBinRes.stderr}');

        // 1. Run on Python simulator `mr4sim.py --enable-fpu`
        final simCheck = Process.runSync('python3', [
          '-c',
          '''
import sys
sys.path.insert(0, "$repoRoot/tools")
import mr4sim
s = mr4sim.MicroRISC4Sim()
s.enable_fpu = True
s.load_binary("${binFile.path}")
s.pc = 0x0100
for _ in range(5000):
    s.step()
    if s.mem[0x0607] == 0xCAFE:
        break
print(",".join(str(s.mem[0x0600 + i]) for i in range(8)))
''',
        ]);
        expect(simCheck.exitCode, equals(0), reason: 'mr4sim failed: ${simCheck.stderr}');
        final simVals = simCheck.stdout.toString().trim().split(',').map(int.parse).toList();
        expect(simVals, equals([1, 0x4500, 5, 0x3555, 314, 1, 1, 0xCAFE]));

        // 2. Run on ROHD hardware CpuCore(enableFpu: true)
        final clk = SimpleClockGenerator(10).clk;
        final rstN = Logic(name: 'rst_n');
        final cpu = CpuCore(
          clk: clk,
          rstN: rstN,
          config: const CpuConfig(
            coreId: 0,
            enableCpuid: false,
            enableUart: true,
            enableFpu: true,
            trapTableBase: 0x0100,
            memWords: 65536,
          ),
          initHexFile: hexFile.path,
        );
        await cpu.build();
        rstN.put(0);
        Simulator.registerAction(22, () => rstN.put(1));
        Simulator.setMaxSimTime(25 + 6000 * 10);
        await Simulator.run();

        final hwVals = [for (var i = 0; i < 8; i++) cpu.ram.mem[0x0600 + i]];
        expect(hwVals, equals(simVals),
            reason: 'ROHD CpuCore + Fpu16Accelerator must match mr4sim --enable-fpu bit-for-bit!');
      } finally {
        tmpDir.deleteSync(recursive: true);
      }
    }, timeout: const Timeout(Duration(seconds: 90)));

    test('Native ACT4 f16 type + float literals + --hw-fpu co-sim on CpuCore matches mr4sim', () async {
      final tmpDir = Directory.systemTemp.createTempSync('mr4_f16_native_');
      try {
        final srcFile = File('${tmpDir.path}/native_f16.a4');
        final asmFile = File('${tmpDir.path}/native_f16.asm');
        final hexFile = File('${tmpDir.path}/native_f16.hex');
        final binFile = File('${tmpDir.path}/native_f16.bin');

        srcFile.writeAsStringSync('''
const f16 PI = 3.14;
const f16 NEG_HALF = -0.5;

u16 out_res[12] @ 0x0600;

void main(void) {
    f16 a = 3.0;
    f16 b = 4.0;
    f16 hyp = f16_sqrt(a * a + b * b);
    f16 neg_a = -a;
    f16 qnan = 0.0 / 0.0;
    u16 cmp_mask = 0;

    f16_clear_flags();
    out_res[0] = f16_bits(hyp);                        // 5.0 = 0x4500
    out_res[1] = ftoi(hyp);                            // 5
    out_res[2] = f16_bits(f16_abs(neg_a) + NEG_HALF);  // 2.5 = 0x4100
    out_res[3] = f16_bits(f16_min(PI, 2.0));           // 2.0 = 0x4000
    out_res[4] = f16_bits(f16_max(PI, 2.0));           // 3.14 = 0x4248
    out_res[5] = f16_bits(1.0 / 3.0);                  // 0x3555 (sets NX)
    out_res[6] = ftou(PI * utof(100));                 // 314
    out_res[7] = f16_bits(itof(0xFFFD));               // -3.0 = 0xC200

    if (-0.0 == 0.0) { cmp_mask |= 1; }
    if (neg_a < a)   { cmp_mask |= 2; }
    if (qnan != qnan){ cmp_mask |= 4; }
    if (qnan < a)    { cmp_mask |= 8; }                // must stay 0!
    if (qnan >= a)   { cmp_mask |= 16; }               // must stay 0!
    out_res[8] = cmp_mask;                             // 1|2|4 = 7

    // Subnormal arithmetic: 0x0001 * 2.0 == 0x0002
    out_res[9] = f16_bits(f16_from_bits(0x0001) * 2.0);
    out_res[10] = f16_flags();                         // NX (1)
    out_res[11] = 0xBEEF;
    while (true) {}
}
''');

        final repoRoot = Directory.current.parent.parent.path;
        final cRes = Process.runSync('python3', [
          '$repoRoot/tools/act4c.py',
          '--hw-fpu',
          srcFile.path,
          '-o',
          asmFile.path,
        ]);
        expect(cRes.exitCode, equals(0), reason: 'act4c --hw-fpu failed: ${cRes.stderr}');

        final aHexRes = Process.runSync('python3', [
          '$repoRoot/tools/mr4asm.py',
          '-I',
          '$repoRoot/lib',
          asmFile.path,
          '--hex',
          '-o',
          hexFile.path,
        ]);
        expect(aHexRes.exitCode, equals(0), reason: 'mr4asm hex failed: ${aHexRes.stderr}');

        final aBinRes = Process.runSync('python3', [
          '$repoRoot/tools/mr4asm.py',
          '-I',
          '$repoRoot/lib',
          asmFile.path,
          '-o',
          binFile.path,
        ]);
        expect(aBinRes.exitCode, equals(0), reason: 'mr4asm bin failed: ${aBinRes.stderr}');

        final simCheck = Process.runSync('python3', [
          '-c',
          '''
import sys
sys.path.insert(0, "$repoRoot/tools")
import mr4sim
s = mr4sim.MicroRISC4Sim()
s.enable_fpu = True
s.load_binary("${binFile.path}")
s.pc = 0x0100
for _ in range(10000):
    s.step()
    if s.mem[0x060B] == 0xBEEF:
        break
print(",".join(str(s.mem[0x0600 + i]) for i in range(12)))
''',
        ]);
        expect(simCheck.exitCode, equals(0), reason: 'mr4sim failed: ${simCheck.stderr}');
        final simVals = simCheck.stdout.toString().trim().split(',').map(int.parse).toList();
        expect(
          simVals,
          equals([0x4500, 5, 0x4100, 0x4000, 0x4248, 0x3555, 314, 0xC200, 7, 0x0002, 1, 0xBEEF]),
        );

        final clk = SimpleClockGenerator(10).clk;
        final rstN = Logic(name: 'rst_n');
        final cpu = CpuCore(
          clk: clk,
          rstN: rstN,
          config: const CpuConfig(
            coreId: 0,
            enableCpuid: false,
            enableUart: true,
            enableFpu: true,
            trapTableBase: 0x0100,
            memWords: 65536,
          ),
          initHexFile: hexFile.path,
        );
        await cpu.build();
        rstN.put(0);
        Simulator.registerAction(22, () => rstN.put(1));
        Simulator.setMaxSimTime(25 + 10000 * 10);
        await Simulator.run();

        final hwVals = [for (var i = 0; i < 12; i++) cpu.ram.mem[0x0600 + i]];
        expect(hwVals, equals(simVals),
            reason: 'Native ACT4 --hw-fpu on ROHD CpuCore must match mr4sim bit-for-bit!');
      } finally {
        tmpDir.deleteSync(recursive: true);
      }
    }, timeout: const Timeout(Duration(seconds: 90)));
  });
}
